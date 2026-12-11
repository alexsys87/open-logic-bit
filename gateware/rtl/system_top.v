//-----------------------------------------------------------------
//                         open-logic-bit
//                      Zynq-7010 (PL) port
//
//  License: Apache 2.0
//-----------------------------------------------------------------
//  system_top
//
//  Top level for the "no block design" flow: the PS7 hard macro is
//  instantiated directly as the IP 'processing_system7_0' (created by
//  scripts/create_project_rtl.tcl), and the logic analyzer is wired to
//  M_AXI_GP0 (registers) and S_AXI_HP0 (capture data -> DDR).
//
//  Only NUM_PROBES probe pins leave the chip (la_probe_adapter zero
//  fills the rest), so every top level port can be given a pin in the
//  XDC - write_bitstream rejects unconstrained ports (NSTD-1/UCIO-1).
//  The external sample clock and the status LEDs are left out for the
//  same reason. To add them: create the port, give it a pin, connect
//  it to u_la (ext_clk_i needs EXT_CLK_SUPPORT=1 and a clock capable
//  pin).
//
//  Clocking:
//    FCLK_CLK0 -> core / AXI clock  (100 MHz)
//    FCLK_CLK1 -> sample clock      (100 MHz; libsigrok assumes the
//                                    sample base rate is 100 MHz when
//                                    it computes CLK_DIV)
//
//  If you prefer a block design, use scripts/create_project_bd.tcl and
//  ignore this file: there logic_analyzer_axi is dropped straight into
//  the BD and the interconnect handles the AXI4 <-> AXI3 conversion.
//-----------------------------------------------------------------
module system_top
#(
     parameter NUM_PROBES = 16       // Probe pins on the board, 1..32
)
(
    // PS DDR / fixed IO
     inout  [14:0]  DDR_Addr
    ,inout  [ 2:0]  DDR_BankAddr
    ,inout          DDR_CAS_n
    ,inout          DDR_CKE
    ,inout          DDR_CS_n
    ,inout          DDR_Clk
    ,inout          DDR_Clk_n
    ,inout  [ 3:0]  DDR_DM
    ,inout  [31:0]  DDR_DQ
    ,inout  [ 3:0]  DDR_DQS
    ,inout  [ 3:0]  DDR_DQS_n
    ,inout          DDR_DRSTB
    ,inout          DDR_ODT
    ,inout          DDR_RAS_n
    ,inout          DDR_VRN
    ,inout          DDR_VRP
    ,inout          DDR_WEB
    ,inout  [53:0]  MIO
    ,inout          PS_CLK
    ,inout          PS_PORB
    ,inout          PS_SRSTB

    // Logic analyzer probes
    ,input  [NUM_PROBES-1:0] probes_i
);

// libsigrok only accepts 16, 24 or 32 channels - round the pin count up
localparam NUM_CHANNELS = (NUM_PROBES <= 16) ? 16 :
                          (NUM_PROBES <= 24) ? 24 : 32;

//-----------------------------------------------------------------
// Probes: NUM_PROBES pins -> 32 capture channels
//-----------------------------------------------------------------
wire [31:0] probe_w;

la_probe_adapter
#( .NUM_PROBES(NUM_PROBES) )
u_probes
(
     .probes_i(probes_i)
    ,.probe_o(probe_w)
);

//-----------------------------------------------------------------
// Clocks / reset
//-----------------------------------------------------------------
wire clk_w;         // FCLK_CLK0 - core + AXI
wire sample_clk_w;  // FCLK_CLK1 - sample domain
wire resetn_w;      // FCLK_RESET0_N

