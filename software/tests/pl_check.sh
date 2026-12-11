#!/bin/sh
# PL state check of olb-server and la_test (devmem backend), against a fake
# /sys/class/fpga_manager (OLB_FPGA_MGR_DIR). Nothing here touches /dev/mem
# successfully: the binaries are expected to stop before or at open().
#
#   sh pl_check.sh <olb-server binary> <la_test binary>
#
# SPDX-License-Identifier: Apache-2.0
set -u

SERVER=${1:?olb-server binary}
LATEST=${2:?la_test binary}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
FAIL=0

# expect <name> <wanted rc> <pattern in stderr|-> <command...>
expect() {
	name=$1 want=$2 pat=$3
	shift 3
	"$@" >"$T/out" 2>&1 </dev/null
	rc=$?
	ok=1
	[ "$want" = any ] || [ "$rc" = "$want" ] || ok=0
	[ "$pat" = - ] || grep -q -- "$pat" "$T/out" || ok=0
	if [ $ok = 1 ]; then
		echo "PASS  $name"
	else
		echo "FAIL  $name (rc=$rc)"; sed 's/^/      /' "$T/out"
		FAIL=1
	fi
}

# Board memory map without the default buffer (0x1f000000) in System RAM,
# so the checks after the PL one do not depend on the build host's RAM
export OLB_IOMEM=$T/iomem
echo "00000000-1effffff : System RAM" >"$OLB_IOMEM"

M=$T/fpga_manager
mkdir -p "$M/fpga0"
# devmem backend explicitly: a test build of olb-server defaults to sim
B=""
"$SERVER" -h 2>/dev/null | grep -q -- '--backend' && B="-B devmem"

echo unknown >"$M/fpga0/state"
export OLB_FPGA_MGR_DIR="$M"
expect "server refuses an empty PL"      1 "PL is not configured (fpga0: unknown)" \
	"$SERVER" $B -1 -p 7399
expect "la_test refuses an empty PL"     1 "PL is not configured (fpga0: unknown)" \
	"$LATEST"
expect "server -P skips the check"       any "/dev/mem" \
	"$SERVER" $B -P -1 -p 7399
expect "la_test -P skips the check"      any "/dev/mem" \
	"$LATEST" -P

echo operating >"$M/fpga0/state"
# PL "configured": both go on to /dev/mem (absent or not permitted here)
expect "server passes when operating"    any "/dev/mem" \
	"$SERVER" $B -1 -p 7399
expect "la_test passes when operating"   any "/dev/mem" \
	"$LATEST"
if grep -q "PL is not configured" "$T/out"; then echo "FAIL  check fired on operating"; FAIL=1; fi

mkdir -p "$M/fpga1"
echo unknown >"$M/fpga0/state"
echo "write init" >"$M/fpga1/state"
expect "two managers, none operating"    1 "fpga0: unknown" \
	"$SERVER" $B -1 -p 7399

OLB_FPGA_MGR_DIR="$T/none"
expect "no FPGA manager: warning only"   any "cannot check that the bitstream is loaded" \
	"$SERVER" $B -1 -p 7399

[ $FAIL = 0 ] && echo "pl_check: all PASSED"
exit $FAIL
