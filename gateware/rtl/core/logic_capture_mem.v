//-----------------------------------------------------------------
//                         open-logic-bit
//                            V0.1
//                        Copyright 2021
//              github.com/ultraembedded/openlogicbit
//
//                   admin@ultra-embedded.com
//
//                     License: Apache 2.0
//-----------------------------------------------------------------
// Copyright 2021 Ultra-Embedded.com
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//-----------------------------------------------------------------
//
// Zynq port: reworked start / stop handling of the DDR writer
//
// Upstream reset the writer state with the *level* of !ENABLED, but did
// not stop the data path. While stopped, samples kept being written to
// BASE (the write pointer was held there), CURRENT read back as BASE,
// and data still queued in the FIFOs was written at the start of the
// next capture. The writer now behaves as follows:
//
//   stop  (ENABLED 1->0)
//     - no new samples are accepted (gated in logic_capture)
//     - samples already captured are still written out (drain), so the
//       host may stop first and read the buffer afterwards
//     - CURRENT, WRAPPED and the full flag are kept; CURRENT keeps
//       advancing until the last drained write has been acknowledged
//
//   start (ENABLED 0->1)
//     - write pointer and CURRENT restart at BASE, flags are cleared
//     - whatever the previous capture had not drained yet is discarded:
//       the buffer FIFO is cleared as soon as no burst is in progress
//       (a burst already issued on AXI has to be completed)
//     - write responses still outstanding from the previous capture are
//       counted and do not advance CURRENT
//     - new data is held back until that clear has happened
//
//   CURRENT semantics: address one past the last acknowledged word. In
//   one-shot mode a completely filled buffer reads END+4, so
//   (CURRENT - BASE) / 4 is always the exact number of stored words.
//
//   Nothing is written until BASE and END have been programmed
//   (buffer_armed from logic_capture); data is discarded instead.
//
//   BASE, END, CONT and the armed flag are latched at start and used for
//   the whole capture, including the drain after the stop. (The stop
//   itself is a CFG write that clears CONT, which must not change how
//   the trailing writes wrap.)
//-----------------------------------------------------------------
module logic_capture_mem
#(
     parameter NUM_CHANNELS = 16
    ,parameter AXI_ID       = 0
)
(
    // Inputs
     input           clk_i
    ,input           rst_i
    ,input           cfg_awvalid_i
    ,input  [ 31:0]  cfg_awaddr_i
    ,input           cfg_wvalid_i
    ,input  [ 31:0]  cfg_wdata_i
    ,input  [  3:0]  cfg_wstrb_i
    ,input           cfg_bready_i
    ,input           cfg_arvalid_i
    ,input  [ 31:0]  cfg_araddr_i
    ,input           cfg_rready_i
    ,input           input_valid_i
    ,input  [ 31:0]  input_data_i
    ,input           input_overflow_i
    ,input           outport_awready_i
    ,input           outport_wready_i
    ,input           outport_bvalid_i
    ,input  [  1:0]  outport_bresp_i
    ,input  [  3:0]  outport_bid_i
    ,input           outport_arready_i
    ,input           outport_rvalid_i
    ,input  [ 31:0]  outport_rdata_i
    ,input  [  1:0]  outport_rresp_i
    ,input  [  3:0]  outport_rid_i
    ,input           outport_rlast_i

    // Outputs
    ,output          cfg_awready_o
    ,output          cfg_wready_o
    ,output          cfg_bvalid_o
    ,output [  1:0]  cfg_bresp_o
    ,output          cfg_arready_o
    ,output          cfg_rvalid_o
    ,output [ 31:0]  cfg_rdata_o
    ,output [  1:0]  cfg_rresp_o
    ,output          outport_awvalid_o
    ,output [ 31:0]  outport_awaddr_o
    ,output [  3:0]  outport_awid_o
    ,output [  7:0]  outport_awlen_o
    ,output [  1:0]  outport_awburst_o
    ,output          outport_wvalid_o
    ,output [ 31:0]  outport_wdata_o
    ,output [  3:0]  outport_wstrb_o
    ,output          outport_wlast_o
    ,output          outport_bready_o
    ,output          outport_arvalid_o
    ,output [ 31:0]  outport_araddr_o
    ,output [  3:0]  outport_arid_o
    ,output [  7:0]  outport_arlen_o
    ,output [  1:0]  outport_arburst_o
    ,output          outport_rready_o
    ,output          cfg_clk_src_ext_o
    ,output [  3:0]  cfg_clk_div_o
    ,output [  1:0]  cfg_width_o
    ,output          cfg_test_mode_o
    ,output          status_enabled_o
    ,output          status_triggered_o
    ,output          status_overflow_o
);

