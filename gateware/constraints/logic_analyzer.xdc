#-----------------------------------------------------------------
# open-logic-bit / Zynq-7010 - constraints template
#
# Pin locations are board specific - fill in the PACKAGE_PIN /
# IOSTANDARD values for your carrier before building.
#
# NOTE: XDC files accept only constraint commands and a very limited
# subset of Tcl. Control flow (if / for / while / proc) is rejected
# with [Designutils 20-1307]. Anything conditional has to live in a
# normal .tcl script hooked to a run, e.g.
#
#   set_property STEPS.SYNTH_DESIGN.TCL.PRE <script>.tcl [get_runs synth_1]
#   set_property STEPS.OPT_DESIGN.TCL.PRE   <script>.tcl [get_runs impl_1]
#
# This file is therefore kept flat and unconditional.
#-----------------------------------------------------------------

#-----------------------------------------------------------------
# Clocks
#
# FCLK_CLK0 (core + AXI) and FCLK_CLK1 (sample clock) are created
# automatically by the PS7 IP, under the fixed names clk_fpga_0 and
# clk_fpga_1. Nothing to declare here unless you feed in an external
# sample clock.
#-----------------------------------------------------------------

# External sample clock (only when EXT_CLK_SUPPORT = 1)
#create_clock -period 10.000 -name ext_clk [get_ports ext_clk_i]
#set_property PACKAGE_PIN <PIN> [get_ports ext_clk_i]
#set_property IOSTANDARD LVCMOS33 [get_ports ext_clk_i]

#-----------------------------------------------------------------
# Clock domain crossings
#
# The sample domain and the core/AXI domain are asynchronous. All
# crossings go through the gray-coded FIFO in capture_rle_cdc and
# through ASYNC_REG synchronisers, so tell the tools not to try to
# time them.
#
# IMPORTANT: delete or comment out this constraint if you drove
# sample_clk_i from FCLK_CLK0 instead of FCLK_CLK1. With only one
# FCLK enabled clk_fpga_1 does not exist, the group comes back empty
# and set_clock_groups errors out.
#-----------------------------------------------------------------
set_clock_groups -asynchronous -name async_core_sample \
    -group [get_clocks clk_fpga_0] \
    -group [get_clocks clk_fpga_1]

# With EXT_CLK_SUPPORT = 1 use this instead of the constraint above.
# The BUFGMUX output carries both sample clocks; they never run at the
# same time (switch CLK_SRC only while ENABLED = 0), so they are
# exclusive to each other and asynchronous to the core clock.
#set_clock_groups -asynchronous -name async_core_sample \
#    -group [get_clocks clk_fpga_0] \
#    -group [get_clocks {clk_fpga_1 ext_clk}]
#set_clock_groups -logically_exclusive -name sample_mux \
#    -group [get_clocks clk_fpga_1] -group [get_clocks ext_clk]

# Optional: bound the skew on the config bus crossing into the sample
# domain. Not required - the config registers are written before
# LA_BUFFER_CFG.ENABLED is set and stay static during a capture, so
# the two-flop synchroniser is sufficient on its own. Enable it only
# if you want the crossing explicitly budgeted, and check first that
# the same get_cells query matches something in your hierarchy.
#
#set_max_delay -datapath_only 10.000 \
#    -from [get_cells -hier -filter {NAME =~ *u_capture/u_core/la_buffer_cfg_*_q*}] \
#    -to   [get_cells -hier -filter {NAME =~ *u_input/cfg_ms_q*}]

#-----------------------------------------------------------------
# Probe inputs
#
# The core double-registers every probe in the sample domain
# (capture_rle: resync_ms_q -> capture_q), so metastability is
# already handled and nothing extra is needed here.
#
# Do NOT put a blanket "set_property IOB TRUE" on resync_ms_q. That
# register is 32 bits wide no matter how many probes the board
# actually brings out, and la_probe_adapter ties the unused channels
# to a constant. Those bits are not driven by an IO element, so the
# placer rejects the property on every one of them:
#
#   [Place 30-73] Invalid constraint on register '.../resync_ms_q_reg[8]'.
#   It has the property IOB=TRUE, but it is not driving or driven by
#   any IO element.
#
# It is also questionable on the bits that ARE driven by pins:
# resync_ms_q is the first stage of an ASYNC_REG synchroniser pair,
# and Vivado wants both stages placed together for the best MTBF.
# Pulling the first flop out into the IOB separates them. Since the
# probes have no timing relationship to the sample clock anyway (see
# the input delay note below), there is nothing to gain.
#
# If you still want it on specific channels, apply it per bit to the
# connected ones only, using the real hierarchical path from your
# design:
#
#set_property IOB TRUE [get_cells system_i/logic_analyzer_axi_0/inst/u_input/resync_ms_q_reg[0]]
#set_property IOB TRUE [get_cells system_i/logic_analyzer_axi_0/inst/u_input/resync_ms_q_reg[1]]
#-----------------------------------------------------------------

# Antminer S9 (board = s9 in the project scripts): leave the lines below
# commented. The probe and ext_clk_i pins come from
# constraints/antminer_s9_pins.tcl, written to build/antminer_s9_probes.xdc.
#
# Other boards: one line per probe pin, probes_i[0 .. NUM_PROBES-1]. Every
# top level port needs a pin, otherwise write_bitstream fails (NSTD-1 /
# UCIO-1).
#set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports {probes_i[0]}]
#set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports {probes_i[1]}]
# ...
#set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports {probes_i[15]}]

# Input delay: with a free running sample clock unrelated to the probes
# there is no setup/hold relationship to constrain. If you sample with
# an external source-synchronous clock, add set_input_delay here.

#-----------------------------------------------------------------
# Status LEDs (only if the ports exist: status_leds = 1 in the BD
# script, or added by hand to system_top.v)
#-----------------------------------------------------------------
#set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports led_enabled_o]
#set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports led_triggered_o]
#set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports led_overflow_o]

#-----------------------------------------------------------------
# Bitstream
#-----------------------------------------------------------------
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
