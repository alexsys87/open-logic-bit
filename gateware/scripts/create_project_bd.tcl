#-----------------------------------------------------------------
# open-logic-bit / Zynq-7010 - block design build script
#
#   vivado -mode batch -source scripts/create_project_bd.tcl
#
# Creates a project with:
#   PS7 -> M_AXI_GP0 -> AXI Interconnect -> logic_analyzer_axi S_AXI
#   logic_analyzer_axi M_AXI -> AXI Interconnect -> PS7 S_AXI_HP0
#
# NOTE: the PS7 DDR / MIO configuration below is NOT board specific.
# Replace the "PS configuration" section with the settings from your
# existing working project (Vivado: File > Export > Export Block
# Design, or copy the CONFIG.PCW_* properties out of your .bd/.xci),
# otherwise the PS will not bring up DDR on your hardware.
#-----------------------------------------------------------------

set proj_name  zynq_logic_analyzer
set part       xc7z010clg400-1
set bd_name    system
set root_dir   [file normalize [file dirname [info script]]/..]
set out_dir    $root_dir/build

#-----------------------------------------------------------------
# User settings
#-----------------------------------------------------------------
# s9      = Antminer S9 control board: the probe (and external clock)
#           pins come from constraints/antminer_s9_pins.tcl, written to
#           build/antminer_s9_probes.xdc for exactly num_probes pins
# generic = fill in the pins in constraints/logic_analyzer.xdc by hand
set board           s9

# Number of probe pins on the board (1..32)
set num_probes      16

# 1 = sample from an external clock pin (ext_clk_i), selectable at run
#     time through LA_BUFFER_CFG.CLK_SRC. Needs a clock capable pin and
#     a create_clock in the XDC.
# 0 = always sample from FCLK_CLK1; ext_clk_i is tied off internally
set ext_clk_support 0

# 1 = bring the three status signals out as led_* ports. Every port of
#     the top level needs a pin in the XDC, otherwise write_bitstream
#     fails with NSTD-1 / UCIO-1. Leave at 0 until the pins are known.
set status_leds     0

# libsigrok only accepts 16, 24 or 32 channels - round the pin count up
if {$num_probes < 1 || $num_probes > 32} {
    error "num_probes must be between 1 and 32"
} elseif {$num_probes <= 16} {
    set num_channels 16
} elseif {$num_probes <= 24} {
    set num_channels 24
} else {
    set num_channels 32
}

file mkdir $out_dir
create_project $proj_name $out_dir/$proj_name -part $part -force

#-----------------------------------------------------------------
# Sources
#-----------------------------------------------------------------
add_files -norecurse [glob $root_dir/rtl/core/*.v]
add_files -norecurse $root_dir/rtl/la_rst_sync.v
add_files -norecurse $root_dir/rtl/la_probe_adapter.v
add_files -norecurse $root_dir/rtl/logic_analyzer_axi.v
set_property is_global_include true [get_files */logic_capture_defs.v]
set_property include_dirs [list $root_dir/rtl/core] [current_fileset]

add_files -fileset constrs_1 -norecurse $root_dir/constraints/logic_analyzer.xdc
if {$board eq "s9"} {
    source $root_dir/scripts/s9_constraints.tcl
    add_files -fileset constrs_1 -norecurse [olb_s9_write_xdc \
        $root_dir/constraints/antminer_s9_pins.tcl $num_probes \
        $ext_clk_support $out_dir/antminer_s9_probes.xdc]
} elseif {$board ne "generic"} {
    error "board must be s9 or generic"
}

update_compile_order -fileset sources_1

#-----------------------------------------------------------------
# Block design
#-----------------------------------------------------------------
create_bd_design $bd_name

# --- PS configuration (REPLACE with your board's settings) --------
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7]
set_property -dict [list \
    CONFIG.PCW_USE_M_AXI_GP0              {1} \
    CONFIG.PCW_USE_S_AXI_HP0              {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH       {64} \
    CONFIG.PCW_EN_CLK0_PORT               {1} \
    CONFIG.PCW_EN_CLK1_PORT               {1} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ   {100} \
    CONFIG.PCW_FPGA1_PERIPHERAL_FREQMHZ   {100} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT       {0} \
] $ps
# ------------------------------------------------------------------

# Logic analyzer, added straight from RTL. The S_AXI / M_AXI bus
# interfaces and the clock association come from the X_INTERFACE_*
# attributes in logic_analyzer_axi.v.
set la [create_bd_cell -type module -reference logic_analyzer_axi la]
set_property -dict [list \
    CONFIG.NUM_CHANNELS    $num_channels \
    CONFIG.EXT_CLK_SUPPORT $ext_clk_support \
] $la

# Reset generator for the PL
set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst_100]

