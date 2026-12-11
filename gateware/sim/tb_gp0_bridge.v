//-----------------------------------------------------------------
// Testbench: PS M_AXI_GP0 (AXI3) -> ps7_axi3_to_axilite -> logic_analyzer_axi
//
// Checks the RTL-flow register path:
//   - BID / RID return the request ID (12-bit, as on GP0)
//   - RLAST is set on the single read beat
//   - write data accepted before the address (W before AW)
//   - a read and a write issued in the same cycle both complete with
//     the right data, in either order of completion
//   - random valid/ready timing on the master side
//-----------------------------------------------------------------
`timescale 1ns/1ps

module tb_gp0_bridge;

reg clk_q;
initial clk_q = 1'b0;
always #5 clk_q = ~clk_q;

reg resetn_q;

//-----------------------------------------------------------------
// GP0 side (AXI3)
//-----------------------------------------------------------------
reg  [11:0] awid_q;  reg [31:0] awaddr_q; reg awvalid_q; wire awready_w;
reg  [11:0] wid_q;   reg [31:0] wdata_q;  reg wvalid_q;  wire wready_w;
wire [11:0] bid_w;   wire [1:0] bresp_w;  wire bvalid_w; reg bready_q;
reg  [11:0] arid_q;  reg [31:0] araddr_q; reg arvalid_q; wire arready_w;
wire [11:0] rid_w;   wire [31:0] rdata_w; wire [1:0] rresp_w; wire rlast_w;
wire        rvalid_w; reg rready_q;

// Lite side
wire [11:0] l_awaddr; wire [2:0] l_awprot; wire l_awvalid; wire l_awready;
wire [31:0] l_wdata;  wire [3:0] l_wstrb;  wire l_wvalid;  wire l_wready;
wire [ 1:0] l_bresp;  wire l_bvalid; wire l_bready;
wire [11:0] l_araddr; wire [2:0] l_arprot; wire l_arvalid; wire l_arready;
wire [31:0] l_rdata;  wire [1:0] l_rresp;  wire l_rvalid;  wire l_rready;

ps7_axi3_to_axilite #( .ID_W(12), .ADDR_W(12) ) u_bridge
(
     .clk_i(clk_q), .rst_i(~resetn_q)
    ,.s_awid_i(awid_q), .s_awaddr_i(awaddr_q), .s_awlen_i(4'd0), .s_awsize_i(3'b010)
    ,.s_awburst_i(2'b01), .s_awprot_i(3'b0), .s_awvalid_i(awvalid_q), .s_awready_o(awready_w)
    ,.s_wid_i(wid_q), .s_wdata_i(wdata_q), .s_wstrb_i(4'hF), .s_wlast_i(1'b1)
    ,.s_wvalid_i(wvalid_q), .s_wready_o(wready_w)
    ,.s_bid_o(bid_w), .s_bresp_o(bresp_w), .s_bvalid_o(bvalid_w), .s_bready_i(bready_q)
    ,.s_arid_i(arid_q), .s_araddr_i(araddr_q), .s_arlen_i(4'd0), .s_arsize_i(3'b010)
    ,.s_arburst_i(2'b01), .s_arprot_i(3'b0), .s_arvalid_i(arvalid_q), .s_arready_o(arready_w)
    ,.s_rid_o(rid_w), .s_rdata_o(rdata_w), .s_rresp_o(rresp_w), .s_rlast_o(rlast_w)
    ,.s_rvalid_o(rvalid_w), .s_rready_i(rready_q)

    ,.m_awaddr_o(l_awaddr), .m_awprot_o(l_awprot), .m_awvalid_o(l_awvalid), .m_awready_i(l_awready)
    ,.m_wdata_o(l_wdata), .m_wstrb_o(l_wstrb), .m_wvalid_o(l_wvalid), .m_wready_i(l_wready)
    ,.m_bresp_i(l_bresp), .m_bvalid_i(l_bvalid), .m_bready_o(l_bready)
    ,.m_araddr_o(l_araddr), .m_arprot_o(l_arprot), .m_arvalid_o(l_arvalid), .m_arready_i(l_arready)
    ,.m_rdata_i(l_rdata), .m_rresp_i(l_rresp), .m_rvalid_i(l_rvalid), .m_rready_o(l_rready)
);

logic_analyzer_axi #( .NUM_CHANNELS(16) ) u_la
(
     .s_axi_aclk(clk_q), .s_axi_aresetn(resetn_q)
    ,.sample_clk_i(clk_q), .ext_clk_i(1'b0), .probe_i(32'h0)
    ,.s_axi_awaddr(l_awaddr), .s_axi_awprot(l_awprot), .s_axi_awvalid(l_awvalid), .s_axi_awready(l_awready)
    ,.s_axi_wdata(l_wdata), .s_axi_wstrb(l_wstrb), .s_axi_wvalid(l_wvalid), .s_axi_wready(l_wready)
    ,.s_axi_bresp(l_bresp), .s_axi_bvalid(l_bvalid), .s_axi_bready(l_bready)
    ,.s_axi_araddr(l_araddr), .s_axi_arprot(l_arprot), .s_axi_arvalid(l_arvalid), .s_axi_arready(l_arready)
    ,.s_axi_rdata(l_rdata), .s_axi_rresp(l_rresp), .s_axi_rvalid(l_rvalid), .s_axi_rready(l_rready)
    ,.m_axi_awid(), .m_axi_awaddr(), .m_axi_awlen(), .m_axi_awsize(), .m_axi_awburst()
    ,.m_axi_awlock(), .m_axi_awcache(), .m_axi_awprot(), .m_axi_awqos(), .m_axi_awvalid()
    ,.m_axi_awready(1'b1), .m_axi_wdata(), .m_axi_wstrb(), .m_axi_wlast(), .m_axi_wvalid()
    ,.m_axi_wready(1'b1), .m_axi_bid(4'b0), .m_axi_bresp(2'b0), .m_axi_bvalid(1'b0), .m_axi_bready()
    ,.m_axi_arid(), .m_axi_araddr(), .m_axi_arlen(), .m_axi_arsize(), .m_axi_arburst()
    ,.m_axi_arlock(), .m_axi_arcache(), .m_axi_arprot(), .m_axi_arqos(), .m_axi_arvalid()
    ,.m_axi_arready(1'b1), .m_axi_rid(4'b0), .m_axi_rdata(32'b0), .m_axi_rresp(2'b0)
    ,.m_axi_rlast(1'b0), .m_axi_rvalid(1'b0), .m_axi_rready()
    ,.status_enabled_o(), .status_triggered_o(), .status_overflow_o(), .cfg_clk_src_ext_o()
);

//-----------------------------------------------------------------
// Master BFM with random timing
//-----------------------------------------------------------------
integer errors;
integer seed;

task rnd_wait;
    integer n;
begin
    n = ($random(seed) & 32'h7fffffff) % 4;
    repeat (n) @(posedge clk_q);
end
endtask

// Write: mode 0 = AW and W together, 1 = W first, 2 = AW first
task gp_write;
    input [31:0] addr;
    input [31:0] data;
    input [11:0] id;
    input integer mode;
begin
    @(posedge clk_q);
    fork
        begin
            if (mode == 1) repeat (3) @(posedge clk_q);
            rnd_wait;
            awid_q <= id; awaddr_q <= addr; awvalid_q <= 1'b1;
            @(posedge clk_q);
            while (!awready_w) @(posedge clk_q);
            awvalid_q <= 1'b0;
        end
        begin
            if (mode == 2) repeat (3) @(posedge clk_q);
            rnd_wait;
            wid_q <= id; wdata_q <= data; wvalid_q <= 1'b1;
            @(posedge clk_q);
            while (!wready_w) @(posedge clk_q);
            wvalid_q <= 1'b0; wdata_q <= 32'hBADC0FFE;
        end
    join
    rnd_wait;
    bready_q <= 1'b1;
    @(posedge clk_q);
    while (!bvalid_w) @(posedge clk_q);
    if (bid_w !== id)      begin $display("ERROR: BID %03x != %03x", bid_w, id); errors = errors + 1; end
    if (bresp_w !== 2'b00) begin $display("ERROR: BRESP %b", bresp_w); errors = errors + 1; end
    bready_q <= 1'b0;
end
endtask

task gp_read;
    input  [31:0] addr;
    input  [11:0] id;
    output [31:0] data;
begin
    @(posedge clk_q);
    rnd_wait;
    arid_q <= id; araddr_q <= addr; arvalid_q <= 1'b1;
    @(posedge clk_q);
    while (!arready_w) @(posedge clk_q);
    arvalid_q <= 1'b0;
    rnd_wait;
    rready_q <= 1'b1;
    @(posedge clk_q);
    while (!rvalid_w) @(posedge clk_q);
    data = rdata_w;
    if (rid_w !== id)      begin $display("ERROR: RID %03x != %03x", rid_w, id); errors = errors + 1; end
    if (rlast_w !== 1'b1)  begin $display("ERROR: RLAST not set"); errors = errors + 1; end
    if (rresp_w !== 2'b00) begin $display("ERROR: RRESP %b", rresp_w); errors = errors + 1; end
    rready_q <= 1'b0;
end
endtask

//-----------------------------------------------------------------
// Test
//-----------------------------------------------------------------
localparam GP0_BASE = 32'h4000_0000;
localparam R_BASE   = 32'h08;
localparam R_END    = 32'h0c;
localparam R_TEN    = 32'h18;
localparam R_TSN    = 32'h1c;

integer i, mode;
reg [31:0] v, rd, rd2;
reg [11:0] id;

initial
begin
    errors = 0; seed = 32'h600d_cafe;
    awid_q = 0; awaddr_q = 0; awvalid_q = 0; wid_q = 0; wdata_q = 0; wvalid_q = 0; bready_q = 0;
    arid_q = 0; araddr_q = 0; arvalid_q = 0; rready_q = 0;
    resetn_q = 1'b0;
    repeat (10) @(posedge clk_q);
    resetn_q = 1'b1;
    repeat (10) @(posedge clk_q);

    // 1. sequential write/readback, all three channel orders, random IDs
    for (i=0; i<60; i=i+1)
    begin
        v    = $random(seed);
        id   = $random(seed);
        mode = i % 3;
        gp_write(GP0_BASE + R_TEN, v, id, mode);
        gp_read (GP0_BASE + R_TEN, ~id, rd);
        if (rd !== v)
        begin
            $display("ERROR: iter %0d mode %0d: readback %08x != %08x", i, mode, rd, v);
            errors = errors + 1;
        end
    end
    $display("INFO: 60 write/readback pairs through GP0 done");

    // 2. read and write issued in the same cycle
    gp_write(GP0_BASE + R_TSN, 32'h1111_1111, 12'h001, 0);
    for (i=0; i<40; i=i+1)
    begin
        v = $random(seed);
        fork
            gp_write(GP0_BASE + R_TEN, v, 12'h0A0 + i[11:0], 0);
            gp_read (GP0_BASE + R_TSN, 12'h0B0 + i[11:0], rd2);
        join
        if (rd2 !== 32'h1111_1111)
        begin
            $display("ERROR: concurrent read returned %08x", rd2);
            errors = errors + 1;
        end
        gp_read(GP0_BASE + R_TEN, 12'h0C0, rd);
        if (rd !== v)
        begin
            $display("ERROR: concurrent write lost: %08x != %08x", rd, v);
            errors = errors + 1;
        end
    end
    $display("INFO: 40 concurrent read+write pairs done");

    // 3. address aliasing: GP0 window base is ignored, only [7:0] decoded
    gp_write(32'h43C0_0000 + R_BASE, 32'h1F00_0000, 12'h3, 0);
    gp_read (GP0_BASE + R_BASE, 12'h4, rd);
    if (rd !== 32'h1F00_0000) begin $display("ERROR: BASE alias %08x", rd); errors = errors + 1; end

    if (errors == 0) $display("\n=== GP0 BRIDGE TEST PASSED ===\n");
    else             $display("\n=== GP0 BRIDGE TEST FAILED (%0d errors) ===\n", errors);
    $finish;
end

initial
begin
    #2_000_000;
    $display("ERROR: timeout (handshake deadlock)");
    $finish;
end

endmodule
