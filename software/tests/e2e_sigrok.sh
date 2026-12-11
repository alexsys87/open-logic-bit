#!/bin/sh
# End-to-end test: sigrok-cli -> libsigrok olb-zynq -> TCP -> olb-server-sim -> RTL
#
#   SIGROK_CLI=/path/to/sigrok-cli OLB_SERVER_SIM=/path/to/olb-server-sim \
#       software/tests/e2e_sigrok.sh
#
# The server runs the real gateware as a Verilator model, so this checks
# the driver, the protocol, the server and the capture core together.
#
# SPDX-License-Identifier: Apache-2.0
set -u

here=$(cd "$(dirname "$0")" && pwd)
CLI=${SIGROK_CLI:-sigrok-cli}
SRV=${OLB_SERVER_SIM:-$here/../olb-server/olb-server-sim}
TMP=${TMPDIR:-/tmp}/olb-e2e.$$
PORT_CNT=${PORT_CNT:-7311}
PORT_UART=${PORT_UART:-7312}
PORT_SLOW=${PORT_SLOW:-7313}
mkdir -p "$TMP"

fails=0
pids=""

cleanup() {
	for p in $pids; do kill "$p" 2>/dev/null; done
	rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

ok()   { echo "  OK"; }
fail() { echo "  FAIL: $*"; fails=$((fails + 1)); }

start_server() { # port pattern [extra server options]
	port=$1 pat=$2
	shift 2
	"$SRV" -p "$port" -s 0x400000 --sim-pattern "$pat" "$@" > "$TMP/server-$port.log" 2>&1 &
	pids="$pids $!"
	i=0
	while ! grep -q "listening" "$TMP/server-$port.log" 2>/dev/null; do
		i=$((i + 1))
		[ $i -gt 50 ] && { cat "$TMP/server-$port.log"; echo "server did not start"; exit 1; }
		sleep 0.1
	done
}

start_server "$PORT_CNT" counter
start_server "$PORT_UART" uart
# Simulated time advances slowly here, so a capture cannot fill the
# buffer before the test stops it
start_server "$PORT_SLOW" counter --sim-cycles 50
D="olb-zynq:conn=tcp/127.0.0.1/$PORT_CNT"
DU="olb-zynq:conn=tcp/127.0.0.1/$PORT_UART"

echo "[1] scan"
out=$("$CLI" -d "$D" --scan 2>&1)
echo "$out" | sed 's/^/    /'
echo "$out" | grep -q "olb-zynq:conn=tcp/127.0.0.1/$PORT_CNT .* 16 channels" && ok || fail "device not found"

echo "[2] samplerates offered"
out=$("$CLI" -d "$D" --show 2>&1)
for r in "100 MHz" "50 MHz" "25 MHz" "6.25 MHz"; do
	echo "$out" | grep -q "$r" || fail "missing $r"
done
echo "$out" | grep -q "1 MHz" && fail "unreachable 1 MHz offered"
ok

echo "[3] counter pattern, every sample checked"
for spec in "100M 1" "25M 4" "6250k 16"; do
	set -- $spec
	rm -f "$TMP/c.bin"
	"$CLI" -d "$D" -c samplerate=$1 --samples 200000 -O binary -o "$TMP/c.bin" \
		> "$TMP/cli.log" 2>&1 || { cat "$TMP/cli.log"; fail "sigrok-cli failed"; continue; }
	printf "    %-6s" "$1"
	python3 "$here/check_capture.py" counter "$TMP/c.bin" 2 "$2" 200000 || fails=$((fails + 1))
done

echo "[4] exact sample limit (odd number, cuts inside an RLE run)"
rm -f "$TMP/c.bin"
"$CLI" -d "$D" --samples 12345 -O binary -o "$TMP/c.bin" > "$TMP/cli.log" 2>&1
python3 "$here/check_capture.py" counter "$TMP/c.bin" 2 1 12345 || fails=$((fails + 1))

echo "[5] rising edge trigger on D10, SR_DF_TRIGGER at the edge"
rm -f "$TMP/c.bin"
"$CLI" -l 5 -d "$D" -t D10=r --samples 20000 -O binary -o "$TMP/c.bin" > "$TMP/t.log" 2>&1
printf "    "
python3 "$here/check_capture.py" edge "$TMP/c.bin" 2 10 r "$TMP/t.log" || fails=$((fails + 1))

echo "[6] falling edge trigger on D12"
rm -f "$TMP/c.bin"
"$CLI" -l 5 -d "$D" -t D12=f --samples 40000 -O binary -o "$TMP/c.bin" > "$TMP/t.log" 2>&1
printf "    "
python3 "$here/check_capture.py" edge "$TMP/c.bin" 2 12 f "$TMP/t.log" || fails=$((fails + 1))

echo "[6b] level trigger D11=1: SR_DF_TRIGGER before the first sample"
rm -f "$TMP/c.bin"
"$CLI" -l 5 -d "$D" -t D11=1 --samples 20000 -O binary -o "$TMP/c.bin" > "$TMP/t.log" 2>&1
python3 "$here/check_capture.py" level "$TMP/c.bin" 2 11 "$TMP/t.log" || fails=$((fails + 1))

echo "[7] core test-pattern generator (test_mode=counter)"
rm -f "$TMP/c.bin"
"$CLI" -d "$D" -c test_mode=counter --samples 5000 -O binary -o "$TMP/c.bin" > "$TMP/cli.log" 2>&1
python3 - "$TMP/c.bin" <<'PY' && ok || fails=$((fails + 1))
import struct, sys
d = open(sys.argv[1], "rb").read()
s = struct.unpack("<%dH" % (len(d) // 2), d)
bad = sum(1 for i in range(1, len(s)) if (s[i] - s[i - 1]) & 0xFFFF != 1)
print("    %d samples, %d irregular steps" % (len(s), bad))
sys.exit(1 if bad or len(s) != 5000 else 0)
PY

echo "[7b] continuous capture stopped by the user: data is uploaded on stop"
rm -f "$TMP/c.bin"
# sigrok-cli stops a continuous capture on a key press: it watches stdin
# for input, so a byte is written after 2 s (closing the pipe alone gives
# POLLHUP, which it ignores). timeout guards against a missed stop.
(sleep 2; echo x) | timeout 120 "$CLI" -d "olb-zynq:conn=tcp/127.0.0.1/$PORT_SLOW" \
	--continuous -O binary -o "$TMP/c.bin" > "$TMP/cli.log" 2>&1
n=$(($(wc -c < "$TMP/c.bin" 2>/dev/null || echo 0) / 2))
printf "    %d samples after stop:" "$n"
if [ "$n" -ge 4194300 ]; then
	echo; fail "buffer filled up - the stop path was not exercised"
elif [ "$n" -gt 1000 ]; then
	python3 "$here/check_capture.py" counter "$TMP/c.bin" 2 1 "$n" || fails=$((fails + 1))
else
	echo; fail "nothing uploaded"; cat "$TMP/cli.log"
fi

echo "[8] UART decode through libsigrokdecode"
if "$CLI" -L 2>/dev/null | grep -q '^  uart '; then
	"$CLI" -d "$DU" -C D0 --samples 600000 \
		-P uart:baudrate=1000000:rx=D0:format=ascii -A uart=rx-data \
		> "$TMP/u.txt" 2>"$TMP/cli.log"
	text=$(sed -n 's/^uart-1: //p' "$TMP/u.txt" | tr -d '\n')
	echo "    decoded: $(printf '%s' "$text" | cut -c1-80)"
	case "$text" in
	*"Hello from open-logic-bit on Zynq!"*) ok ;;
	*) fail "message not decoded" ;;
	esac
else
	echo "  SKIP (sigrok-cli built without libsigrokdecode)"
fi

echo "[9] unreachable server is reported, not hung"
if "$CLI" -d "olb-zynq:conn=tcp/127.0.0.1/1" --scan 2>&1 | grep -q "olb-zynq:conn"; then
	fail "phantom device"
else
	ok
fi

echo
if [ "$fails" -eq 0 ]; then
	echo "E2E PASSED"
else
	echo "E2E FAILED ($fails)"
	echo "--- server logs"; cat "$TMP"/server-*.log
fi
exit "$fails"
