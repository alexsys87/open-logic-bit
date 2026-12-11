//-----------------------------------------------------------------
// Behavioural model of a Zynq S_AXI_HP write port + DDR (sim only)
//
// Closer to the real port than axi4_slave_mem.v:
//   - AW and W channels are independent; write data may be accepted
//     BEFORE its address (the HP port buffers write data)
//   - up to 8 outstanding addresses, 64 buffered data beats
//   - pseudo random back-pressure on AWREADY / WREADY / BVALID,
//     percentage set at run time through stall_pct
//   - B responses returned in order after a random latency
//
// Built-in checkers (counted in proto_errors / bound_errors):
//   - AWVALID/WVALID must stay high, with a stable payload, until the
//     handshake completes
//   - AWSIZE = 4 bytes, AWBURST = INCR, AWLEN <= 15 (AXI3),
//     word aligned, no 4 KB crossing, WLAST on the last beat only
//   - optional address window [chk_lo, chk_hi] for every data beat
//   - any read request is an error (the capture engine never reads)
//-----------------------------------------------------------------
`timescale 1ns/1ps

module axi_hp_model
#(
     parameter ADDR_BITS = 16           // Memory size = 2^ADDR_BITS bytes
)
(
     input              clk_i
    ,input              rst_i

    ,input  [  3:0]     awid_i
    ,input  [ 31:0]     awaddr_i
    ,input  [  7:0]     awlen_i
    ,input  [  2:0]     awsize_i
    ,input  [  1:0]     awburst_i
    ,input              awvalid_i
    ,output             awready_o
    ,input  [ 31:0]     wdata_i
    ,input  [  3:0]     wstrb_i
    ,input              wlast_i
    ,input              wvalid_i
    ,output             wready_o
    ,output [  3:0]     bid_o
    ,output [  1:0]     bresp_o
    ,output             bvalid_o
    ,input              bready_i

    ,input              arvalid_i
    ,output             arready_o
    ,output             rvalid_o
);

localparam WORDS = (1 << (ADDR_BITS-2));

reg [31:0] mem [0:WORDS-1];

// Run time controls (poked hierarchically by the testbench)
integer stall_pct;      // 0..100 chance of de-asserting a ready
reg     chk_en;
reg [31:0] chk_lo;
reg [31:0] chk_hi;

// Statistics
integer beat_count;
integer burst_count;
integer single_count;
integer proto_errors;
integer bound_errors;
integer read_requests;
real    last_beat_time;

integer seed;
integer i;

initial
begin
    for (i=0;i<WORDS;i=i+1)
        mem[i] = 32'hDEADBEEF;
    stall_pct      = 0;
    chk_en         = 1'b0;
    chk_lo         = 32'h0;
    chk_hi         = 32'hFFFFFFFF;
    seed           = 32'h5eed_1234;
    last_beat_time = 0.0;
end

task fill;
    input [31:0] value;
    integer k;
begin
    for (k=0;k<WORDS;k=k+1)
        mem[k] = value;
end
endtask

function chance;
    input integer pct;
    integer r;
begin
    r = $random(seed) % 100;
    if (r < 0) r = -r;
    chance = (r < pct);
end
endfunction

//-----------------------------------------------------------------
// Random ready generation
//-----------------------------------------------------------------
reg aw_stall_q;
reg w_stall_q;
reg b_stall_q;

always @ (posedge clk_i)
begin
    aw_stall_q <= chance(stall_pct);
    w_stall_q  <= chance(stall_pct);
    b_stall_q  <= chance(stall_pct);
end

//-----------------------------------------------------------------
// AW queue (depth 8)
//-----------------------------------------------------------------
reg [31:0] awq_addr [0:7];
reg [ 7:0] awq_len  [0:7];
reg [ 3:0] awq_id   [0:7];
reg [ 3:0] awq_wr, awq_rd;
wire [3:0] awq_cnt = awq_wr - awq_rd;

assign awready_o = !rst_i && (awq_cnt < 4'd8) && !aw_stall_q;

//-----------------------------------------------------------------
// W queue (depth 64)
//-----------------------------------------------------------------
reg [31:0] wq_data [0:63];
reg [ 3:0] wq_strb [0:63];
reg        wq_last [0:63];
reg [ 6:0] wq_wr, wq_rd;
wire [6:0] wq_cnt = wq_wr - wq_rd;

assign wready_o = !rst_i && (wq_cnt < 7'd64) && !w_stall_q;

//-----------------------------------------------------------------
// B queue (depth 16), each entry carries an earliest release time
//-----------------------------------------------------------------
reg [ 3:0] bq_id   [0:15];
reg [31:0] bq_time [0:15];
reg [ 4:0] bq_wr, bq_rd;
wire [4:0] bq_cnt = bq_wr - bq_rd;

reg [31:0] cycle_q;

// Once BVALID is up it must stay up: only stall before it rises
reg  bvalid_q;
wire b_stall_hold_w = b_stall_q && !bvalid_q;

assign bvalid_o = !rst_i && (bq_cnt != 5'd0) && (bq_time[bq_rd[3:0]] <= cycle_q) && !b_stall_hold_w;
assign bid_o    = bq_id[bq_rd[3:0]];
assign bresp_o  = 2'b00;

//-----------------------------------------------------------------
// Read channel: never expected
//-----------------------------------------------------------------
assign arready_o = 1'b1;
assign rvalid_o  = 1'b0;

//-----------------------------------------------------------------
// Protocol stability checker
//-----------------------------------------------------------------
reg        aw_pend_q;
reg [31:0] aw_addr_q;
reg [ 7:0] aw_len_q;
reg        w_pend_q;
reg [31:0] w_data_q;
reg        w_last_q;

//-----------------------------------------------------------------
// Burst processing
//-----------------------------------------------------------------
reg        act_q;
reg [31:0] act_addr_q;
reg [ 8:0] act_left_q;
reg [ 3:0] act_id_q;

wire [31:0] widx_w = act_addr_q >> 2;

always @ (posedge clk_i)
if (rst_i)
begin
    awq_wr <= 4'd0; awq_rd <= 4'd0;
    wq_wr  <= 7'd0; wq_rd  <= 7'd0;
    bq_wr  <= 5'd0; bq_rd  <= 5'd0;
    act_q  <= 1'b0;
    cycle_q <= 32'd0;
    bvalid_q <= 1'b0;
    aw_pend_q <= 1'b0;
    w_pend_q  <= 1'b0;
    beat_count    <= 0;
    burst_count   <= 0;
    single_count  <= 0;
    proto_errors  <= 0;
    bound_errors  <= 0;
    read_requests <= 0;
end
else
begin
    cycle_q  <= cycle_q + 32'd1;
    bvalid_q <= bvalid_o && !bready_i;

    //------------------------------------------------------------
    // Stability checks
    //------------------------------------------------------------
    if (aw_pend_q)
    begin
        if (!awvalid_i || awaddr_i != aw_addr_q || awlen_i != aw_len_q)
        begin
            $display("%t HP: ERROR AW dropped/changed before AWREADY", $realtime);
            proto_errors <= proto_errors + 1;
        end
    end
    aw_pend_q <= awvalid_i && !awready_o;
    aw_addr_q <= awaddr_i;
    aw_len_q  <= awlen_i;

    if (w_pend_q)
    begin
        if (!wvalid_i || wdata_i != w_data_q || wlast_i != w_last_q)
        begin
            $display("%t HP: ERROR W dropped/changed before WREADY", $realtime);
            proto_errors <= proto_errors + 1;
        end
    end
    w_pend_q <= wvalid_i && !wready_o;
    w_data_q <= wdata_i;
    w_last_q <= wlast_i;

    if (arvalid_i)
    begin
        read_requests <= read_requests + 1;
        $display("%t HP: ERROR unexpected read request", $realtime);
    end

    //------------------------------------------------------------
    // AW accept
    //------------------------------------------------------------
    if (awvalid_i && awready_o)
    begin
        awq_addr[awq_wr[2:0]] <= awaddr_i;
        awq_len [awq_wr[2:0]] <= awlen_i;
        awq_id  [awq_wr[2:0]] <= awid_i;
        awq_wr <= awq_wr + 4'd1;

        if (awlen_i != 8'd0) burst_count  <= burst_count + 1;
        else                 single_count <= single_count + 1;

        if (awsize_i != 3'b010 || awburst_i != 2'b01 || awlen_i > 8'd15 ||
            awaddr_i[1:0] != 2'b00 ||
            ({20'b0, awaddr_i[11:0]} + (({24'b0, awlen_i} + 32'd1) << 2)) > 32'd4096)
        begin
            $display("%t HP: ERROR bad AW addr=%08x len=%0d size=%0d burst=%0d",
                     $realtime, awaddr_i, awlen_i, awsize_i, awburst_i);
            proto_errors <= proto_errors + 1;
        end
    end

    //------------------------------------------------------------
    // W accept (may run ahead of AW)
    //------------------------------------------------------------
    if (wvalid_i && wready_o)
    begin
        wq_data[wq_wr[5:0]] <= wdata_i;
        wq_strb[wq_wr[5:0]] <= wstrb_i;
        wq_last[wq_wr[5:0]] <= wlast_i;
        wq_wr <= wq_wr + 7'd1;
    end

    //------------------------------------------------------------
    // Start next burst
    //------------------------------------------------------------
    if (!act_q && awq_cnt != 4'd0)
    begin
        act_q      <= 1'b1;
        act_addr_q <= awq_addr[awq_rd[2:0]];
        act_left_q <= {1'b0, awq_len[awq_rd[2:0]]} + 9'd1;
        act_id_q   <= awq_id[awq_rd[2:0]];
        awq_rd     <= awq_rd + 4'd1;
    end
    //------------------------------------------------------------
    // Retire one data beat of the active burst
    //------------------------------------------------------------
    else if (act_q && wq_cnt != 7'd0)
    begin
        if (widx_w < WORDS)
        begin
            if (wq_strb[wq_rd[5:0]][0]) mem[widx_w][ 7: 0] <= wq_data[wq_rd[5:0]][ 7: 0];
            if (wq_strb[wq_rd[5:0]][1]) mem[widx_w][15: 8] <= wq_data[wq_rd[5:0]][15: 8];
            if (wq_strb[wq_rd[5:0]][2]) mem[widx_w][23:16] <= wq_data[wq_rd[5:0]][23:16];
            if (wq_strb[wq_rd[5:0]][3]) mem[widx_w][31:24] <= wq_data[wq_rd[5:0]][31:24];
        end
        else
        begin
            $display("%t HP: ERROR write outside model memory %08x", $realtime, act_addr_q);
            bound_errors <= bound_errors + 1;
        end

        if (chk_en && (act_addr_q < chk_lo || act_addr_q > chk_hi))
        begin
            $display("%t HP: ERROR write %08x outside window [%08x..%08x]",
                     $realtime, act_addr_q, chk_lo, chk_hi);
            bound_errors <= bound_errors + 1;
        end

        if (wq_last[wq_rd[5:0]] != (act_left_q == 9'd1))
        begin
            $display("%t HP: ERROR WLAST mismatch", $realtime);
            proto_errors <= proto_errors + 1;
        end

        beat_count     <= beat_count + 1;
        last_beat_time <= $realtime;
        wq_rd      <= wq_rd + 7'd1;
        act_addr_q <= act_addr_q + 32'd4;
        act_left_q <= act_left_q - 9'd1;

        if (act_left_q == 9'd1)
        begin
            act_q <= 1'b0;
            bq_id  [bq_wr[3:0]] <= act_id_q;
            bq_time[bq_wr[3:0]] <= cycle_q + 32'd2 + (($random(seed) & 32'h7fffffff) % 20);
            bq_wr <= bq_wr + 5'd1;
        end
    end

    //------------------------------------------------------------
    // B handshake
    //------------------------------------------------------------
    if (bvalid_o && bready_i)
        bq_rd <= bq_rd + 5'd1;
end

endmodule
