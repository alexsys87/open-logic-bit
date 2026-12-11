#!/bin/sh
# Checks of scripts/s9_constraints.tcl with tclsh (no Vivado needed):
# the shipped pin file yields valid constraints for 1..32 probes, and
# every mistake the generator is meant to catch stops it.
#
#   sh scripts/test_s9_constraints.sh
set -u
cd "$(dirname "$0")/.."
G=scripts/s9_constraints.tcl
P=constraints/antminer_s9_pins.tcl
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; [ -f "$T/log" ] && sed 's/^/      /' "$T/log"; fails=$((fails + 1)); }

# expect_ok <name> <pins> <n> <ext> ; expect_err <name> <pins> <n> <ext> <msg>
expect_ok() {
	if tclsh $G "$2" "$3" "$4" "$T/out.xdc" >"$T/log" 2>&1; then pass "$1"; else fail "$1"; fi
}
expect_err() {
	if tclsh $G "$2" "$3" "$4" "$T/out.xdc" >"$T/log" 2>&1; then fail "$1 (accepted)"
	elif grep -q -- "$5" "$T/log"; then pass "$1"; else fail "$1 (wrong message)"; fi
}

# Every probe count, with and without the external clock where it fits
n=1
while [ $n -le 32 ]; do
	tclsh $G $P $n 0 "$T/x.xdc" >"$T/log" 2>&1 || { fail "$n probes"; n=$((n + 1)); continue; }
	got=$(grep -c "get_ports {probes_i\[" "$T/x.xdc")
	pins=$(grep -o "PACKAGE_PIN [A-Z][0-9]*" "$T/x.xdc" | sort | uniq -d)
	[ "$got" = $n ] && [ -z "$pins" ] || fail "$n probes: $got lines, duplicates '$pins'"
	if [ $n -le 31 ]; then
		tclsh $G $P $n 1 "$T/x.xdc" >"$T/log" 2>&1 &&
			grep -q "PACKAGE_PIN U18 IOSTANDARD LVCMOS33} \[get_ports ext_clk_i\]" "$T/x.xdc" &&
			[ "$(grep -o 'PACKAGE_PIN [A-Z][0-9]*' "$T/x.xdc" | sort | uniq -d)" = "" ] ||
			fail "$n probes + ext clock"
	fi
	n=$((n + 1))
done
[ $fails = 0 ] && pass "1..32 probes, 1..31 with ext clock: one line per probe, no pin twice"

grep -q "PULLDOWN TRUE" "$T/x.xdc" && pass "probes get PULLDOWN" || fail "PULLDOWN missing"

expect_err "ext clock on a probe pin"   $P 32 1 "is also probe D31"
expect_err "0 probes"                   $P 0 0  "between 1 and 32"
expect_err "33 probes"                  $P 33 0 "between 1 and 32"
sed 's/T12 J1.11 /T11 J1.11 /' $P >"$T/p.tcl"
expect_err "pin used twice"             "$T/p.tcl" 4 0 "used twice"
sed 's/T11 J1.5 /Q99 J1.5 /' $P >"$T/p.tcl"
expect_err "unknown pin"                "$T/p.tcl" 4 0 "not a connector pin"
sed 's/{U18 J6.11}/{V13 J2.15}/' $P >"$T/p.tcl"
expect_err "clock on a non-CC pin"      "$T/p.tcl" 4 1 "not clock capable"
sed 's/{U18 J6.11}/{U19 J6.12}/' $P >"$T/p.tcl"
expect_err "clock on the N side"        "$T/p.tcl" 4 1 "N side"
sed 's/T11 J1.5 /W13 J2.12/' $P >"$T/p.tcl"
if tclsh $G "$T/p.tcl" 4 0 "$T/x.xdc" >"$T/log" 2>&1 && grep -q "WARNING.*W13.*audio" "$T/log"
then pass "pin of the audio output: warning"; else fail "audio pin warning"; fi

[ $fails = 0 ] && echo "s9 constraints: all PASSED"
exit $fails