//-----------------------------------------------------------------
// M_AXI_GP0 (AXI3) - register access
//-----------------------------------------------------------------
wire [11:0]  gp0_awid_w;
wire [31:0]  gp0_awaddr_w;
wire [ 3:0]  gp0_awlen_w;
wire [ 2:0]  gp0_awsize_w;
wire [ 1:0]  gp0_awburst_w;
wire [ 1:0]  gp0_awlock_w;
wire [ 3:0]  gp0_awcache_w;
wire [ 2:0]  gp0_awprot_w;
wire [ 3:0]  gp0_awqos_w;
wire         gp0_awvalid_w;
wire         gp0_awready_w;
wire [11:0]  gp0_wid_w;
wire [31:0]  gp0_wdata_w;
wire [ 3:0]  gp0_wstrb_w;
wire         gp0_wlast_w;
wire         gp0_wvalid_w;
wire         gp0_wready_w;
wire [11:0]  gp0_bid_w;
wire [ 1:0]  gp0_bresp_w;
wire         gp0_bvalid_w;
wire         gp0_bready_w;
wire [11:0]  gp0_arid_w;
wire [31:0]  gp0_araddr_w;
wire [ 3:0]  gp0_arlen_w;
wire [ 2:0]  gp0_arsize_w;
wire [ 1:0]  gp0_arburst_w;
wire [ 1:0]  gp0_arlock_w;
wire [ 3:0]  gp0_arcache_w;
wire [ 2:0]  gp0_arprot_w;
wire [ 3:0]  gp0_arqos_w;
wire         gp0_arvalid_w;
wire         gp0_arready_w;
wire [11:0]  gp0_rid_w;
wire [31:0]  gp0_rdata_w;
wire [ 1:0]  gp0_rresp_w;
wire         gp0_rlast_w;
wire         gp0_rvalid_w;
wire         gp0_rready_w;

//-----------------------------------------------------------------
// AXI4-Lite between the bridge and the core
//-----------------------------------------------------------------
wire [11:0]  lite_awaddr_w;
wire [ 2:0]  lite_awprot_w;
wire         lite_awvalid_w;
wire         lite_awready_w;
wire [31:0]  lite_wdata_w;
wire [ 3:0]  lite_wstrb_w;
wire         lite_wvalid_w;
wire         lite_wready_w;
wire [ 1:0]  lite_bresp_w;
wire         lite_bvalid_w;
wire         lite_bready_w;
wire [11:0]  lite_araddr_w;
wire [ 2:0]  lite_arprot_w;
wire         lite_arvalid_w;
wire         lite_arready_w;
wire [31:0]  lite_rdata_w;
wire [ 1:0]  lite_rresp_w;
wire         lite_rvalid_w;
wire         lite_rready_w;

//-----------------------------------------------------------------
// S_AXI_HP0 - capture data to DDR
//-----------------------------------------------------------------
wire [ 3:0]  hp0_awid_w;
wire [31:0]  hp0_awaddr_w;
wire [ 7:0]  hp0_awlen_w;
wire [ 2:0]  hp0_awsize_w;
wire [ 1:0]  hp0_awburst_w;
wire         hp0_awlock_w;
wire [ 3:0]  hp0_awcache_w;
wire [ 2:0]  hp0_awprot_w;
wire [ 3:0]  hp0_awqos_w;
wire         hp0_awvalid_w;
wire         hp0_awready_w;
wire [31:0]  hp0_wdata_w;
wire [ 3:0]  hp0_wstrb_w;
wire         hp0_wlast_w;
wire         hp0_wvalid_w;
wire         hp0_wready_w;
wire [ 5:0]  hp0_bid_w;
wire [ 1:0]  hp0_bresp_w;
wire         hp0_bvalid_w;
wire         hp0_bready_w;
wire [ 3:0]  hp0_arid_w;
wire [31:0]  hp0_araddr_w;
wire [ 7:0]  hp0_arlen_w;
wire [ 2:0]  hp0_arsize_w;
wire [ 1:0]  hp0_arburst_w;
wire         hp0_arlock_w;
wire [ 3:0]  hp0_arcache_w;
wire [ 2:0]  hp0_arprot_w;
wire [ 3:0]  hp0_arqos_w;
wire         hp0_arvalid_w;
wire         hp0_arready_w;
wire [ 5:0]  hp0_rid_w;
wire [31:0]  hp0_rdata_w;
wire [ 1:0]  hp0_rresp_w;
wire         hp0_rlast_w;
wire         hp0_rvalid_w;
wire         hp0_rready_w;