//-----------------------------------------------------------------
// Core
//-----------------------------------------------------------------
wire         fifo_tvalid_w;
wire [31:0]  fifo_tdata_w;
wire         fifo_tready_w;

wire [31:0]  buffer_base_w;
wire [31:0]  buffer_end_w;
wire         buffer_reset_w;
wire [31:0]  buffer_current_w;
wire         buffer_cont_w;
wire         buffer_armed_w;
wire         buffer_wrapped_w;
wire         buffer_full_w;
wire         buffer_busy_w;
wire         core_pending_w;

logic_capture
#( .NUM_CHANNELS(NUM_CHANNELS) )
u_core
(
     .clk_i(clk_i)
    ,.rst_i(rst_i)

    // Config
    ,.cfg_awvalid_i(cfg_awvalid_i)
    ,.cfg_awaddr_i(cfg_awaddr_i)
    ,.cfg_wvalid_i(cfg_wvalid_i)
    ,.cfg_wdata_i(cfg_wdata_i)
    ,.cfg_wstrb_i(cfg_wstrb_i)
    ,.cfg_bready_i(cfg_bready_i)
    ,.cfg_arvalid_i(cfg_arvalid_i)
    ,.cfg_araddr_i(cfg_araddr_i)
    ,.cfg_rready_i(cfg_rready_i)
    ,.cfg_awready_o(cfg_awready_o)
    ,.cfg_wready_o(cfg_wready_o)
    ,.cfg_bvalid_o(cfg_bvalid_o)
    ,.cfg_bresp_o(cfg_bresp_o)
    ,.cfg_arready_o(cfg_arready_o)
    ,.cfg_rvalid_o(cfg_rvalid_o)
    ,.cfg_rdata_o(cfg_rdata_o)
    ,.cfg_rresp_o(cfg_rresp_o)

    // Input capture
    ,.input_valid_i(input_valid_i)
    ,.input_data_i(input_data_i)
    ,.input_overflow_i(input_overflow_i)

    // Stream
    ,.outport_tvalid_o(fifo_tvalid_w)
    ,.outport_tdata_o(fifo_tdata_w)
    ,.outport_tstrb_o()
    ,.outport_tdest_o()
    ,.outport_tlast_o()
    ,.outport_tready_i(fifo_tready_w)

    // Buffer Config
    ,.buffer_base_o(buffer_base_w)
    ,.buffer_end_o(buffer_end_w)
    ,.buffer_reset_o(buffer_reset_w)
    ,.buffer_cont_o(buffer_cont_w)
    ,.buffer_armed_o(buffer_armed_w)
    ,.buffer_current_i(buffer_current_w)
    ,.buffer_wrapped_i(buffer_wrapped_w)
    ,.buffer_busy_i(buffer_busy_w)
    ,.pending_o(core_pending_w)

    // Misc
    ,.cfg_clk_src_ext_o(cfg_clk_src_ext_o)
    ,.cfg_clk_div_o(cfg_clk_div_o)
    ,.cfg_width_o(cfg_width_o)
    ,.cfg_test_mode_o(cfg_test_mode_o)

    // Status
    ,.status_enabled_o(status_enabled_o)
    ,.status_triggered_o(status_triggered_o)
    ,.status_overflow_o(status_overflow_o)
);

//-----------------------------------------------------------------
// Start / stop detection
//-----------------------------------------------------------------
wire enabled_w = !buffer_reset_w;
reg  enabled_q;

always @ (posedge clk_i )
if (rst_i)
    enabled_q <= 1'b0;
else
    enabled_q <= enabled_w;

wire start_w = enabled_w && !enabled_q;

