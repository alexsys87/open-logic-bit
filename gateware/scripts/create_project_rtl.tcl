#-----------------------------------------------------------------
# open-logic-bit / Zynq-7010 - RTL (no block design) build script
#
#   vivado -mode batch -source scripts/create_project_rtl.tcl
#
# Creates the PS7 as a standalone IP named processing_system7_0 and
# uses rtl/system_top.v as the top level.
#
# As with the BD flow, the PS configuration here is generic - copy
# the CONFIG.PCW_* properties from your working board project.
#-----------------------------------------------------------------

set proj_name  zynq_logic_analyzer_rtl
set part       xc7z010clg400-1
set root_dir   [file normalize [file dirname [info script]]/..]
set out_dir    $root_dir/build

# s9 = Antminer S9 pins from constraints/antminer_s9_pins.tcl,
# generic = pins by hand in constraints/logic_analyzer.xdc
set board      s9
# Probe pins (1..32): the NUM_PROBES generic of system_top
set num_probes 16

file mkdir $out_dir
create_project $proj_name $out_dir/$proj_name -part $part -force

#-----------------------------------------------------------------
# Sources
#-----------------------------------------------------------------
add_files -norecurse [glob $root_dir/rtl/core/*.v]
add_files -norecurse [list \
    $root_dir/rtl/la_rst_sync.v \
    $root_dir/rtl/la_probe_adapter.v \
    $root_dir/rtl/logic_analyzer_axi.v \
    $root_dir/rtl/ps7_axi3_to_axilite.v \
    $root_dir/rtl/system_top.v]

set_property is_global_include true [get_files */logic_capture_defs.v]
set_property include_dirs [list $root_dir/rtl/core] [current_fileset]
set_property top system_top [current_fileset]
set_property generic "NUM_PROBES=$num_probes" [current_fileset]

add_files -fileset constrs_1 -norecurse $root_dir/constraints/logic_analyzer.xdc
if {$board eq "s9"} {
    # system_top has no external clock input
    source $root_dir/scripts/s9_constraints.tcl
    add_files -fileset constrs_1 -norecurse [olb_s9_write_xdc \
        $root_dir/constraints/antminer_s9_pins.tcl $num_probes 0 \
        $out_dir/antminer_s9_probes.xdc]
} elseif {$board ne "generic"} {
    error "board must be s9 or generic"
}

#-----------------------------------------------------------------
# PS7 IP
#-----------------------------------------------------------------
create_ip -name processing_system7 -vendor xilinx.com -library ip \
          -module_name processing_system7_0

# HP0 stays 32 bits here: system_top.v connects the 32-bit capture master
# straight to the port, without an interconnect. The PS must then have
# AFI0 32BitEn set; this design's own ps7_init does that, a boot loader
# with a fixed PS configuration (the Alpine S9 SPL) does not. In that case
# start olb-server with --afi32 0 (olb-la-test -A 0), or use the block
# design flow, which keeps HP0 at its 64-bit reset state.

set_property -dict [list \
    CONFIG.PCW_USE_M_AXI_GP0            {1} \
    CONFIG.PCW_USE_S_AXI_HP0            {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH     {32} \
    CONFIG.PCW_EN_CLK0_PORT             {1} \
    CONFIG.PCW_EN_CLK1_PORT             {1} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
    CONFIG.PCW_FPGA1_PERIPHERAL_FREQMHZ {100} \
] [get_ips processing_system7_0]

generate_target all [get_files processing_system7_0.xci]

update_compile_order -fileset sources_1

#-----------------------------------------------------------------
# Address decode note
#
# With no interconnect in the design the PS GP0 address map is flat:
# whatever the CPU writes in the GP0 window (0x4000_0000 - 0x7FFF_FFFF)
# lands on the bridge, and only address[7:0] is decoded by the
# register file. Use 0x4000_0000 as the register base from software,
# or add an address decoder in system_top.v if you put more than one
# peripheral on GP0.
#-----------------------------------------------------------------

puts "INFO: project created (top = system_top)."

#launch_runs impl_1 -to_step write_bitstream -jobs 8
#wait_on_run impl_1
