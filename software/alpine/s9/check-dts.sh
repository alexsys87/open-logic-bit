#!/bin/sh
# Apply the S9 DTS patch the way alpine_linux_manual's build-kernel script
# does (board DTS copied into the kernel tree, board patches, then this
# package's patches, all with git apply), compile the DTB and check the
# reserved-memory layout:
#   - olb-buffer@d000000 exists, no-map, and matches olb-server.confd
#   - no two reserved regions overlap, all lie inside memory@0
#   - the buffer is clear of the boot.scr load areas
#
#   sh check-dts.sh <linux tree at KERNEL_TAG> <alpine_linux_manual checkout>
#
# The kernel tree only needs arch/arm/boot/dts/xilinx and include/dt-bindings
# (a sparse checkout is enough). The tree is reset afterwards.
#
# SPDX-License-Identifier: Apache-2.0
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
LINUX=$(cd "${1:?linux tree}" && pwd)
MANUAL=$(cd "${2:?alpine_linux_manual checkout}" && pwd)
CONFD=$HERE/../olb-server.confd
T=$(mktemp -d)
DTS_DIR=arch/arm/boot/dts/xilinx

cleanup() {
	cd "$LINUX" && git checkout -q -- "$DTS_DIR" && rm -f "$DTS_DIR/zynq-antminer-s9.dts"
	rm -rf "$T"
}
trap cleanup EXIT

cd "$LINUX"
cp "$MANUAL/kernel/antminer-s9/zynq-antminer-s9.dts" "$DTS_DIR/"
# Board patches: only their DTS part (the rest touches drivers that a
# sparse kernel tree does not have); then this package's patches, whole
for p in "$MANUAL"/kernel/antminer-s9/patches/*.patch; do
	[ -e "$p" ] || continue
	git apply --include="$DTS_DIR/*" "$p"
	echo ">>> Applied (DTS part): $(basename "$p")"
done
for p in "$HERE"/patches/*.patch; do
	git apply "$p"
	echo ">>> Applied: $(basename "$p")"
done

cpp -nostdinc -I include -I "$DTS_DIR" -undef -x assembler-with-cpp \
	"$DTS_DIR/zynq-antminer-s9.dts" >"$T/s9.pp"
dtc -q -I dts -O dtb -o "$T/s9.dtb" "$T/s9.pp"
echo ">>> DTB built"

N=/reserved-memory/olb-buffer@d000000
fdtget -t x "$T/s9.dtb" "$N" reg >"$T/reg"
fdtget -l "$T/s9.dtb" /reserved-memory >"$T/nodes"
fdtget -p "$T/s9.dtb" "$N" | grep -qx no-map || { echo "FAIL: $N has no no-map" >&2; exit 1; }

python3 - "$T/s9.dtb" "$CONFD" <<'PY'
import subprocess, sys
dtb, confd = sys.argv[1], sys.argv[2]

def get(node, prop):
    out = subprocess.check_output(["fdtget", "-t", "x", dtb, node, prop], text=True)
    return [int(v, 16) for v in out.split()]

conf = {}
for line in open(confd):
    line = line.strip()
    if line and not line.startswith("#") and "=" in line:
        k, v = line.split("=", 1)
        conf[k] = v.strip('"')

mem_base, mem_size = get("/memory@0", "reg")
nodes = subprocess.check_output(["fdtget", "-l", dtb, "/reserved-memory"], text=True).split()
regions = []
for n in nodes:
    b, s = get("/reserved-memory/" + n, "reg")
    regions.append((b, b + s, n))
    print("  %-24s 0x%08x-0x%08x" % (n, b, b + s - 1))
fail = []
for b, e, n in regions:
    if b < mem_base or e > mem_base + mem_size:
        fail.append("%s outside memory@0" % n)
regions.sort()
for (b1, e1, n1), (b2, e2, n2) in zip(regions, regions[1:]):
    if b2 < e1:
        fail.append("%s overlaps %s" % (n1, n2))

ob, os_ = get("/reserved-memory/olb-buffer@d000000", "reg")
if (ob, os_) != (int(conf["OLB_BUF_BASE"], 16), int(conf["OLB_BUF_SIZE"], 16)):
    fail.append("olb-buffer 0x%x/0x%x != conf.d %s/%s" % (ob, os_, conf["OLB_BUF_BASE"], conf["OLB_BUF_SIZE"]))
# boot.scr: bitstream 0x2000000 (<16 MiB), script 0x3000000, uInitrd
# 0x5000000, fit.itb 0x6000000 (<16 MiB): 0x2000000-0x7000000 in use
if ob < 0x7000000 and ob + os_ > 0x2000000:
    fail.append("olb-buffer overlaps the boot.scr load area")
# U-Boot relocates itself to the top of RAM
if ob + os_ > mem_base + mem_size - 0x1000000:
    fail.append("olb-buffer in the top 16 MiB (U-Boot relocation area)")
if fail:
    print("FAIL: " + "; ".join(fail))
    sys.exit(1)
print(">>> reserved-memory layout OK, buffer matches olb-server.confd")
PY