//-----------------------------------------------------------------
// Capture session parameters, latched at start
//-----------------------------------------------------------------
reg [31:0] run_base_q;
reg [31:0] run_end_q;
reg        run_cont_q;
reg        run_armed_q;

always @ (posedge clk_i )
if (rst_i)
begin
    run_base_q  <= 32'b0;
    run_end_q   <= 32'b0;
    run_cont_q  <= 1'b0;
    run_armed_q <= 1'b0;
end
else if (start_w)
begin
    run_base_q  <= buffer_base_w;
    run_end_q   <= buffer_end_w;
    run_cont_q  <= buffer_cont_w;
    run_armed_q <= buffer_armed_w;
end

//-----------------------------------------------------------------
// Burst state (declared early, used by the flush logic)
//-----------------------------------------------------------------
reg  [7:0]  in_burst_q;
wire        mid_burst_w = (in_burst_q != 8'd0);

//-----------------------------------------------------------------
// Buffer flush at start
//
// flush_pend_q is set by a start and cleared by the first flush that
// happens outside of a burst. While it is set (and in the start cycle
// itself) no data enters the buffer FIFO and no new transaction is
// started.
//-----------------------------------------------------------------
reg  flush_pend_q;
wire flush_now_w = flush_pend_q && !mid_burst_w;
wire hold_w      = flush_pend_q || start_w;

always @ (posedge clk_i )
if (rst_i)
    flush_pend_q <= 1'b0;
else if (start_w)
    flush_pend_q <= 1'b1;
else if (flush_now_w)
    flush_pend_q <= 1'b0;

//-----------------------------------------------------------------
// Large block RAM based buffer
//-----------------------------------------------------------------
wire         stream_tvalid_int_w;
wire         stream_tvalid_w;
wire [31:0]  stream_tdata_w;
wire         stream_tready_w;
wire         stream_tready_int_w;
wire         fifo_space_w;
wire         buffer_accept_w;

reg  [31:0]  stream_count_q;

logic_capture_mem_fifo_ram
u_buffer
(
     .clk_i(clk_i)
    ,.rst_i(rst_i | flush_now_w)

    ,.push_i(fifo_tvalid_w & ~hold_w)
    ,.data_in_i(fifo_tdata_w)
    ,.accept_o(buffer_accept_w)

    ,.valid_o(stream_tvalid_int_w)
    ,.data_out_o(stream_tdata_w)
    ,.pop_i(stream_tready_int_w)
);

assign fifo_tready_w = buffer_accept_w & ~hold_w;

// Delay output to allow a bursts worth of data to accumulate
reg [3:0] stream_delay_q;

always @ (posedge clk_i )
if (rst_i || flush_now_w)
    stream_delay_q <= 4'b0;
else if (stream_delay_q != 4'd0)
    stream_delay_q <= stream_delay_q - 4'd1;
else if (!stream_tvalid_int_w) // Empty
    stream_delay_q <= 4'd15;

assign stream_tvalid_w = stream_tvalid_int_w && (stream_delay_q == 4'd0) && fifo_space_w;

//-----------------------------------------------------------------
// Write / discard qualification
//-----------------------------------------------------------------
// May start a new transaction (also while stopped: drain)
wire new_ok_w  = !hold_w && !buffer_full_w && run_armed_q;
// Drop data without writing (buffer full in one-shot mode, or window
// not programmed)
wire discard_w = !hold_w && (buffer_full_w || !run_armed_q);

wire wr_req_w  = stream_tvalid_w && (mid_burst_w || new_ok_w);
wire beat_w    = wr_req_w && stream_tready_w;

assign stream_tready_int_w = stream_tready_w && (stream_delay_q == 4'd0) && fifo_space_w &&
                             (mid_burst_w || new_ok_w || discard_w);

always @ (posedge clk_i )
if (rst_i || flush_now_w)
    stream_count_q <= 32'b0;
else if ((fifo_tvalid_w && fifo_tready_w)  && !(stream_tvalid_int_w && stream_tready_int_w))
    stream_count_q <= stream_count_q + 32'd1;
else if (!(fifo_tvalid_w && fifo_tready_w) && (stream_tvalid_int_w && stream_tready_int_w))
    stream_count_q <= stream_count_q - 32'd1;

//-----------------------------------------------------------------
// AXI: Write logic
//-----------------------------------------------------------------
reg [31:0]  write_addr_q;
wire        mem_ack_w;
wire        mem_was_burst_w;
wire [7:0]  inport_len_w;

wire [31:0] wrap_remain_w = run_end_q - write_addr_q;
wire        can_burst_w = (write_addr_q[4:0] == 5'd0) && (stream_count_q  >= 32'd8) && (wrap_remain_w > 32'd32);

always @ (posedge clk_i )
if (rst_i)
    in_burst_q <= 8'b0;
else if (beat_w && mid_burst_w)
    in_burst_q <= in_burst_q - 8'd1;
else if (beat_w)
    in_burst_q <= inport_len_w;

assign inport_len_w = mid_burst_w ? 8'd0 :
                      can_burst_w ? 8'd7 : 8'd0;

// First beat of every transaction
wire txn_push_w = beat_w && !mid_burst_w;

logic_capture_mem_track_fifo
#(
     .WIDTH(1)
    ,.DEPTH(32)
    ,.ADDR_W(5)
)
u_fifo_burst_track
(
     .clk_i(clk_i)
    ,.rst_i(rst_i)

    ,.push_i(txn_push_w)
    ,.data_in_i(|inport_len_w)
    ,.accept_o(fifo_space_w)

    ,.valid_o()
    ,.data_out_o(mem_was_burst_w)
    ,.pop_i(mem_ack_w)
);

logic_capture_mem_axi
#( .AXI_ID(AXI_ID) )
u_axi
(
     .clk_i(clk_i)
    ,.rst_i(rst_i)
    ,.outport_awready_i(outport_awready_i)
    ,.outport_wready_i(outport_wready_i)
    ,.outport_bvalid_i(outport_bvalid_i)
    ,.outport_bresp_i(outport_bresp_i)
    ,.outport_arready_i(outport_arready_i)
    ,.outport_rvalid_i(outport_rvalid_i)
    ,.outport_rdata_i(outport_rdata_i)
    ,.outport_rresp_i(outport_rresp_i)
    ,.outport_awvalid_o(outport_awvalid_o)
    ,.outport_awaddr_o(outport_awaddr_o)
    ,.outport_wvalid_o(outport_wvalid_o)
    ,.outport_wdata_o(outport_wdata_o)
    ,.outport_wstrb_o(outport_wstrb_o)
    ,.outport_bready_o(outport_bready_o)
    ,.outport_arvalid_o(outport_arvalid_o)
    ,.outport_araddr_o(outport_araddr_o)
    ,.outport_rready_o(outport_rready_o)
    ,.outport_awid_o(outport_awid_o)
    ,.outport_awlen_o(outport_awlen_o)
    ,.outport_awburst_o(outport_awburst_o)
    ,.outport_wlast_o(outport_wlast_o)
    ,.outport_arid_o(outport_arid_o)
    ,.outport_arlen_o(outport_arlen_o)
    ,.outport_arburst_o(outport_arburst_o)
    ,.outport_bid_i(outport_bid_i)
    ,.outport_rid_i(outport_rid_i)
    ,.outport_rlast_i(outport_rlast_i)

    ,.inport_wr_i({4{wr_req_w}})
    ,.inport_rd_i(1'b0)
    ,.inport_len_i(inport_len_w)
    ,.inport_addr_i(write_addr_q)
    ,.inport_write_data_i(stream_tdata_w)
    ,.inport_accept_o(stream_tready_w)
    ,.inport_ack_o(mem_ack_w)
    ,.inport_error_o()
    ,.inport_read_data_o()
);

//-----------------------------------------------------------------
// Bursts that were started before the latest start
//-----------------------------------------------------------------
wire last_beat_w = beat_w && (in_burst_q == 8'd1);

reg burst_old_q;

always @ (posedge clk_i )
if (rst_i)
    burst_old_q <= 1'b0;
else if (start_w)
    burst_old_q <= mid_burst_w && !last_beat_w;
else if (last_beat_w)
    burst_old_q <= 1'b0;

// A data beat that belongs to the current capture
wire beat_cur_w = beat_w && !burst_old_q && !start_w;

//-----------------------------------------------------------------
// Buffer Full (one-shot mode)
//-----------------------------------------------------------------
reg buffer_full_q;

always @ (posedge clk_i )
if (rst_i)
    buffer_full_q <= 1'b0;
else if (start_w)
    buffer_full_q <= 1'b0;
else if (beat_cur_w && !run_cont_q && (write_addr_q == run_end_q))
    buffer_full_q <= 1'b1;

assign buffer_full_w = buffer_full_q;

//-----------------------------------------------------------------
// Buffer Wrapped (continuous mode)
//-----------------------------------------------------------------
reg buffer_wrap_q;

always @ (posedge clk_i )
if (rst_i)
    buffer_wrap_q <= 1'b0;
else if (start_w)
    buffer_wrap_q <= 1'b0;
else if (beat_cur_w && run_cont_q && (write_addr_q == run_end_q))
    buffer_wrap_q <= 1'b1;

assign buffer_wrapped_w = buffer_wrap_q;

//-----------------------------------------------------------------
// Write Address
//-----------------------------------------------------------------
always @ (posedge clk_i )
if (rst_i)
    write_addr_q <= 32'b0;
else if (start_w)
    write_addr_q <= buffer_base_w;
else if (beat_cur_w)
begin
    if (write_addr_q == run_end_q)
        write_addr_q <= run_base_q;
    else
        write_addr_q <= write_addr_q + 32'd4;
end

//-----------------------------------------------------------------
// Outstanding write transactions / stale responses
//-----------------------------------------------------------------
reg [5:0] outstanding_q;

always @ (posedge clk_i )
if (rst_i)
    outstanding_q <= 6'd0;
else if (txn_push_w && !mem_ack_w)
    outstanding_q <= outstanding_q + 6'd1;
else if (!txn_push_w && mem_ack_w)
    outstanding_q <= outstanding_q - 6'd1;

// Responses that still belong to the previous capture. No transaction
// can be started in the start cycle (hold_w), so the count after this
// cycle is outstanding_q minus a response arriving now.
reg [5:0] stale_q;

always @ (posedge clk_i )
if (rst_i)
    stale_q <= 6'd0;
else if (start_w)
    stale_q <= outstanding_q - {5'd0, mem_ack_w};
else if (mem_ack_w && (stale_q != 6'd0))
    stale_q <= stale_q - 6'd1;

wire ack_cur_w = mem_ack_w && (stale_q == 6'd0) && !start_w;

//-----------------------------------------------------------------
// Read pointer (based on completed writes)
//-----------------------------------------------------------------
reg [31:0] buffer_current_q;

wire [31:0] buffer_done_w = run_end_q + 32'd4;

always @ (posedge clk_i )
if (rst_i)
    buffer_current_q <= 32'b0;
else if (start_w)
    buffer_current_q <= buffer_base_w;
else if (ack_cur_w && (buffer_current_q != buffer_done_w))
begin
    if (buffer_current_q == run_end_q)
        buffer_current_q <= run_cont_q ? run_base_q : buffer_done_w;
    else
        buffer_current_q <= buffer_current_q + (mem_was_burst_w ? 32'd32 : 32'd4);
end

assign buffer_current_w = buffer_current_q;

//-----------------------------------------------------------------
// Busy: anything still to be written or acknowledged (STS.BUSY)
//
// Covers the sample FIFO in logic_capture (exact word count), the
// buffer FIFO (stream_count_q, exact), a burst in progress and write
// responses not yet received. FIFO valid flags alone are not enough:
// they rise two cycles after a push. The sample clock CDC FIFO is not
// included - nothing from it is accepted once ENABLED=0.
// Registered: lags by one cycle. No word can be accepted after the
// ENABLED=0 write completes, and the following STS read arrives at
// least two cycles later, so the lag is never visible to the host.
//-----------------------------------------------------------------
reg busy_q;

always @ (posedge clk_i )
if (rst_i)
    busy_q <= 1'b0;
else
    busy_q <= core_pending_w || fifo_tvalid_w ||
              (stream_count_q != 32'd0) || stream_tvalid_int_w ||
              mid_burst_w || (outstanding_q != 6'd0) || flush_pend_q;

assign buffer_busy_w = busy_q;

endmodule