//-----------------------------------------------------------------
// PS7
//-----------------------------------------------------------------
processing_system7_0
u_ps
(
     .DDR_Addr(DDR_Addr)
    ,.DDR_BankAddr(DDR_BankAddr)
    ,.DDR_CAS_n(DDR_CAS_n)
    ,.DDR_CKE(DDR_CKE)
    ,.DDR_CS_n(DDR_CS_n)
    ,.DDR_Clk(DDR_Clk)
    ,.DDR_Clk_n(DDR_Clk_n)
    ,.DDR_DM(DDR_DM)
    ,.DDR_DQ(DDR_DQ)
    ,.DDR_DQS(DDR_DQS)
    ,.DDR_DQS_n(DDR_DQS_n)
    ,.DDR_DRSTB(DDR_DRSTB)
    ,.DDR_ODT(DDR_ODT)
    ,.DDR_RAS_n(DDR_RAS_n)
    ,.DDR_VRN(DDR_VRN)
    ,.DDR_VRP(DDR_VRP)
    ,.DDR_WEB(DDR_WEB)
    ,.MIO(MIO)
    ,.PS_CLK(PS_CLK)
    ,.PS_PORB(PS_PORB)
    ,.PS_SRSTB(PS_SRSTB)

    ,.FCLK_CLK0(clk_w)
    ,.FCLK_CLK1(sample_clk_w)
    ,.FCLK_RESET0_N(resetn_w)

    // M_AXI_GP0
    ,.M_AXI_GP0_ACLK(clk_w)
    ,.M_AXI_GP0_AWID(gp0_awid_w)
    ,.M_AXI_GP0_AWADDR(gp0_awaddr_w)
    ,.M_AXI_GP0_AWLEN(gp0_awlen_w)
    ,.M_AXI_GP0_AWSIZE(gp0_awsize_w)
    ,.M_AXI_GP0_AWBURST(gp0_awburst_w)
    ,.M_AXI_GP0_AWLOCK(gp0_awlock_w)
    ,.M_AXI_GP0_AWCACHE(gp0_awcache_w)
    ,.M_AXI_GP0_AWPROT(gp0_awprot_w)
    ,.M_AXI_GP0_AWQOS(gp0_awqos_w)
    ,.M_AXI_GP0_AWVALID(gp0_awvalid_w)
    ,.M_AXI_GP0_AWREADY(gp0_awready_w)
    ,.M_AXI_GP0_WID(gp0_wid_w)
    ,.M_AXI_GP0_WDATA(gp0_wdata_w)
    ,.M_AXI_GP0_WSTRB(gp0_wstrb_w)
    ,.M_AXI_GP0_WLAST(gp0_wlast_w)
    ,.M_AXI_GP0_WVALID(gp0_wvalid_w)
    ,.M_AXI_GP0_WREADY(gp0_wready_w)
    ,.M_AXI_GP0_BID(gp0_bid_w)
    ,.M_AXI_GP0_BRESP(gp0_bresp_w)
    ,.M_AXI_GP0_BVALID(gp0_bvalid_w)
    ,.M_AXI_GP0_BREADY(gp0_bready_w)
    ,.M_AXI_GP0_ARID(gp0_arid_w)
    ,.M_AXI_GP0_ARADDR(gp0_araddr_w)
    ,.M_AXI_GP0_ARLEN(gp0_arlen_w)
    ,.M_AXI_GP0_ARSIZE(gp0_arsize_w)
    ,.M_AXI_GP0_ARBURST(gp0_arburst_w)
    ,.M_AXI_GP0_ARLOCK(gp0_arlock_w)
    ,.M_AXI_GP0_ARCACHE(gp0_arcache_w)
    ,.M_AXI_GP0_ARPROT(gp0_arprot_w)
    ,.M_AXI_GP0_ARQOS(gp0_arqos_w)
    ,.M_AXI_GP0_ARVALID(gp0_arvalid_w)
    ,.M_AXI_GP0_ARREADY(gp0_arready_w)
    ,.M_AXI_GP0_RID(gp0_rid_w)
    ,.M_AXI_GP0_RDATA(gp0_rdata_w)
    ,.M_AXI_GP0_RRESP(gp0_rresp_w)
    ,.M_AXI_GP0_RLAST(gp0_rlast_w)
    ,.M_AXI_GP0_RVALID(gp0_rvalid_w)
    ,.M_AXI_GP0_RREADY(gp0_rready_w)

    // S_AXI_HP0 (32-bit data width - see create_project.tcl)
    ,.S_AXI_HP0_ACLK(clk_w)
    ,.S_AXI_HP0_AWID({2'b0, hp0_awid_w})
    ,.S_AXI_HP0_AWADDR(hp0_awaddr_w)
    ,.S_AXI_HP0_AWLEN(hp0_awlen_w[3:0])
    ,.S_AXI_HP0_AWSIZE(hp0_awsize_w)
    ,.S_AXI_HP0_AWBURST(hp0_awburst_w)
    ,.S_AXI_HP0_AWLOCK({1'b0, hp0_awlock_w})
    ,.S_AXI_HP0_AWCACHE(hp0_awcache_w)
    ,.S_AXI_HP0_AWPROT(hp0_awprot_w)
    ,.S_AXI_HP0_AWQOS(hp0_awqos_w)
    ,.S_AXI_HP0_AWVALID(hp0_awvalid_w)
    ,.S_AXI_HP0_AWREADY(hp0_awready_w)
    ,.S_AXI_HP0_WID({2'b0, hp0_awid_w})
    ,.S_AXI_HP0_WDATA(hp0_wdata_w)
    ,.S_AXI_HP0_WSTRB(hp0_wstrb_w)
    ,.S_AXI_HP0_WLAST(hp0_wlast_w)
    ,.S_AXI_HP0_WVALID(hp0_wvalid_w)
    ,.S_AXI_HP0_WREADY(hp0_wready_w)
    ,.S_AXI_HP0_BID(hp0_bid_w)
    ,.S_AXI_HP0_BRESP(hp0_bresp_w)
    ,.S_AXI_HP0_BVALID(hp0_bvalid_w)
    ,.S_AXI_HP0_BREADY(hp0_bready_w)
    ,.S_AXI_HP0_ARID({2'b0, hp0_arid_w})
    ,.S_AXI_HP0_ARADDR(hp0_araddr_w)
    ,.S_AXI_HP0_ARLEN(hp0_arlen_w[3:0])
    ,.S_AXI_HP0_ARSIZE(hp0_arsize_w)
    ,.S_AXI_HP0_ARBURST(hp0_arburst_w)
    ,.S_AXI_HP0_ARLOCK({1'b0, hp0_arlock_w})
    ,.S_AXI_HP0_ARCACHE(hp0_arcache_w)
    ,.S_AXI_HP0_ARPROT(hp0_arprot_w)
    ,.S_AXI_HP0_ARQOS(hp0_arqos_w)
    ,.S_AXI_HP0_ARVALID(hp0_arvalid_w)
    ,.S_AXI_HP0_ARREADY(hp0_arready_w)
    ,.S_AXI_HP0_RID(hp0_rid_w)
    ,.S_AXI_HP0_RDATA(hp0_rdata_w)
    ,.S_AXI_HP0_RRESP(hp0_rresp_w)
    ,.S_AXI_HP0_RLAST(hp0_rlast_w)
    ,.S_AXI_HP0_RVALID(hp0_rvalid_w)
    ,.S_AXI_HP0_RREADY(hp0_rready_w)
    ,.S_AXI_HP0_RDISSUECAP1_EN(1'b0)
    ,.S_AXI_HP0_WRISSUECAP1_EN(1'b0)
    ,.S_AXI_HP0_RACOUNT()
    ,.S_AXI_HP0_RCOUNT()
    ,.S_AXI_HP0_WACOUNT()
    ,.S_AXI_HP0_WCOUNT()
);

//-----------------------------------------------------------------
// GP0 (AXI3) -> AXI4-Lite
//-----------------------------------------------------------------
ps7_axi3_to_axilite
#(
     .ID_W(12)
    ,.ADDR_W(12)
)
u_bridge
(
     .clk_i(clk_w)
    ,.rst_i(~resetn_w)

    ,.s_awid_i(gp0_awid_w)
    ,.s_awaddr_i(gp0_awaddr_w)
    ,.s_awlen_i(gp0_awlen_w)
    ,.s_awsize_i(gp0_awsize_w)
    ,.s_awburst_i(gp0_awburst_w)
    ,.s_awprot_i(gp0_awprot_w)
    ,.s_awvalid_i(gp0_awvalid_w)
    ,.s_awready_o(gp0_awready_w)
    ,.s_wid_i(gp0_wid_w)
    ,.s_wdata_i(gp0_wdata_w)
    ,.s_wstrb_i(gp0_wstrb_w)
    ,.s_wlast_i(gp0_wlast_w)
    ,.s_wvalid_i(gp0_wvalid_w)
    ,.s_wready_o(gp0_wready_w)
    ,.s_bid_o(gp0_bid_w)
    ,.s_bresp_o(gp0_bresp_w)
    ,.s_bvalid_o(gp0_bvalid_w)
    ,.s_bready_i(gp0_bready_w)
    ,.s_arid_i(gp0_arid_w)
    ,.s_araddr_i(gp0_araddr_w)
    ,.s_arlen_i(gp0_arlen_w)
    ,.s_arsize_i(gp0_arsize_w)
    ,.s_arburst_i(gp0_arburst_w)
    ,.s_arprot_i(gp0_arprot_w)
    ,.s_arvalid_i(gp0_arvalid_w)
    ,.s_arready_o(gp0_arready_w)
    ,.s_rid_o(gp0_rid_w)
    ,.s_rdata_o(gp0_rdata_w)
    ,.s_rresp_o(gp0_rresp_w)
    ,.s_rlast_o(gp0_rlast_w)
    ,.s_rvalid_o(gp0_rvalid_w)
    ,.s_rready_i(gp0_rready_w)

    ,.m_awaddr_o(lite_awaddr_w)
    ,.m_awprot_o(lite_awprot_w)
    ,.m_awvalid_o(lite_awvalid_w)
    ,.m_awready_i(lite_awready_w)
    ,.m_wdata_o(lite_wdata_w)
    ,.m_wstrb_o(lite_wstrb_w)
    ,.m_wvalid_o(lite_wvalid_w)
    ,.m_wready_i(lite_wready_w)
    ,.m_bresp_i(lite_bresp_w)
    ,.m_bvalid_i(lite_bvalid_w)
    ,.m_bready_o(lite_bready_w)
    ,.m_araddr_o(lite_araddr_w)
    ,.m_arprot_o(lite_arprot_w)
    ,.m_arvalid_o(lite_arvalid_w)
    ,.m_arready_i(lite_arready_w)
    ,.m_rdata_i(lite_rdata_w)
    ,.m_rresp_i(lite_rresp_w)
    ,.m_rvalid_i(lite_rvalid_w)
    ,.m_rready_o(lite_rready_w)
);

//-----------------------------------------------------------------
// Logic analyzer
//-----------------------------------------------------------------
logic_analyzer_axi
#(
     .NUM_CHANNELS(NUM_CHANNELS)
    ,.AXI_ID(0)
    ,.EXT_CLK_SUPPORT(0)
)
u_la
(
     .s_axi_aclk(clk_w)
    ,.s_axi_aresetn(resetn_w)
    ,.sample_clk_i(sample_clk_w)
    ,.ext_clk_i(1'b0)

    ,.probe_i(probe_w)

    ,.s_axi_awaddr(lite_awaddr_w)
    ,.s_axi_awprot(lite_awprot_w)
    ,.s_axi_awvalid(lite_awvalid_w)
    ,.s_axi_awready(lite_awready_w)
    ,.s_axi_wdata(lite_wdata_w)
    ,.s_axi_wstrb(lite_wstrb_w)
    ,.s_axi_wvalid(lite_wvalid_w)
    ,.s_axi_wready(lite_wready_w)
    ,.s_axi_bresp(lite_bresp_w)
    ,.s_axi_bvalid(lite_bvalid_w)
    ,.s_axi_bready(lite_bready_w)
    ,.s_axi_araddr(lite_araddr_w)
    ,.s_axi_arprot(lite_arprot_w)
    ,.s_axi_arvalid(lite_arvalid_w)
    ,.s_axi_arready(lite_arready_w)
    ,.s_axi_rdata(lite_rdata_w)
    ,.s_axi_rresp(lite_rresp_w)
    ,.s_axi_rvalid(lite_rvalid_w)
    ,.s_axi_rready(lite_rready_w)

    ,.m_axi_awid(hp0_awid_w)
    ,.m_axi_awaddr(hp0_awaddr_w)
    ,.m_axi_awlen(hp0_awlen_w)
    ,.m_axi_awsize(hp0_awsize_w)
    ,.m_axi_awburst(hp0_awburst_w)
    ,.m_axi_awlock(hp0_awlock_w)
    ,.m_axi_awcache(hp0_awcache_w)
    ,.m_axi_awprot(hp0_awprot_w)
    ,.m_axi_awqos(hp0_awqos_w)
    ,.m_axi_awvalid(hp0_awvalid_w)
    ,.m_axi_awready(hp0_awready_w)
    ,.m_axi_wdata(hp0_wdata_w)
    ,.m_axi_wstrb(hp0_wstrb_w)
    ,.m_axi_wlast(hp0_wlast_w)
    ,.m_axi_wvalid(hp0_wvalid_w)
    ,.m_axi_wready(hp0_wready_w)
    ,.m_axi_bid(hp0_bid_w[3:0])
    ,.m_axi_bresp(hp0_bresp_w)
    ,.m_axi_bvalid(hp0_bvalid_w)
    ,.m_axi_bready(hp0_bready_w)
    ,.m_axi_arid(hp0_arid_w)
    ,.m_axi_araddr(hp0_araddr_w)
    ,.m_axi_arlen(hp0_arlen_w)
    ,.m_axi_arsize(hp0_arsize_w)
    ,.m_axi_arburst(hp0_arburst_w)
    ,.m_axi_arlock(hp0_arlock_w)
    ,.m_axi_arcache(hp0_arcache_w)
    ,.m_axi_arprot(hp0_arprot_w)
    ,.m_axi_arqos(hp0_arqos_w)
    ,.m_axi_arvalid(hp0_arvalid_w)
    ,.m_axi_arready(hp0_arready_w)
    ,.m_axi_rid(hp0_rid_w[3:0])
    ,.m_axi_rdata(hp0_rdata_w)
    ,.m_axi_rresp(hp0_rresp_w)
    ,.m_axi_rlast(hp0_rlast_w)
    ,.m_axi_rvalid(hp0_rvalid_w)
    ,.m_axi_rready(hp0_rready_w)

    ,.status_enabled_o()
    ,.status_triggered_o()
    ,.status_overflow_o()
    ,.cfg_clk_src_ext_o()
);

endmodule
