#!/bin/sh
# la_test / olb-server against a plain file standing in for /dev/mem.
#
# Both are built with -DOLB_DEVMEM=<file>. The file is sparse and as large
# as the highest address used (the AFI registers at 0xf800b000), so every
# physical address maps to the same file offset. The "registers" are just
# stored words: the test presets STS, SAMPLES and CURRENT so that a capture
# completes at once, and fills the buffer with a known pattern. Checked:
#   - test-pattern verification of la_test -t (good data passes, a 64/32-bit
#     port mismatch pattern and a single bad word fail with exit code 2)
#   - -A / --afi32 set bit 0 of AFI<n> RDCHAN_CTRL and WRCHAN_CTRL only,
#     keep the other bits and do not touch the other ports (this also needs
#     64-bit file offsets: the AFI registers are above 2 GiB)
#   - a buffer that overlaps "System RAM" in (a fake) /proc/iomem is refused
#
#   sh devmem_file_test.sh            (from anywhere; needs cc and python3)
#   CC=arm-linux-gnueabihf-gcc CFLAGS=-static RUN=qemu-arm sh devmem_file_test.sh
#
# SPDX-License-Identifier: Apache-2.0
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SW=$HERE/..
CC=${CC:-cc}
CFLAGS=${CFLAGS:-}
RUN=${RUN:-}
T=$(mktemp -d)
SRV_PID=
cleanup() { [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
MEM=$T/mem
FAIL=0
REG=0x43c00000
BUF=0x0d000000

# Memory map of a 512 MiB board with the buffer at 0x0d000000 reserved
# (no-map ranges are not listed on ARM)
export OLB_IOMEM=$T/iomem
cat >"$OLB_IOMEM" <<'IOMEM'
00000000-0cffffff : System RAM
  00008000-00cfffff : Kernel code
  00e00000-00ffffff : Kernel data
0e000000-0effefff : System RAM
0f000000-1fffffff : System RAM
e0001000-e0001fff : e0001000.serial serial@e0001000
IOMEM

"$CC" -O2 -Wall -Wextra -Werror $CFLAGS -DOLB_DEVMEM="\"$MEM\"" \
	-o "$T/la_test" "$SW/la_test/la_test.c" || exit 1
"$CC" -O2 -Wall -Wextra -Werror $CFLAGS -std=gnu99 -DOLB_DEVMEM="\"$MEM\"" \
	-DOLB_SERVER_VERSION='"test"' -o "$T/olb-server" \
	"$SW/olb-server/src/olb_server.c" "$SW/olb-server/src/backend_devmem.c" || exit 1

# mem.py <mode>: (re)create the memory image
#   good16 / good32 : counter test pattern, 16- or 32-bit words
#   half16          : every other word lost (what a 32-bit master on a
#                     64-bit AFI port does)
#   one16           : a single wrong word
# AFI0..3 control registers get 0x00000f00 (their reset value).
cat >"$T/mem.py" <<'EOF'
import struct, sys
mem, mode = sys.argv[1], sys.argv[2]
REG, BUF, AFI = 0x43c00000, 0x0d000000, 0xf8008000
N = 1000
words = []
for i in range(N):
    v = 0xfff0 + i                     # wraps through 0x10000
    if mode == "good32":
        words.append((0xfffffff0 + i) & 0xffffffff)
    else:
        words.append((1 << 16) | (v & 0xffff))
if mode == "half16":
    words = [w if i % 2 == 0 else 0 for i, w in enumerate(words)]
if mode == "one16":
    words[500] ^= 0x4
with open(mem, "wb") as f:
    f.truncate(AFI + 0x4000)
    def put(addr, val):
        f.seek(addr); f.write(struct.pack("<I", val))
    put(REG + 0x04, 0)                 # STS: idle, no errors
    put(REG + 0x10, BUF + 4 * N)       # CURRENT
    put(REG + 0x14, 100000)            # SAMPLES: limit reached at once
    f.seek(BUF); f.write(struct.pack("<%dI" % N, *words))
    for n in range(4):
        put(AFI + 0x1000 * n + 0x00, 0x00000f00)
        put(AFI + 0x1000 * n + 0x14, 0x00000f00)
EOF

# afi.py: print RDCHAN/WRCHAN of AFI0..3
cat >"$T/afi.py" <<'EOF'
import struct, sys
with open(sys.argv[1], "rb") as f:
    out = []
    for n in range(4):
        b = 0xf8008000 + 0x1000 * n
        f.seek(b); rd = struct.unpack("<I", f.read(4))[0]
        f.seek(b + 0x14); wr = struct.unpack("<I", f.read(4))[0]
        out.append("%08x/%08x" % (rd, wr))
print(" ".join(out))
EOF

check() { # check <name> <cond-result 0/1> [log]
	if [ "$2" = 0 ]; then echo "PASS  $1"; else
		echo "FAIL  $1"; [ -n "${3:-}" ] && sed 's/^/      /' "$3"; FAIL=1; fi
}

run_la() { # run_la <mode> <la_test args...>; leaves rc in $RC, log in $T/log
	mode=$1; shift
	python3 "$T/mem.py" "$MEM" "$mode"
	$RUN "$T/la_test" -P -b $BUF -n 100 "$@" >"$T/log" 2>&1
	RC=$?
}

run_la good16 -t
grep -q "test pattern: all 1000 words correct" "$T/log"; r=$?
[ $RC = 0 ] && [ $r = 0 ]; check "la_test -t: 16-bit counter accepted" $? "$T/log"

run_la good32 -t -c 32
grep -q "test pattern: all 1000 words correct" "$T/log"; r=$?
[ $RC = 0 ] && [ $r = 0 ]; check "la_test -t -c 32: 32-bit counter accepted" $? "$T/log"

run_la half16 -t
grep -q "about every other word: check the S_AXI_HP width" "$T/log"; r=$?
[ $RC = 2 ] && [ $r = 0 ]; check "la_test -t: every other word lost -> exit 2, HP width hint" $? "$T/log"

run_la one16 -t
grep -q "test pattern: 2 of 999 words wrong, first at word 500" "$T/log"; r=$?
! grep -q "about every other word" "$T/log"; h=$?
[ $RC = 2 ] && [ $r = 0 ] && [ $h = 0 ]; check "la_test -t: one bad word -> exit 2, no HP hint" $? "$T/log"

run_la half16
[ $RC = 0 ]; check "la_test without -t does not judge the data" $? "$T/log"

run_la good16 -A 1
A=$(python3 "$T/afi.py" "$MEM")
[ $RC = 0 ] && [ "$A" = "00000f00/00000f00 00000f01/00000f01 00000f00/00000f00 00000f00/00000f00" ]
check "la_test -A 1: AFI1 32BitEn set, AFI0/2/3 untouched ($A)" $? "$T/log"

$RUN "$T/la_test" -P -A 4 >"$T/log" 2>&1; RC=$?
[ $RC = 1 ]; check "la_test -A 4 rejected" $? "$T/log"

# olb-server: --afi32 is applied before the server starts listening
python3 "$T/mem.py" "$MEM" good16
$RUN "$T/olb-server" -P -A 3 -p 7398 -b $BUF -s 0x10000 >"$T/srv.log" 2>&1 &
SRV_PID=$!
i=0
while ! grep -q "listening" "$T/srv.log" && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
A=$(python3 "$T/afi.py" "$MEM")
grep -q "listening" "$T/srv.log" &&
[ "$A" = "00000f00/00000f00 00000f00/00000f00 00000f00/00000f00 00000f01/00000f01" ]
check "olb-server --afi32 3: AFI3 32BitEn set before listening ($A)" $? "$T/srv.log"
kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; SRV_PID=

python3 "$T/mem.py" "$MEM" good16
$RUN "$T/olb-server" -P -p 7398 -b $BUF -s 0x10000 >"$T/srv.log" 2>&1 &
SRV_PID=$!
i=0
while ! grep -q "listening" "$T/srv.log" && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
A=$(python3 "$T/afi.py" "$MEM")
[ "$A" = "00000f00/00000f00 00000f00/00000f00 00000f00/00000f00 00000f00/00000f00" ]
check "olb-server without --afi32 leaves every AFI alone" $? "$T/srv.log"
kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; SRV_PID=

# Buffer inside kernel RAM: refused before /dev/mem is touched
python3 "$T/mem.py" "$MEM" good16
$RUN "$T/la_test" -P -b 0x1f000000 -s 0x100000 >"$T/log" 2>&1; RC=$?
grep -q "buffer 0x1f000000-0x1f0fffff overlaps kernel RAM (System RAM 0f000000-1fffffff)" "$T/log"; r=$?
[ $RC = 1 ] && [ $r = 0 ]; check "la_test refuses a buffer in System RAM" $? "$T/log"
$RUN "$T/olb-server" -P -1 -p 7398 -b 0x0cff0000 -s 0x20000 >"$T/log" 2>&1; RC=$?
grep -q "overlaps kernel RAM (System RAM 00000000-0cffffff)" "$T/log"; r=$?
[ $RC = 1 ] && [ $r = 0 ]; check "olb-server refuses a buffer straddling System RAM" $? "$T/log"
# Unprivileged view: every address reads as zero -> warning, not refusal
sed 's/^[0-9a-f]*-[0-9a-f]*/00000000-00000000/; s/^  [0-9a-f]*-[0-9a-f]*/  00000000-00000000/' \
	"$OLB_IOMEM" >"$T/iomem0"
OLB_IOMEM=$T/iomem0 $RUN "$T/la_test" -P -b $BUF -n 100 -t >"$T/log" 2>&1; RC=$?
grep -q "no System RAM addresses" "$T/log"; r=$?
[ $RC = 0 ] && [ $r = 0 ]; check "zeroed /proc/iomem: warning only" $? "$T/log"

[ $FAIL = 0 ] && echo "devmem_file_test: all PASSED"
exit $FAIL
