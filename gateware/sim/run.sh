#!/bin/sh
# Icarus Verilog regression for the Zynq port
#
#   sim/run.sh              all four testbenches
#   sim/run.sh +seed=1234   same, with another seed for tb_la_full
#
# Exit status is non-zero if any testbench does not report PASSED
# (vvp itself returns 0 even when a testbench prints a failure).
set -e
cd "$(dirname "$0")"

CORE="../rtl/core/capture_rle.v \
      ../rtl/core/capture_rle_cdc.v \
      ../rtl/core/logic_capture.v \
      ../rtl/core/logic_capture_fifo.v \
      ../rtl/core/logic_capture_mem.v \
      ../rtl/core/logic_capture_mem_axi.v \
      ../rtl/core/logic_capture_mem_axi_axi.v \
      ../rtl/core/logic_capture_mem_fifo_ram.v \
      ../rtl/core/logic_capture_mem_track_fifo.v \
      ../rtl/la_rst_sync.v \
      ../rtl/logic_analyzer_axi.v"

# Width mismatch notes from the upstream core are expected noise
filter() { grep -v "Pruning\|expects 4 bits" || true; }

failed=0

# run <vvp file> <pass marker> [plusargs]
run() {
	vvp_file=$1
	marker=$2
	shift 2
	vvp -n "$vvp_file" "$@" > "$vvp_file.log" 2>&1 || true
	grep -v "^VCD" "$vvp_file.log"
	if grep -q "$marker" "$vvp_file.log" &&
	   ! grep -qE "FAILED|ERROR: timeout|global timeout" "$vvp_file.log"; then
		:
	else
		echo "*** $vvp_file: no '$marker' in the output"
		failed=$((failed + 1))
	fi
}

echo "### 1/4 basic capture (tb_logic_analyzer_axi)"
iverilog -g2005 -o tb.vvp -I ../rtl/core $CORE axi4_slave_mem.v tb_logic_analyzer_axi.v 2>&1 | filter
run tb.vvp "=== TEST PASSED ==="

echo "### 2/4 full regression (tb_la_full)"
iverilog -g2005 -o tb_full.vvp -I ../rtl/core $CORE axi_hp_model.v tb_la_full.v 2>&1 | filter
run tb_full.vvp "=== FULL TEST PASSED ===" "$@"

echo "### 3/4 GP0 bridge (tb_gp0_bridge)"
iverilog -g2005 -o tbg.vvp -I ../rtl/core $CORE ../rtl/ps7_axi3_to_axilite.v tb_gp0_bridge.v 2>&1 | filter
run tbg.vvp "=== GP0 BRIDGE TEST PASSED ==="

echo "### 4/4 probe adapter (tb_la_probe_adapter)"
iverilog -g2005 -o tbp.vvp ../rtl/la_probe_adapter.v tb_la_probe_adapter.v
run tbp.vvp "=== PROBE ADAPTER TEST PASSED ==="

rm -f tb.vvp tb_full.vvp tbg.vvp tbp.vvp ./*.vvp.log ./*.vcd

if [ "$failed" -ne 0 ]; then
	echo "### $failed testbench(es) FAILED"
	exit 1
fi
echo "### all testbenches PASSED"
