//-----------------------------------------------------------------
//                         open-logic-bit
//                      Zynq-7000 (PL) port
//
//  Original gateware: github.com/ultraembedded/openlogicbit
//  License: Apache 2.0
//-----------------------------------------------------------------
//  logic_analyzer_axi
//
//  Single clock domain wrapper around the openlogicbit capture engine:
//
//    * S_AXI    - AXI4-Lite slave, register file (see logic_capture_defs.v)
//    * M_AXI    - AXI4 master, writes captured (RLE encoded) samples
//                 straight into PS DDR via an S_AXI_HP port
//    * probe_i  - up to 32 logic analyzer inputs
//
//  Differences vs. the original Digilent Digital Discovery build:
//    - the FT245/FTDI host interface, the AXI arbiter, the AXI4-Lite tap
//      and both AXI CDC blocks are gone: the PS is the host and the PS
//      reaches DDR on its own, so no data path back through the PL is
//      needed
//    - core, register and memory interfaces all run on one clock
//      (typically FCLK_CLK0 = 100 MHz). The sample domain is separate
//      (capture_rle contains its own CDC FIFO). The sample clock must
//      not be faster than s_axi_aclk; if it is, STS.DATA_LOSS is set.
//
//  Burst behaviour (relevant for the S_AXI_HP connection):
//    - writes only, INCR bursts of 1 or 8 beats, 32-bit, 32-byte aligned,
//      never crossing a 4 KB boundary -> directly compatible with the
//      AXI3 S_AXI_HP slave (AWLEN[3:0]).
//
//  The X_INTERFACE_* attributes fix the bus interface names (S_AXI,
//  M_AXI) and the clock/reset association when the module is added to
//  a block design as a module reference, instead of relying on name
//  based inference.
//-----------------------------------------------------------------
module logic_analyzer_axi
#(
     parameter NUM_CHANNELS    = 32   // Reported in LA_BUFFER_STS: 16, 24 or 32
    ,parameter AXI_ID          = 0    // ID used on the M_AXI master port
    ,parameter EXT_CLK_SUPPORT = 0    // 1 = instantiate BUFGMUX for ext clock
)
(
    //-------------------------------------------------------------
    // Clocking / reset
    //-------------------------------------------------------------
    // Core + AXI clock (register file, capture buffer, DDR writes)
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI:M_AXI, ASSOCIATED_RESET s_axi_aresetn" *)
     input           s_axi_aclk
    ,(* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_aresetn RST" *)
     (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
     input           s_axi_aresetn      // Active low

    // Sample domain
    ,(* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 sample_clk_i CLK" *)
     input           sample_clk_i       // Internal sample clock (e.g. FCLK_CLK1)
    ,(* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 ext_clk_i CLK" *)
     input           ext_clk_i          // External sample clock (EXT_CLK_SUPPORT=1)

    //-------------------------------------------------------------
    // Probes
    //-------------------------------------------------------------
    ,input  [ 31:0]  probe_i

    //-------------------------------------------------------------
    // AXI4-Lite slave - control / status
    //-------------------------------------------------------------
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)
     (* X_INTERFACE_PARAMETER = "PROTOCOL AXI4LITE, DATA_WIDTH 32, ADDR_WIDTH 12" *)
     input  [ 11:0]  s_axi_awaddr
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWPROT" *)
     input  [  2:0]  s_axi_awprot
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *)
     input           s_axi_awvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *)
     output          s_axi_awready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)
     input  [ 31:0]  s_axi_wdata
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)
     input  [  3:0]  s_axi_wstrb
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)
     input           s_axi_wvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)
     output          s_axi_wready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)
     output [  1:0]  s_axi_bresp
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)
     output          s_axi_bvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)
     input           s_axi_bready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)
     input  [ 11:0]  s_axi_araddr
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARPROT" *)
     input  [  2:0]  s_axi_arprot
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *)
     input           s_axi_arvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *)
     output          s_axi_arready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)
     output [ 31:0]  s_axi_rdata
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)
     output [  1:0]  s_axi_rresp
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)
     output          s_axi_rvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)
     input           s_axi_rready

    //-------------------------------------------------------------
    // AXI4 master - capture data to DDR (write only in practice)
    //-------------------------------------------------------------
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWID" *)
     (* X_INTERFACE_PARAMETER = "PROTOCOL AXI4, DATA_WIDTH 32, ID_WIDTH 4, MAX_BURST_LENGTH 8, NUM_READ_OUTSTANDING 1, NUM_WRITE_OUTSTANDING 16, SUPPORTS_NARROW_BURST 0" *)
     output [  3:0]  m_axi_awid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWADDR" *)
     output [ 31:0]  m_axi_awaddr
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWLEN" *)
     output [  7:0]  m_axi_awlen
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWSIZE" *)
     output [  2:0]  m_axi_awsize
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWBURST" *)
     output [  1:0]  m_axi_awburst
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWLOCK" *)
     output          m_axi_awlock
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWCACHE" *)
     output [  3:0]  m_axi_awcache
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWPROT" *)
     output [  2:0]  m_axi_awprot
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWQOS" *)
     output [  3:0]  m_axi_awqos
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWVALID" *)
     output          m_axi_awvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWREADY" *)
     input           m_axi_awready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WDATA" *)
     output [ 31:0]  m_axi_wdata
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WSTRB" *)
     output [  3:0]  m_axi_wstrb
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WLAST" *)
     output          m_axi_wlast
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WVALID" *)
     output          m_axi_wvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WREADY" *)
     input           m_axi_wready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BID" *)
     input  [  3:0]  m_axi_bid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BRESP" *)
     input  [  1:0]  m_axi_bresp
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BVALID" *)
     input           m_axi_bvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BREADY" *)
     output          m_axi_bready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARID" *)
     output [  3:0]  m_axi_arid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARADDR" *)
     output [ 31:0]  m_axi_araddr
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARLEN" *)
     output [  7:0]  m_axi_arlen
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARSIZE" *)
     output [  2:0]  m_axi_arsize
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARBURST" *)
     output [  1:0]  m_axi_arburst
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARLOCK" *)
     output          m_axi_arlock
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARCACHE" *)
     output [  3:0]  m_axi_arcache
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARPROT" *)
     output [  2:0]  m_axi_arprot
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARQOS" *)
     output [  3:0]  m_axi_arqos
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARVALID" *)
     output          m_axi_arvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARREADY" *)
     input           m_axi_arready
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RID" *)
     input  [  3:0]  m_axi_rid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RDATA" *)
     input  [ 31:0]  m_axi_rdata
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RRESP" *)
     input  [  1:0]  m_axi_rresp
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RLAST" *)
     input           m_axi_rlast
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RVALID" *)
     input           m_axi_rvalid
    ,(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RREADY" *)
     output          m_axi_rready

    //-------------------------------------------------------------
    // Status (LEDs / debug)
    //-------------------------------------------------------------
    ,output          status_enabled_o
    ,output          status_triggered_o
    ,output          status_overflow_o
    ,output          cfg_clk_src_ext_o
);