connect_bd_net [get_bd_pins ps7/FCLK_CLK0]     [get_bd_pins rst_100/slowest_sync_clk]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst_100/ext_reset_in]

connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins la/s_axi_aclk]
connect_bd_net [get_bd_pins ps7/FCLK_CLK1] [get_bd_pins la/sample_clk_i]
connect_bd_net [get_bd_pins rst_100/peripheral_aresetn] [get_bd_pins la/s_axi_aresetn]

# Probes: the adapter exposes only the pins that exist on the board and
# zero fills the rest of the 32 capture channels internally.
set probes [create_bd_cell -type module -reference la_probe_adapter probes]
set_property -dict [list CONFIG.NUM_PROBES $num_probes] $probes

create_bd_port -dir I -from [expr {$num_probes-1}] -to 0 probes_i
connect_bd_net [get_bd_ports probes_i]      [get_bd_pins probes/probes_i]
connect_bd_net [get_bd_pins probes/probe_o] [get_bd_pins la/probe_i]

# External sample clock: a real port only when it is used
if {$ext_clk_support} {
    create_bd_port -dir I -type clk ext_clk_i
    connect_bd_net [get_bd_ports ext_clk_i] [get_bd_pins la/ext_clk_i]
} else {
    set gnd [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant ext_clk_tie]
    set_property -dict [list CONFIG.CONST_VAL {0} CONFIG.CONST_WIDTH {1}] $gnd
    connect_bd_net [get_bd_pins ext_clk_tie/dout] [get_bd_pins la/ext_clk_i]
}

# Status outputs (optional, see status_leds above)
if {$status_leds} {
    foreach {port pin} {led_enabled_o   status_enabled_o \
                        led_triggered_o status_triggered_o \
                        led_overflow_o  status_overflow_o} {
        create_bd_port -dir O $port
        connect_bd_net [get_bd_ports $port] [get_bd_pins la/$pin]
    }
}

# Register path: GP0 -> LA S_AXI
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config [list \
    Master {/ps7/M_AXI_GP0} Clk_master {/ps7/FCLK_CLK0} \
    Clk_slave {/ps7/FCLK_CLK0} Clk_xbar {/ps7/FCLK_CLK0} \
    Slave {/la/S_AXI} intc_ip {New AXI Interconnect} \
    master_apm {0}] [get_bd_intf_pins la/S_AXI]

# Capture data path: LA M_AXI -> HP0
# HP0 is 64 bits wide, the reset state of the PS (AFI 32BitEn = 0), and the
# interconnect upsizes the 32-bit capture master. A 32-bit HP port works
# only if the boot loader runs this design's ps7_init, which sets 32BitEn;
# a boot loader with a fixed PS configuration (the Alpine S9 SPL) keeps
# every HP port at 64 bits and a 32-bit port then loses every other word.
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config [list \
    Master {/la/M_AXI} Clk_master {/ps7/FCLK_CLK0} \
    Clk_slave {/ps7/FCLK_CLK0} Clk_xbar {/ps7/FCLK_CLK0} \
    Slave {/ps7/S_AXI_HP0} intc_ip {New AXI Interconnect} \
    master_apm {0}] [get_bd_intf_pins ps7/S_AXI_HP0]

# Register block at 0x43C0_0000, 4 KB
assign_bd_address
set seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data] \
         -filter {NAME =~ *la*}]
if {[llength $seg]} {
    set_property offset 0x43C00000 $seg
    set_property range  4K         $seg
}

# The capture master must see the whole of DDR
set ddr_seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces la/M_AXI] \
             -filter {NAME =~ *DDR*}]
foreach s $ddr_seg { set_property range 512M $s }

regenerate_bd_layout
validate_bd_design
save_bd_design

#-----------------------------------------------------------------
# Wrapper + build
#-----------------------------------------------------------------
make_wrapper -files [get_files $bd_name.bd] -top
add_files -norecurse $out_dir/$proj_name/$proj_name.gen/sources_1/bd/$bd_name/hdl/${bd_name}_wrapper.v
set_property top ${bd_name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

puts "INFO: project created: $num_probes probe pins, NUM_CHANNELS = $num_channels"
if {$board eq "s9"} {
    puts "INFO: probe pins: build/antminer_s9_probes.xdc (from constraints/antminer_s9_pins.tcl)"
    puts "INFO: fill in the PS7 board settings before building."
} else {
    puts "INFO: fill in the PS7 board settings and the pin locations in"
    puts "INFO: constraints/logic_analyzer.xdc before building."
}

# Uncomment to build straight through:
#launch_runs impl_1 -to_step write_bitstream -jobs 8
#wait_on_run impl_1
#write_hw_platform -fixed -include_bit -force $out_dir/$proj_name.xsa
