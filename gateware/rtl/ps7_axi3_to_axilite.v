//-----------------------------------------------------------------
//                         open-logic-bit
//                      Zynq-7000 (PL) port
//
//  License: Apache 2.0
//-----------------------------------------------------------------
//  ps7_axi3_to_axilite
//
//  Minimal glue between the PS M_AXI_GP0 port (AXI3, 32-bit data,
//  12-bit ID) and the AXI4-Lite register slave of logic_analyzer_axi.
//
//  Only needed for the "no block design" flow (system_top.v). In a
//  block design the AXI Interconnect / SmartConnect does this for you.
//
//  Assumptions (valid for CPU MMIO accesses from Linux / bare metal):
//    - single beat transfers only (AWLEN = ARLEN = 0)
//    - one outstanding read and one outstanding write at a time; this
//      is enforced by the slave itself (AWREADY drops while BVALID is
//      pending, ARREADY drops while RVALID is pending)
//-----------------------------------------------------------------
module ps7_axi3_to_axilite
#(
     parameter ID_W   = 12
    ,parameter ADDR_W = 12
)
(
     input               clk_i
    ,input               rst_i          // Active high

    // AXI3 slave side (from PS M_AXI_GP0)
    ,input  [ID_W-1:0]   s_awid_i
    ,input  [31:0]       s_awaddr_i
    ,input  [ 3:0]       s_awlen_i
    ,input  [ 2:0]       s_awsize_i
    ,input  [ 1:0]       s_awburst_i
    ,input  [ 2:0]       s_awprot_i
    ,input               s_awvalid_i
    ,output              s_awready_o
    ,input  [ID_W-1:0]   s_wid_i
    ,input  [31:0]       s_wdata_i
    ,input  [ 3:0]       s_wstrb_i
    ,input               s_wlast_i
    ,input               s_wvalid_i
    ,output              s_wready_o
    ,output [ID_W-1:0]   s_bid_o
    ,output [ 1:0]       s_bresp_o
    ,output              s_bvalid_o
    ,input               s_bready_i
    ,input  [ID_W-1:0]   s_arid_i
    ,input  [31:0]       s_araddr_i
    ,input  [ 3:0]       s_arlen_i
    ,input  [ 2:0]       s_arsize_i
    ,input  [ 1:0]       s_arburst_i
    ,input  [ 2:0]       s_arprot_i
    ,input               s_arvalid_i
    ,output              s_arready_o
    ,output [ID_W-1:0]   s_rid_o
    ,output [31:0]       s_rdata_o
    ,output [ 1:0]       s_rresp_o
    ,output              s_rlast_o
    ,output              s_rvalid_o
    ,input               s_rready_i

    // AXI4-Lite master side (to logic_analyzer_axi)
    ,output [ADDR_W-1:0] m_awaddr_o
    ,output [ 2:0]       m_awprot_o
    ,output              m_awvalid_o
    ,input               m_awready_i
    ,output [31:0]       m_wdata_o
    ,output [ 3:0]       m_wstrb_o
    ,output              m_wvalid_o
    ,input               m_wready_i
    ,input  [ 1:0]       m_bresp_i
    ,input               m_bvalid_i
    ,output              m_bready_o
    ,output [ADDR_W-1:0] m_araddr_o
    ,output [ 2:0]       m_arprot_o
    ,output              m_arvalid_o
    ,input               m_arready_i
    ,input  [31:0]       m_rdata_i
    ,input  [ 1:0]       m_rresp_i
    ,input               m_rvalid_i
    ,output              m_rready_o
);

// Unused AXI3 qualifiers (single beat, INCR assumed)
wire _unused_w = &{1'b0, s_awlen_i, s_awsize_i, s_awburst_i,
                   s_arlen_i, s_arsize_i, s_arburst_i, s_wid_i, s_wlast_i};

//-----------------------------------------------------------------
// Write channel
//-----------------------------------------------------------------
reg [ID_W-1:0] awid_q;

always @ (posedge clk_i)
if (rst_i)
    awid_q <= {ID_W{1'b0}};
else if (s_awvalid_i && s_awready_o)
    awid_q <= s_awid_i;

assign m_awaddr_o  = s_awaddr_i[ADDR_W-1:0];
assign m_awprot_o  = s_awprot_i;
assign m_awvalid_o = s_awvalid_i;
assign s_awready_o = m_awready_i;

assign m_wdata_o   = s_wdata_i;
assign m_wstrb_o   = s_wstrb_i;
assign m_wvalid_o  = s_wvalid_i;
assign s_wready_o  = m_wready_i;

assign s_bid_o     = awid_q;
assign s_bresp_o   = m_bresp_i;
assign s_bvalid_o  = m_bvalid_i;
assign m_bready_o  = s_bready_i;

//-----------------------------------------------------------------
// Read channel
//-----------------------------------------------------------------
reg [ID_W-1:0] arid_q;

always @ (posedge clk_i)
if (rst_i)
    arid_q <= {ID_W{1'b0}};
else if (s_arvalid_i && s_arready_o)
    arid_q <= s_arid_i;

assign m_araddr_o  = s_araddr_i[ADDR_W-1:0];
assign m_arprot_o  = s_arprot_i;
assign m_arvalid_o = s_arvalid_i;
assign s_arready_o = m_arready_i;

assign s_rid_o     = arid_q;
assign s_rdata_o   = m_rdata_i;
assign s_rresp_o   = m_rresp_i;
assign s_rlast_o   = 1'b1;      // Single beat only
assign s_rvalid_o  = m_rvalid_i;
assign m_rready_o  = s_rready_i;

endmodule