//-----------------------------------------------------------------
// Parameter check
//
// libsigrok selects the capture width from the reported channel count
// and rejects anything other than 16, 24 or 32. An unsupported value
// stops elaboration with the offending name in the message.
//-----------------------------------------------------------------
generate
if ((NUM_CHANNELS != 16) && (NUM_CHANNELS != 24) && (NUM_CHANNELS != 32))
begin : g_bad_param
    ERROR_NUM_CHANNELS_must_be_16_24_or_32 u_err ();
end
endgenerate

//-----------------------------------------------------------------
// Clocks and resets
//-----------------------------------------------------------------
wire clk_w = s_axi_aclk;
wire rst_w = ~s_axi_aresetn;   // Core uses active high, synchronous reset

// Sample clock selection
wire sample_clk_w;
wire sample_rst_w;
wire cfg_clk_src_ext_w;

generate
if (EXT_CLK_SUPPORT != 0)
begin : g_ext_clk
    // Glitchless clock mux. Note: only switch the source while the
    // capture engine is disabled (LA_BUFFER_CFG.ENABLED = 0).
    BUFGMUX_CTRL u_clk_mux
    (
         .I0(sample_clk_i)
        ,.I1(ext_clk_i)
        ,.S (cfg_clk_src_ext_w)
        ,.O (sample_clk_w)
    );
end
else
begin : g_int_clk
    assign sample_clk_w = sample_clk_i;
end
endgenerate

la_rst_sync u_sample_rst
(
     .clk_i(sample_clk_w)
    ,.rst_i(rst_w)
    ,.rst_o(sample_rst_w)
);

assign cfg_clk_src_ext_o = cfg_clk_src_ext_w;

//-----------------------------------------------------------------
// Sample capture + RLE compression (sample domain -> core domain)
//-----------------------------------------------------------------
wire [ 3:0] cfg_clk_div_w;
wire [ 1:0] cfg_width_w;
wire        cfg_test_mode_w;

wire        input_valid_w;
wire [31:0] input_data_w;
wire        input_overflow_w;
wire        capture_enabled_w;

