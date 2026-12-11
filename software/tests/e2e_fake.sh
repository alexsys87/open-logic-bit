#!/bin/sh
# sigrok-cli + olb-zynq against fake_olb_server.py (no RTL). For hosts where
# olb-server-sim does not run: the Windows build in CI.
#
#   SIGROK_CLI=/path/to/sigrok-cli [PYTHON=python3] [PORT=7360] sh e2e_fake.sh
#
# Checks: scan, rate list, every sample of counter captures at three rates
# (16-bit RLE path), an exact odd limit, the core test-pattern mode, and
# the error path for a port with no server.
#
# SPDX-License-Identifier: Apache-2.0
set -u

here=$(cd "$(dirname "$0")" && pwd)
CLI=${SIGROK_CLI:?set SIGROK_CLI}
PY=${PYTHON:-python3}
PORT=${PORT:-7360}
TMP=$(mktemp -d)
D="olb-zynq:conn=tcp/127.0.0.1/$PORT"
fails=0

"$PY" "$here/fake_olb_server.py" --port "$PORT" --buf-size 0x100000 >"$TMP/srv.log" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null; rm -rf "$TMP"' EXIT
i=0
while ! grep -q listening "$TMP/srv.log" 2>/dev/null && [ $i -lt 100 ]; do
	sleep 0.1; i=$((i + 1))
done

ok()   { echo "  PASS $1"; }
bad()  { echo "  FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' "$2" | tail -20; fails=$((fails + 1)); }

echo "[1] scan"
"$CLI" -d "$D" --scan >"$TMP/scan.log" 2>&1
grep -q "olb-zynq.*open-logic-bit Zynq.*16 channels" "$TMP/scan.log" && ok scan || bad scan "$TMP/scan.log"

echo "[2] sample rates"
"$CLI" -d "$D" --show >"$TMP/show.log" 2>&1
grep -q "100 MHz" "$TMP/show.log" && grep -q "6.250000 MHz\|6.25 MHz" "$TMP/show.log" &&
	! grep -q " 1 MHz" "$TMP/show.log" && ok rates || bad rates "$TMP/show.log"

echo "[3] counter, every sample checked"
for r in "100m 1" "25m 4" "6250k 16"; do
	set -- $r
	"$CLI" -d "$D" -c samplerate=$1 --samples 200000 -O binary -o "$TMP/c.bin" >"$TMP/cli.log" 2>&1
	if "$PY" "$here/check_capture.py" counter "$TMP/c.bin" 2 "$2" 200000; then ok "rate $1"
	else bad "rate $1" "$TMP/cli.log"; fi
done

echo "[4] exact limit"
"$CLI" -d "$D" --samples 12345 -O binary -o "$TMP/c.bin" >"$TMP/cli.log" 2>&1
"$PY" "$here/check_capture.py" counter "$TMP/c.bin" 2 1 12345 && ok limit || bad limit "$TMP/cli.log"

echo "[5] test mode"
"$CLI" -d "$D" -c test_mode=counter --samples 5000 -O binary -o "$TMP/c.bin" >"$TMP/cli.log" 2>&1
"$PY" - "$TMP/c.bin" <<'PY' && ok "test mode" || bad "test mode" "$TMP/cli.log"
import struct, sys
d = open(sys.argv[1], "rb").read()
s = struct.unpack("<%dH" % (len(d) // 2), d)
assert len(s) == 5000, len(s)
assert all((s[i] - s[i - 1]) & 0xffff == 1 for i in range(1, len(s))), "not a counter"
PY

echo "[6] no server"
"$CLI" -d olb-zynq:conn=tcp/127.0.0.1/1 --scan >"$TMP/no.log" 2>&1
if grep -q "Cannot connect to olb-server" "$TMP/no.log" &&
	! grep -q "olb-zynq - " "$TMP/no.log"; then ok "no server"; else bad "no server" "$TMP/no.log"; fi

if [ $fails = 0 ]; then echo "e2e_fake: all PASSED"; else echo "e2e_fake: $fails FAILED"; fi
exit $fails
