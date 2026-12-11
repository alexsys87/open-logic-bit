//-----------------------------------------------------------------
// Simple behavioural AXI4 slave memory (simulation only).
// Supports INCR write bursts, single/burst reads, one outstanding
// transaction of each type - enough to model the S_AXI_HP port.
//-----------------------------------------------------------------
`timescale 1ns/1ps

module axi4_slave_mem
#(
     parameter ADDR_BITS = 16       // Memory size = 2^ADDR_BITS bytes
    ,parameter BASE      = 32'h0
    ,parameter STALL     = 0        // 1 = randomly de-assert ready
)
(
     input           clk_i
    ,input           rst_i

    ,input  [  3:0]  awid_i
    ,input  [ 31:0]  awaddr_i
    ,input  [  7:0]  awlen_i
    ,input  [  2:0]  awsize_i
    ,input  [  1:0]  awburst_i
    ,input           awvalid_i
    ,output reg      awready_o
    ,input  [ 31:0]  wdata_i
    ,input  [  3:0]  wstrb_i
    ,input           wlast_i
    ,input           wvalid_i
    ,output reg      wready_o
    ,output reg [3:0] bid_o
    ,output reg [1:0] bresp_o
    ,output reg      bvalid_o
    ,input           bready_i

    ,input  [  3:0]  arid_i
    ,input  [ 31:0]  araddr_i
    ,input  [  7:0]  arlen_i
    ,input  [  2:0]  arsize_i
    ,input  [  1:0]  arburst_i
    ,input           arvalid_i
    ,output reg      arready_o
    ,output reg [3:0] rid_o
    ,output reg [31:0] rdata_o
    ,output reg [1:0] rresp_o
    ,output reg      rlast_o
    ,output reg      rvalid_o
    ,input           rready_i
);

localparam WORDS = (1 << (ADDR_BITS-2));

reg [31:0] mem [0:WORDS-1];

integer i;
initial
begin
    for (i=0;i<WORDS;i=i+1)
        mem[i] = 32'hDEADBEEF;
end

// Statistics / checks
integer beat_count;
integer burst_count;
integer single_count;
integer proto_errors;

//-----------------------------------------------------------------
// Write channel
//-----------------------------------------------------------------
reg [31:0] wr_addr_q;
reg [ 8:0] wr_beats_q;
reg [ 3:0] wr_id_q;
reg        wr_active_q;

wire [31:0] wr_index_w = (wr_addr_q - BASE) >> 2;

always @ (posedge clk_i)
if (rst_i)
begin
    awready_o    <= 1'b1;
    wready_o     <= 1'b0;
    bvalid_o     <= 1'b0;
    bid_o        <= 4'b0;
    bresp_o      <= 2'b0;
    wr_active_q  <= 1'b0;
    wr_addr_q    <= 32'b0;
    wr_beats_q   <= 9'b0;
    wr_id_q      <= 4'b0;
    beat_count   <= 0;
    burst_count  <= 0;
    single_count <= 0;
    proto_errors <= 0;
end
else
begin
    // B handshake
    if (bvalid_o && bready_i)
        bvalid_o <= 1'b0;

    // Accept address
    if (awvalid_i && awready_o)
    begin
        wr_addr_q   <= awaddr_i;
        wr_beats_q  <= {1'b0, awlen_i} + 9'd1;
        wr_id_q     <= awid_i;
        wr_active_q <= 1'b1;
        awready_o   <= 1'b0;
        wready_o    <= 1'b1;

        if (awlen_i != 8'd0)
            burst_count <= burst_count + 1;
        else
            single_count <= single_count + 1;

        // Protocol checks relevant for S_AXI_HP
        if (awsize_i != 3'b010)
            proto_errors <= proto_errors + 1;
        if (awburst_i != 2'b01)
            proto_errors <= proto_errors + 1;
        if (awlen_i > 8'd15)
            proto_errors <= proto_errors + 1;
        if (awaddr_i[1:0] != 2'b00)
            proto_errors <= proto_errors + 1;
        // 4KB boundary crossing
        if (awaddr_i[11:0] + (({1'b0,awlen_i}+9'd1) << 2) > 13'd4096)
            proto_errors <= proto_errors + 1;
    end

    // Accept data
    if (wr_active_q && wvalid_i && wready_o)
    begin
        if (wstrb_i[0]) mem[wr_index_w][ 7: 0] <= wdata_i[ 7: 0];
        if (wstrb_i[1]) mem[wr_index_w][15: 8] <= wdata_i[15: 8];
        if (wstrb_i[2]) mem[wr_index_w][23:16] <= wdata_i[23:16];
        if (wstrb_i[3]) mem[wr_index_w][31:24] <= wdata_i[31:24];

        beat_count <= beat_count + 1;
        wr_addr_q  <= wr_addr_q + 32'd4;
        wr_beats_q <= wr_beats_q - 9'd1;

        if (wlast_i != (wr_beats_q == 9'd1))
            proto_errors <= proto_errors + 1;

        if (wr_beats_q == 9'd1)
        begin
            wr_active_q <= 1'b0;
            wready_o    <= 1'b0;
            bvalid_o    <= 1'b1;
            bid_o       <= wr_id_q;
            bresp_o     <= 2'b00;
            awready_o   <= 1'b1;
        end
    end
end

//-----------------------------------------------------------------
// Read channel
//-----------------------------------------------------------------
reg [31:0] rd_addr_q;
reg [ 8:0] rd_beats_q;
reg        rd_active_q;

wire [31:0] rd_index_w = (rd_addr_q - BASE) >> 2;

always @ (posedge clk_i)
if (rst_i)
begin
    arready_o   <= 1'b1;
    rvalid_o    <= 1'b0;
    rlast_o     <= 1'b0;
    rid_o       <= 4'b0;
    rresp_o     <= 2'b0;
    rdata_o     <= 32'b0;
    rd_active_q <= 1'b0;
end
else
begin
    if (arvalid_i && arready_o)
    begin
        rd_addr_q   <= araddr_i;
        rd_beats_q  <= {1'b0, arlen_i} + 9'd1;
        rid_o       <= arid_i;
        rd_active_q <= 1'b1;
        arready_o   <= 1'b0;
    end
    else if (rd_active_q && (!rvalid_o || rready_i))
    begin
        rdata_o    <= mem[rd_index_w];
        rvalid_o   <= 1'b1;
        rlast_o    <= (rd_beats_q == 9'd1);
        rd_addr_q  <= rd_addr_q + 32'd4;
        rd_beats_q <= rd_beats_q - 9'd1;
        if (rd_beats_q == 9'd1)
        begin
            rd_active_q <= 1'b0;
            arready_o   <= 1'b1;
        end
    end
    else if (rvalid_o && rready_i)
        rvalid_o <= 1'b0;
end

//-----------------------------------------------------------------
// Backdoor access for the testbench
//-----------------------------------------------------------------
function [31:0] peek;
    input [31:0] addr;
begin
    peek = mem[(addr - BASE) >> 2];
end
endfunction

endmodule