capture_rle
u_input
(
     .clk_i(clk_w)
    ,.rst_i(rst_w)
    ,.input_clk_i(sample_clk_w)
    ,.input_rst_i(sample_rst_w)
    ,.input_i(probe_i)
    ,.cfg_clk_div_i(cfg_clk_div_w)
    ,.cfg_width_i(cfg_width_w)
    ,.cfg_test_mode_i(cfg_test_mode_w)
    ,.enable_i(capture_enabled_w)

    ,.valid_o(input_valid_w)
    ,.data_o(input_data_w)
    ,.overflow_o(input_overflow_w)
);

//-----------------------------------------------------------------
// Capture engine + DDR writer
//-----------------------------------------------------------------
logic_capture_mem
#(
     .NUM_CHANNELS(NUM_CHANNELS)
    ,.AXI_ID(AXI_ID)
)
u_capture
(
     .clk_i(clk_w)
    ,.rst_i(rst_w)

    // AXI4-Lite register interface
    ,.cfg_awvalid_i(s_axi_awvalid)
    ,.cfg_awaddr_i({20'b0, s_axi_awaddr})
    ,.cfg_wvalid_i(s_axi_wvalid)
    ,.cfg_wdata_i(s_axi_wdata)
    ,.cfg_wstrb_i(s_axi_wstrb)
    ,.cfg_bready_i(s_axi_bready)
    ,.cfg_arvalid_i(s_axi_arvalid)
    ,.cfg_araddr_i({20'b0, s_axi_araddr})
    ,.cfg_rready_i(s_axi_rready)
    ,.cfg_awready_o(s_axi_awready)
    ,.cfg_wready_o(s_axi_wready)
    ,.cfg_bvalid_o(s_axi_bvalid)
    ,.cfg_bresp_o(s_axi_bresp)
    ,.cfg_arready_o(s_axi_arready)
    ,.cfg_rvalid_o(s_axi_rvalid)
    ,.cfg_rdata_o(s_axi_rdata)
    ,.cfg_rresp_o(s_axi_rresp)

    // Samples in
    ,.input_valid_i(input_valid_w)
    ,.input_data_i(input_data_w)
    ,.input_overflow_i(input_overflow_w)

    // AXI4 master out
    ,.outport_awvalid_o(m_axi_awvalid)
    ,.outport_awaddr_o(m_axi_awaddr)
    ,.outport_awid_o(m_axi_awid)
    ,.outport_awlen_o(m_axi_awlen)
    ,.outport_awburst_o(m_axi_awburst)
    ,.outport_awready_i(m_axi_awready)
    ,.outport_wvalid_o(m_axi_wvalid)
    ,.outport_wdata_o(m_axi_wdata)
    ,.outport_wstrb_o(m_axi_wstrb)
    ,.outport_wlast_o(m_axi_wlast)
    ,.outport_wready_i(m_axi_wready)
    ,.outport_bvalid_i(m_axi_bvalid)
    ,.outport_bresp_i(m_axi_bresp)
    ,.outport_bid_i(m_axi_bid)
    ,.outport_bready_o(m_axi_bready)
    ,.outport_arvalid_o(m_axi_arvalid)
    ,.outport_araddr_o(m_axi_araddr)
    ,.outport_arid_o(m_axi_arid)
    ,.outport_arlen_o(m_axi_arlen)
    ,.outport_arburst_o(m_axi_arburst)
    ,.outport_arready_i(m_axi_arready)
    ,.outport_rvalid_i(m_axi_rvalid)
    ,.outport_rdata_i(m_axi_rdata)
    ,.outport_rresp_i(m_axi_rresp)
    ,.outport_rid_i(m_axi_rid)
    ,.outport_rlast_i(m_axi_rlast)
    ,.outport_rready_o(m_axi_rready)

    // Sample config
    ,.cfg_clk_src_ext_o(cfg_clk_src_ext_w)
    ,.cfg_clk_div_o(cfg_clk_div_w)
    ,.cfg_width_o(cfg_width_w)
    ,.cfg_test_mode_o(cfg_test_mode_w)

    // Status
    ,.status_enabled_o(capture_enabled_w)
    ,.status_triggered_o(status_triggered_o)
    ,.status_overflow_o(status_overflow_o)
);

assign status_enabled_o = capture_enabled_w;

//-----------------------------------------------------------------
// AXI4 master - constant signals
//-----------------------------------------------------------------
assign m_axi_awsize  = 3'b010;   // 4 bytes / beat
assign m_axi_awlock  = 1'b0;
assign m_axi_awcache = 4'b0011;  // Normal, non-cacheable, bufferable
assign m_axi_awprot  = 3'b000;
assign m_axi_awqos   = 4'b0000;

assign m_axi_arsize  = 3'b010;
assign m_axi_arlock  = 1'b0;
assign m_axi_arcache = 4'b0011;
assign m_axi_arprot  = 3'b000;
assign m_axi_arqos   = 4'b0000;

endmodule
