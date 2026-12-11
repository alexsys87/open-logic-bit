//-----------------------------------------------------------------
// Extended self-checking testbench for logic_analyzer_axi
//
// Uses axi_hp_model (independent AW/W, back-pressure, protocol and
// address-window checkers) and an asynchronous sample clock.
//
//   T01 unarmed   - BASE/END never programmed: nothing may be written
//   T02 regs      - register access, W-before-AW ordering
//   T03 rle16     - 16-bit RLE, async 80 MHz sample clock, HP stalls
//   T04 rle24     - 24-bit RLE with run-length saturation at 255
//   T05 div       - CLK_DIV=3 on an async clock: sampling must be regular
//   T06 trig_edge - rising edge trigger
//   T07 trig_lvl  - level trigger
//   T08 stop      - after ENABLED=0 no further writes, data intact
//   T09 restart   - stalled capture, stop, restart: no stale data
//   T10 full      - one-shot: stops exactly at END, stays in window
//   T11 cont      - continuous ring: wraps, stays in window, ordered
//   T12 first     - first run counts only samples since ENABLED
//   T13 cdc_ovf   - sample clock faster than core: loss must be flagged
//-----------------------------------------------------------------
`timescale 1ns/1ps

module tb_la_full;

localparam CORE_HALF = 5.0;            // 100 MHz core / AXI

// Register map
localparam LA_CFG      = 12'h00;
localparam LA_STS      = 12'h04;
localparam LA_BASE     = 12'h08;
localparam LA_END      = 12'h0c;
localparam LA_CURRENT  = 12'h10;
localparam LA_SAMPLES  = 12'h14;
localparam LA_TRIG_EN  = 12'h18;
localparam LA_TRIG_SN  = 12'h1c;
localparam LA_TRIG_LV  = 12'h20;

localparam CFG_EN      = 32'h1;
localparam CFG_CONT    = 32'h8000_0000;
localparam CFG_TEST    = 32'h100;
localparam W16         = 32'h00;
localparam W24         = 32'h40;
localparam W32         = 32'h80;

//-----------------------------------------------------------------
// Clocks
//-----------------------------------------------------------------
reg  clk_q;
reg  sclk_q;
real sample_half;

initial clk_q = 1'b0;
always #(CORE_HALF) clk_q = ~clk_q;

initial begin sample_half = 6.25; sclk_q = 1'b0; end
always #(sample_half) sclk_q = ~sclk_q;

reg resetn_q;

//-----------------------------------------------------------------
// DUT
//-----------------------------------------------------------------
reg  [31:0] probe_q;

reg  [11:0] s_awaddr_q;  reg s_awvalid_q;  wire s_awready_w;
reg  [31:0] s_wdata_q;   reg s_wvalid_q;   wire s_wready_w;
wire [ 1:0] s_bresp_w;   wire s_bvalid_w;  reg  s_bready_q;
reg  [11:0] s_araddr_q;  reg s_arvalid_q;  wire s_arready_w;
wire [31:0] s_rdata_w;   wire [1:0] s_rresp_w; wire s_rvalid_w; reg s_rready_q;

wire [ 3:0] m_awid;   wire [31:0] m_awaddr; wire [7:0] m_awlen; wire [2:0] m_awsize;
wire [ 1:0] m_awburst; wire m_awlock; wire [3:0] m_awcache; wire [2:0] m_awprot;
wire [ 3:0] m_awqos;  wire m_awvalid; wire m_awready;
wire [31:0] m_wdata;  wire [3:0] m_wstrb; wire m_wlast; wire m_wvalid; wire m_wready;
wire [ 3:0] m_bid;    wire [1:0] m_bresp; wire m_bvalid; wire m_bready;
wire [ 3:0] m_arid;   wire [31:0] m_araddr; wire [7:0] m_arlen; wire [2:0] m_arsize;
wire [ 1:0] m_arburst; wire m_arlock; wire [3:0] m_arcache; wire [2:0] m_arprot;
wire [ 3:0] m_arqos;  wire m_arvalid; wire m_arready;
wire m_rvalid_w;

logic_analyzer_axi
#( .NUM_CHANNELS(32), .AXI_ID(0), .EXT_CLK_SUPPORT(0) )
u_dut
(
     .s_axi_aclk(clk_q), .s_axi_aresetn(resetn_q)
    ,.sample_clk_i(sclk_q), .ext_clk_i(1'b0)
    ,.probe_i(probe_q)
    ,.s_axi_awaddr(s_awaddr_q), .s_axi_awprot(3'b0), .s_axi_awvalid(s_awvalid_q), .s_axi_awready(s_awready_w)
    ,.s_axi_wdata(s_wdata_q), .s_axi_wstrb(4'hF), .s_axi_wvalid(s_wvalid_q), .s_axi_wready(s_wready_w)
    ,.s_axi_bresp(s_bresp_w), .s_axi_bvalid(s_bvalid_w), .s_axi_bready(s_bready_q)
    ,.s_axi_araddr(s_araddr_q), .s_axi_arprot(3'b0), .s_axi_arvalid(s_arvalid_q), .s_axi_arready(s_arready_w)
    ,.s_axi_rdata(s_rdata_w), .s_axi_rresp(s_rresp_w), .s_axi_rvalid(s_rvalid_w), .s_axi_rready(s_rready_q)
    ,.m_axi_awid(m_awid), .m_axi_awaddr(m_awaddr), .m_axi_awlen(m_awlen), .m_axi_awsize(m_awsize)
    ,.m_axi_awburst(m_awburst), .m_axi_awlock(m_awlock), .m_axi_awcache(m_awcache), .m_axi_awprot(m_awprot)
    ,.m_axi_awqos(m_awqos), .m_axi_awvalid(m_awvalid), .m_axi_awready(m_awready)
    ,.m_axi_wdata(m_wdata), .m_axi_wstrb(m_wstrb), .m_axi_wlast(m_wlast), .m_axi_wvalid(m_wvalid), .m_axi_wready(m_wready)
    ,.m_axi_bid(m_bid), .m_axi_bresp(m_bresp), .m_axi_bvalid(m_bvalid), .m_axi_bready(m_bready)
    ,.m_axi_arid(m_arid), .m_axi_araddr(m_araddr), .m_axi_arlen(m_arlen), .m_axi_arsize(m_arsize)
    ,.m_axi_arburst(m_arburst), .m_axi_arlock(m_arlock), .m_axi_arcache(m_arcache), .m_axi_arprot(m_arprot)
    ,.m_axi_arqos(m_arqos), .m_axi_arvalid(m_arvalid), .m_axi_arready(m_arready)
    ,.m_axi_rid(4'b0), .m_axi_rdata(32'b0), .m_axi_rresp(2'b0), .m_axi_rlast(1'b0)
    ,.m_axi_rvalid(m_rvalid_w), .m_axi_rready()
    ,.status_enabled_o(), .status_triggered_o(), .status_overflow_o(), .cfg_clk_src_ext_o()
);

axi_hp_model #( .ADDR_BITS(17) ) u_mem
(
     .clk_i(clk_q), .rst_i(~resetn_q)
    ,.awid_i(m_awid), .awaddr_i(m_awaddr), .awlen_i(m_awlen), .awsize_i(m_awsize)
    ,.awburst_i(m_awburst), .awvalid_i(m_awvalid), .awready_o(m_awready)
    ,.wdata_i(m_wdata), .wstrb_i(m_wstrb), .wlast_i(m_wlast), .wvalid_i(m_wvalid), .wready_o(m_wready)
    ,.bid_o(m_bid), .bresp_o(m_bresp), .bvalid_o(m_bvalid), .bready_i(m_bready)
    ,.arvalid_i(m_arvalid), .arready_o(m_arready), .rvalid_o(m_rvalid_w)
);

//-----------------------------------------------------------------
// Bookkeeping
//-----------------------------------------------------------------
integer errors;
integer test_errors;
integer seed;

task fail;
    input [8*96-1:0] msg;
begin
    $display("    FAIL: %0s", msg);
    test_errors = test_errors + 1;
end
endtask

task begin_test;
    input [8*64-1:0] name;
begin
    test_errors = 0;
    $display("\n--- %0s", name);
end
endtask

task end_test;
    input [8*64-1:0] name;
begin
    if (test_errors == 0)
        $display("    PASS  %0s", name);
    else
        $display("    FAIL  %0s (%0d)", name, test_errors);
    errors = errors + test_errors;
end
endtask

//-----------------------------------------------------------------
// AXI4-Lite BFM
//-----------------------------------------------------------------
task axi_write;
    input [11:0] addr;
    input [31:0] data;
begin
    @(posedge clk_q);
    s_awaddr_q <= addr; s_awvalid_q <= 1'b1;
    s_wdata_q  <= data; s_wvalid_q  <= 1'b1;
    s_bready_q <= 1'b1;
    fork
        begin
            @(posedge clk_q);
            while (!s_awready_w) @(posedge clk_q);
            s_awvalid_q <= 1'b0;
        end
        begin
            @(posedge clk_q);
            while (!s_wready_w) @(posedge clk_q);
            s_wvalid_q <= 1'b0;
        end
    join
    while (!s_bvalid_w) @(posedge clk_q);
    @(posedge clk_q);
    s_bready_q <= 1'b0;
end
endtask

task axi_write_data_first;
    input [11:0] addr;
    input [31:0] data;
begin
    @(posedge clk_q);
    s_wdata_q <= data; s_wvalid_q <= 1'b1; s_bready_q <= 1'b1;
    @(posedge clk_q);
    while (!s_wready_w) @(posedge clk_q);
    s_wvalid_q <= 1'b0; s_wdata_q <= 32'hBADC0FFE;
    repeat (4) @(posedge clk_q);
    s_awaddr_q <= addr; s_awvalid_q <= 1'b1;
    @(posedge clk_q);
    while (!s_awready_w) @(posedge clk_q);
    s_awvalid_q <= 1'b0;
    while (!s_bvalid_w) @(posedge clk_q);
    @(posedge clk_q);
    s_bready_q <= 1'b0;
end
endtask

task axi_read;
    input  [11:0] addr;
    output [31:0] data;
begin
    @(posedge clk_q);
    s_araddr_q <= addr; s_arvalid_q <= 1'b1; s_rready_q <= 1'b1;
    @(posedge clk_q);
    while (!s_arready_w) @(posedge clk_q);
    s_arvalid_q <= 1'b0;
    while (!s_rvalid_w) @(posedge clk_q);
    data = s_rdata_w;
    @(posedge clk_q);
    s_rready_q <= 1'b0;
end
endtask

// Poll STS.BUSY after a stop; returns the cycles waited
integer busy_wait_cycles;
task wait_idle;
    reg [31:0] st;
    integer n;
begin
    n = 0;
    st = 32'h10;
    while (st[4] && n < 200000)
    begin
        axi_read(12'h04, st);
        n = n + 1;
    end
    busy_wait_cycles = n;
    if (st[4])
    begin
        $display("    STS.BUSY stuck at 1");
        test_errors = test_errors + 1;
    end
end
endtask

task wait_core;
    input integer n;
begin
    repeat (n) @(posedge clk_q);
end
endtask

//-----------------------------------------------------------------
// Probe drivers (sample clock domain)
//-----------------------------------------------------------------
localparam GMAX = 262144;

reg  [31:0] gold [0:GMAX-1];
integer     gold_n;
integer     gold_last_len;
reg  [31:0] gold_mask;

// Free running counter mode
reg count_mode_q;
initial count_mode_q = 1'b0;
always @ (posedge sclk_q)
    if (count_mode_q)
        probe_q <= probe_q + 32'd1;

task park;
    input [31:0] v;
    input integer n;
    integer k;
begin
    for (k=0;k<n;k=k+1)
    begin
        @(posedge sclk_q);
        probe_q <= v;
    end
end
endtask

task drive_run;
    input [31:0] v;
    input integer len;
    integer k;
begin
    for (k=0;k<len;k=k+1)
    begin
        @(posedge sclk_q);
        probe_q <= v;
        if (gold_n < GMAX)
        begin
            gold[gold_n] = v;
            gold_n = gold_n + 1;
        end
    end
    gold_last_len = len;
end
endtask

// Random runs; consecutive values always differ, never equal to 'avoid'
task drive_random;
    input integer runs;
    input integer minlen;
    input integer maxlen;
    input [31:0]  avoid;
    input [31:0]  tag;      // OR-ed into every value
    input [31:0]  mask;
    integer r, len;
    reg [31:0] v, prev;
begin
    prev = avoid;
    for (r=0;r<runs;r=r+1)
    begin
        v = (($random(seed) & mask) | tag) & mask;
        while (v == prev || v == avoid)
            v = (($random(seed) & mask) | tag) & mask;
        len = minlen + ((($random(seed) & 32'h7fffffff)) % (maxlen-minlen+1));
        drive_run(v, len);
        prev = v;
    end
end
endtask

//-----------------------------------------------------------------
// Capture readback / decode
//-----------------------------------------------------------------
reg  [31:0] dec [0:GMAX-1];
integer     dec_n;

task decode;
    input [31:0] base;
    input integer words;
    input integer width;
    integer k, j, cnt;
    reg [31:0] w, v;
begin
    dec_n = 0;
    for (k=0;k<words;k=k+1)
    begin
        w = u_mem.mem[(base >> 2) + k];
        if (width == 16)      begin v = {16'b0, w[15:0]}; cnt = w[31:16]; end
        else if (width == 24) begin v = { 8'b0, w[23:0]}; cnt = w[31:24]; end
        else                  begin v = w;                cnt = 1;        end
        for (j=0;j<cnt;j=j+1)
            if (dec_n < GMAX)
            begin
                dec[dec_n] = v;
                dec_n = dec_n + 1;
            end
    end
end
endtask

// Compare golden against decoded samples. Alignment: first decoded
// sample that differs from 'parked'. The last golden run is incomplete
// in the capture (RLE emits a run only when it ends) and is skipped.
task compare;
    input [31:0] parked;
    integer i0, k, n, bad;
begin
    i0 = 0;
    while (i0 < dec_n && dec[i0] == parked)
        i0 = i0 + 1;
    n   = gold_n - gold_last_len;
    bad = 0;
    if (i0 + n > dec_n)
    begin
        $display("    decoded %0d samples, need %0d after offset %0d", dec_n, n, i0);
        fail("capture shorter than golden pattern");
    end
    else
    begin
        for (k=0;k<n;k=k+1)
            if (dec[i0+k] !== gold[k])
            begin
                if (bad < 4)
                    $display("    sample %0d: got %08x expected %08x", k, dec[i0+k], gold[k]);
                bad = bad + 1;
            end
        if (bad != 0)
            fail("decoded samples differ from golden");
        else
            $display("    %0d samples match (offset %0d)", n, i0);
    end
end
endtask

// Common start sequence (same order as the libsigrok driver)
task start_capture;
    input [31:0] base;
    input [31:0] end_addr;
    input [31:0] cfg;
    input [31:0] trig_en;
    input [31:0] trig_sense;
    input [31:0] trig_level;
begin
    axi_write(LA_CFG, 32'h0);
    axi_write(LA_BASE, base);
    axi_write(LA_END,  end_addr);
    axi_write(LA_CFG, cfg & ~CFG_EN);
    axi_write(LA_TRIG_EN, trig_en);
    axi_write(LA_TRIG_SN, trig_sense);
    axi_write(LA_TRIG_LV, trig_level);
    axi_write(LA_CFG, cfg | CFG_EN);
end
endtask

task check_bus_clean;
begin
    if (u_mem.proto_errors != 0)  fail("AXI protocol violations on the HP port");
    if (u_mem.bound_errors != 0)  fail("writes outside the allowed window");
    if (u_mem.read_requests != 0) fail("unexpected read requests");
end
endtask

//-----------------------------------------------------------------
// Coverage of the start/stop corner cases in logic_capture_mem
//-----------------------------------------------------------------
integer accepted_words;        // words accepted into the core since the last start
initial accepted_words = 0;
always @ (posedge clk_q)
if (resetn_q)
begin
    if (u_dut.u_capture.start_w)
        accepted_words = 0;
    else if (u_dut.u_capture.u_core.data_push_w && u_dut.u_capture.u_core.data_accept_w)
        accepted_words = accepted_words + 1;
end

integer cov_start_mid_burst;   // start while a burst was in progress
integer cov_start_stale;       // start with write responses outstanding
integer cov_stop_mid_burst;    // stop while a burst was in progress
initial begin cov_start_mid_burst = 0; cov_start_stale = 0; cov_stop_mid_burst = 0; end

always @ (posedge clk_q)
if (resetn_q)
begin
    if (u_dut.u_capture.start_w && u_dut.u_capture.mid_burst_w)
        cov_start_mid_burst = cov_start_mid_burst + 1;
    if (u_dut.u_capture.start_w && u_dut.u_capture.outstanding_q != 0)
        cov_start_stale = cov_start_stale + 1;
    if (!u_dut.u_capture.enabled_w && u_dut.u_capture.enabled_q && u_dut.u_capture.mid_burst_w)
        cov_stop_mid_burst = cov_stop_mid_burst + 1;
end

//-----------------------------------------------------------------
// Test sequence
//-----------------------------------------------------------------
reg [31:0] rd, sts, cur, cur2, smp, smp2, w0, prevw;
integer    words, k, beats0, diffs_bad, seams, seam_at, it, i0, bad, hits;
reg [31:0] tag;
real       t0, t1, rate, exp_rate;

localparam BASE = 32'h0000_4000;

initial
begin
    $dumpfile("tb_full.vcd");
    $dumpvars(1, tb_la_full);

    errors = 0; seed = 32'h0bad_5eed;
    if ($value$plusargs("seed=%d", seed))
        $display("seed = %0d", seed);
    u_mem.seed = seed ^ 32'h1234_5678;
    probe_q = 32'h0;
    s_awaddr_q = 0; s_awvalid_q = 0; s_wdata_q = 0; s_wvalid_q = 0; s_bready_q = 0;
    s_araddr_q = 0; s_arvalid_q = 0; s_rready_q = 0;
    resetn_q = 1'b0;
    wait_core(20);
    resetn_q = 1'b1;
    wait_core(20);

    //=============================================================
    begin_test("T01 unarmed: BASE/END not programmed -> no DDR writes");
    probe_q = 32'h0;
    axi_write(LA_CFG, W16 | CFG_EN);
    drive_random(200, 1, 4, 32'h0, 32'h0, 32'hFFFF);
    wait_core(500);
    axi_write(LA_CFG, 32'h0);
    wait_core(200);
    $display("    beats written with default BASE/END: %0d (first at %08x)",
             u_mem.beat_count, 32'h0);
    if (u_mem.beat_count != 0)
        fail("core wrote to DDR without BASE/END programmed (default BASE=0 hits the kernel)");
    axi_read(LA_STS, sts);
    $display("    STS = %08x", sts);
    if (!sts[3]) fail("STS.BUF_ERR not reported for an unprogrammed window");
    end_test("T01");

    //=============================================================
    begin_test("T02 register access + W-before-AW");
    axi_write(LA_BASE, BASE);
    axi_write(LA_END,  BASE + 32'h1FC);
    axi_read(LA_BASE, rd); if (rd !== BASE) fail("BASE readback");
    axi_read(LA_END,  rd); if (rd !== BASE + 32'h1FC) fail("END readback");
    axi_write_data_first(LA_TRIG_EN, 32'h1234_ABCD);
    axi_read(LA_TRIG_EN, rd);
    if (rd !== 32'h1234_ABCD) fail("W-before-AW write lost");
    axi_write(LA_TRIG_EN, 32'h0);
    axi_read(LA_STS, sts);
    if (sts[29:24] !== 6'd32) fail("NUM_CHANNELS");
    if (sts[3]) fail("STS.BUF_ERR still set after BASE/END were written");
    if (sts[4]) fail("STS.BUSY set while idle");
    end_test("T02");

    //=============================================================
    begin_test("T03 16-bit RLE, async 80 MHz sample clock, HP stalls 30%");
    sample_half = 6.25;
    u_mem.stall_pct = 30;
    u_mem.chk_en = 1'b1; u_mem.chk_lo = BASE; u_mem.chk_hi = BASE + 32'hFFFC;
    probe_q = 32'h0000_AAAA;
    park(32'h0000_AAAA, 50);
    start_capture(BASE, BASE + 32'hFFFC, W16, 0, 0, 0);
    gold_n = 0;
    drive_random(400, 1, 24, 32'h0000_AAAA, 32'h0, 32'hFFFF);
    drive_run(32'h0000_5555, 20);
    wait_core(3000);
    axi_read(LA_CURRENT, cur);
    axi_read(LA_STS, sts);
    if (sts[2]) fail("DATA_LOSS");
    words = (cur - BASE) >> 2;
    decode(BASE, words, 16);
    compare(32'h0000_AAAA);
    $display("    %0d words, %0d bursts, %0d singles", words, u_mem.burst_count, u_mem.single_count);
    axi_write(LA_CFG, 32'h0);
    check_bus_clean;
    end_test("T03");

    //=============================================================
    begin_test("T04 24-bit RLE with count saturation");
    wait_core(500);
    park(32'h0012_3456, 20);
    start_capture(BASE, BASE + 32'hFFFC, W24, 0, 0, 0);
    gold_n = 0;
    drive_run(32'h00AB_CDEF, 600);
    drive_run(32'h0000_0001, 3);
    drive_run(32'h00FF_0000, 255);
    drive_run(32'h0000_0002, 256);
    drive_random(100, 1, 400, 32'h0012_3456, 32'h0, 32'h00FF_FFFF);
    drive_run(32'h0055_5555, 10);
    wait_core(3000);
    axi_read(LA_CURRENT, cur);
    words = (cur - BASE) >> 2;
    decode(BASE, words, 24);
    compare(32'h0012_3456);
    axi_write(LA_CFG, 32'h0);
    check_bus_clean;
    end_test("T04");

    //=============================================================
    begin_test("T05 CLK_DIV=3 on async 49.26 MHz sample clock");
    // Probe is a sample counter: with a correct divider every stored
    // (32-bit, uncompressed) word is exactly 4 above the previous one.
    wait_core(500);
    sample_half = 10.15;
    wait_core(50);
    count_mode_q = 1'b1;                      // counter runs across start/stop
    start_capture(BASE, BASE + 32'hFFFC, W32 | (3 << 2), 0, 0, 0);
    wait_core(200);
    axi_read(LA_SAMPLES, smp);  t0 = $realtime;
    wait_core(4000);
    axi_read(LA_SAMPLES, smp2); t1 = $realtime;
    axi_write(LA_CFG, 32'h0);
    wait_core(500);
    axi_read(LA_CURRENT, cur);
    count_mode_q = 1'b0;
    rate     = (smp2 - smp) / ((t1 - t0) * 1.0e-9);
    exp_rate = 1.0e9 / (sample_half * 2.0 * 4.0);
    $display("    rate %0.3f MS/s, expected %0.3f MS/s", rate/1.0e6, exp_rate/1.0e6);
    if (rate < exp_rate*0.98 || rate > exp_rate*1.02) fail("sample rate off by more than 2%");
    words = (cur - BASE) >> 2;
    diffs_bad = 0;
    for (k=1;k<words;k=k+1)
        if (u_mem.mem[(BASE>>2)+k] - u_mem.mem[(BASE>>2)+k-1] != 32'd4)
        begin
            if (diffs_bad < 4)
                $display("    word %0d: step %0d (expected 4)", k,
                         u_mem.mem[(BASE>>2)+k] - u_mem.mem[(BASE>>2)+k-1]);
            diffs_bad = diffs_bad + 1;
        end
    $display("    %0d words, %0d irregular steps", words, diffs_bad);
    if (diffs_bad != 0) fail("divider produces irregular sampling (clk_div in wrong clock domain)");
    sample_half = 6.25;
    check_bus_clean;
    end_test("T05");

    //=============================================================
    begin_test("T06 rising edge trigger on ch5");
    wait_core(500);
    probe_q = 32'h0000_0001;
    park(32'h0000_0001, 20);
    start_capture(BASE, BASE + 32'hFFFC, W16, 32'h20, 32'h20, 32'h0);
    // Pre-trigger activity with ch5 low - must not be stored
    drive_random(50, 1, 8, 32'h0000_0001, 32'h0, 32'hFFDF);
    drive_run(32'h0000_0003, 40);             // last run before the edge
    axi_read(LA_STS, sts);
    if (sts[0]) fail("STS.TRIG set before the trigger edge");
    gold_n = 0;
    drive_random(60, 1, 8, 32'h0000_0003, 32'h20, 32'hFFFF);  // all with ch5 set
    drive_run(32'h0000_0000, 10);
    wait_core(1000);
    axi_read(LA_STS, sts);
    if (!sts[0]) fail("STS.TRIG not set after edge");
    axi_read(LA_CURRENT, cur);
    words = (cur - BASE) >> 2;
    w0 = u_mem.mem[BASE>>2];
    if (w0[15:0] !== 16'h0003) begin $display("    first word %08x", w0); fail("first stored word is not the pre-edge run"); end
    decode(BASE, words, 16);
    compare(32'h0000_0003);
    axi_write(LA_CFG, 32'h0);
    check_bus_clean;
    end_test("T06");

    //=============================================================
    begin_test("T07 level trigger, ch6 high");
    wait_core(500);
    park(32'h0000_0000, 20);
    start_capture(BASE, BASE + 32'hFFFC, W16, 32'h40, 32'h40, 32'h40);
    drive_random(50, 1, 8, 32'h0, 32'h0, 32'hFFBF);
    drive_run(32'h0000_0001, 5);
    gold_n = 0;
    drive_random(60, 1, 8, 32'h0000_0001, 32'h40, 32'hFFFF);
    drive_run(32'h0000_0000, 10);
    wait_core(1000);
    axi_read(LA_CURRENT, cur);
    words = (cur - BASE) >> 2;
    w0 = u_mem.mem[BASE>>2];
    if (!w0[6]) begin $display("    first word %08x", w0); fail("first stored word does not satisfy the level trigger"); end
    decode(BASE, words, 16);
    compare(32'h0000_0001);
    axi_write(LA_CFG, 32'h0);
    check_bus_clean;
    end_test("T07");

    //=============================================================
    begin_test("T08 stop: drain, then no further writes, data intact");
    wait_core(500);
    park(32'h0000_1111, 20);
    start_capture(BASE, BASE + 32'hFFFC, W16, 0, 0, 0);
    gold_n = 0;
    drive_random(300, 1, 10, 32'h0000_1111, 32'h0, 32'hFFFF);
    drive_run(32'h0000_2222, 10);
    wait_core(2000);
    axi_read(LA_CURRENT, cur);
    axi_write(LA_CFG, 32'h0);                 // STOP first (like la_test)
    wait_idle;                                // drain finished
    beats0 = u_mem.beat_count;
    w0     = u_mem.mem[BASE>>2];
    axi_read(LA_CURRENT, cur2);
    // Signal keeps toggling while the analyzer is stopped (not golden)
    k = gold_n; seam_at = gold_last_len;
    drive_random(400, 1, 3, 32'h0000_2222, 32'h0, 32'hFFFF);
    gold_n = k; gold_last_len = seam_at;
    wait_core(3000);
    $display("    beats after stop: %0d, word[BASE] %08x -> %08x, CURRENT %08x -> %08x",
             u_mem.beat_count - beats0, w0, u_mem.mem[BASE>>2], cur, cur2);
    if (u_mem.beat_count != beats0) fail("core keeps writing DDR while stopped");
    if (u_mem.mem[BASE>>2] !== w0)  fail("first captured word overwritten after stop");
    if (cur2 !== cur)                fail("CURRENT not preserved after stop");
    decode(BASE, (cur - BASE) >> 2, 16);
    compare(32'h0000_1111);
    check_bus_clean;
    end_test("T08");

    //=============================================================
    begin_test("T09 restart after a stalled capture: no stale data");
    wait_core(500);
    park(32'h0000_0000, 20);
    u_mem.stall_pct = 100;                    // HP port blocked
    start_capture(BASE, BASE + 32'hFFFC, W16, 0, 0, 0);
    drive_random(3000, 1, 2, 32'h0, 32'h0000_A000, 32'h0000_AFFF);   // tag 0xA
    axi_write(LA_CFG, 32'h0);                 // stop with full FIFOs
    u_mem.stall_pct = 0;
    // restart right away, like the driver does
    park(32'h0000_B000, 30);
    start_capture(BASE, BASE + 32'hFFFC, W16, 0, 0, 0);
    gold_n = 0;
    drive_random(200, 1, 6, 32'h0000_B000, 32'h0000_B000, 32'h0000_BFFF);  // tag 0xB
    drive_run(32'h0000_B000, 10);
    wait_core(3000);
    axi_read(LA_CURRENT, cur);
    axi_read(LA_STS, sts);
    words = (cur - BASE) >> 2;
    seams = 0;
    for (k=0;k<words;k=k+1)
        if (u_mem.mem[(BASE>>2)+k][15:12] == 4'hA)
            seams = seams + 1;
    $display("    %0d words in new capture, %0d of them from the previous capture", words, seams);
    if (seams != 0) fail("stale samples from the previous capture in the new one");
    if (sts[2])     fail("DATA_LOSS carried over into the new capture");
    decode(BASE, words, 16);
    compare(32'h0000_B000);
    axi_write(LA_CFG, 32'h0);
    check_bus_clean;
    end_test("T09");

    //=============================================================
    begin_test("T10 one-shot: stop exactly at END (64-word window)");
    sample_half = 10.0;
    wait_core(2000);
    u_mem.fill(32'hDEADBEEF);
    u_mem.stall_pct = 20;
    u_mem.chk_lo = BASE + 32'h100; u_mem.chk_hi = BASE + 32'h100 + 63*4;
    count_mode_q = 1'b1;
    start_capture(BASE + 32'h100, BASE + 32'h100 + 63*4, W32, 0, 0, 0);
    wait_core(3000);
    axi_read(LA_CURRENT, cur);
    $display("    CURRENT %08x (END %08x)", cur, BASE + 32'h100 + 63*4);
    if (cur !== BASE + 32'h100 + 64*4) fail("CURRENT is not END+4 for a full one-shot buffer");
    diffs_bad = 0;
    for (k=1;k<64;k=k+1)
        if (u_mem.mem[((BASE+32'h100)>>2)+k] - u_mem.mem[((BASE+32'h100)>>2)+k-1] != 32'd1)
            diffs_bad = diffs_bad + 1;
    if (diffs_bad != 0) fail("window content not a gapless sequence");
    if (u_mem.mem[((BASE+32'h100)>>2)-1] !== 32'hDEADBEEF ||
        u_mem.mem[((BASE+32'h100)>>2)+64] !== 32'hDEADBEEF)
        fail("memory just outside the window was touched");
    axi_write(LA_CFG, 32'h0);
    count_mode_q = 1'b0;
    check_bus_clean;
    end_test("T10");

    //=============================================================
    begin_test("T11 continuous ring (CONT=1)");
    wait_core(500);
    u_mem.stall_pct = 20;
    count_mode_q = 1'b1;
    start_capture(BASE + 32'h100, BASE + 32'h100 + 63*4, W32 | CFG_CONT, 0, 0, 0);
    wait_core(3000);
    axi_read(LA_STS, sts);
    axi_write(LA_CFG, 32'h0);                 // stop (also clears CONT)
    wait_core(500);
    axi_read(LA_CURRENT, cur);
    count_mode_q = 1'b0;
    if (!sts[1]) fail("STS.WRAPPED not set");
    seams = 0; seam_at = -1;
    for (k=0;k<64;k=k+1)
        if (u_mem.mem[((BASE+32'h100)>>2)+((k+1)%64)] - u_mem.mem[((BASE+32'h100)>>2)+k] != 32'd1)
        begin
            seams = seams + 1;
            seam_at = (k+1)%64;
        end
    $display("    ring seams %0d, oldest word at index %0d, CURRENT index %0d",
             seams, seam_at, (cur - (BASE+32'h100)) >> 2);
    if (seams != 1) fail("ring content is not a single ordered sequence");
    if (seam_at != ((cur - (BASE+32'h100)) >> 2)) fail("CURRENT does not point at the oldest word");
    u_mem.chk_lo = BASE; u_mem.chk_hi = BASE + 32'hFFFC;
    u_mem.stall_pct = 0;
    sample_half = 6.25;
    check_bus_clean;
    end_test("T11");

    //=============================================================
    begin_test("T12 first run length counts only enabled samples");
    wait_core(500);
    probe_q = 32'h0000_7777;
    axi_write(LA_CFG, 32'h0);
    axi_write(LA_BASE, BASE);
    axi_write(LA_END, BASE + 32'hFFFC);
    axi_write(LA_CFG, W16);
    park(32'h0000_7777, 3000);                // long idle time before ENABLE
    axi_write(LA_CFG, W16 | CFG_EN);          // returns after the B response
    park(32'h0000_7777, 100);                 // exactly 100 samples after enable
    drive_run(32'h0000_1234, 20);
    drive_run(32'h0000_4321, 20);
    wait_core(1000);
    w0 = u_mem.mem[BASE>>2];
    $display("    first word %08x: value %04x count %0d (expected ~100)", w0, w0[15:0], w0[31:16]);
    if (w0[15:0] !== 16'h7777) fail("first word is not the idle value");
    else if (w0[31:16] > 108 || w0[31:16] < 92)
        fail("first run includes samples from before ENABLED");
    axi_write(LA_CFG, 32'h0);
    check_bus_clean;
    end_test("T12");

    //=============================================================
    begin_test("T13 sample clock faster than core: loss must be flagged");
    wait_core(500);
    sample_half = 4.0;                        // 125 MHz > 100 MHz core
    wait_core(20);
    count_mode_q = 1'b1;
    start_capture(BASE, BASE + 32'hFFFC, W32, 0, 0, 0);
    wait_core(2000);
    axi_write(LA_CFG, 32'h0);
    wait_core(1000);
    axi_read(LA_STS, sts);
    axi_read(LA_CURRENT, cur);
    count_mode_q = 1'b0;
    words = (cur - BASE) >> 2;
    diffs_bad = 0;
    for (k=1;k<words;k=k+1)
        if (u_mem.mem[(BASE>>2)+k] - u_mem.mem[(BASE>>2)+k-1] != 32'd1)
            diffs_bad = diffs_bad + 1;
    $display("    %0d gaps in the stored sequence, STS.DATA_LOSS = %0d, bursts so far %0d",
             diffs_bad, sts[2], u_mem.burst_count);
    if (u_mem.burst_count == 0) fail("8-beat burst path never used");
    if (diffs_bad != 0 && !sts[2]) fail("samples silently lost (no DATA_LOSS)");
    sample_half = 6.25;
    check_bus_clean;
    end_test("T13");

    //=============================================================
    begin_test("T14 stress: 40 restarts with the previous capture still in flight");
    // Each iteration:
    //  1. background capture into window B, stopped while the HP port is
    //     fully blocked -> transactions (incl. partial bursts) in flight
    //  2. real capture into window A started immediately, HP released
    //     after a random delay, random stalls while it runs
    //  3. stop, drain, verify window A against golden
    sample_half = 5.0;                        // 100 MHz, one word per sample
    u_mem.chk_lo = BASE; u_mem.chk_hi = 32'h0001_FFFC;
    for (it=0; it<40; it=it+1)
    begin
        // 1. background capture, tag F, window B
        u_mem.stall_pct = 0;
        park(32'h0000_F000, 4);
        start_capture(32'h0001_8000, 32'h0001_BFFC, W16, 0, 0, 0);
        drive_random(100 + (($random(seed) & 32'h7fffffff) % 200), 1, 1,
                     32'h0000_F000, 32'h0000_F000, 32'h0000_FFFF);
        u_mem.stall_pct = 100;
        wait_core(($random(seed) & 32'h7fffffff) % 20);
        axi_write(LA_CFG, 32'h0);

        // 2. real capture, window A, started while B is still stuck
        tag = 32'h1000 * (1 + (it % 14));
        probe_q = tag;
        start_capture(BASE, BASE + 32'h7FFC, W16, 0, 0, 0);
        // New data starts arriving while the old transactions are still
        // blocked; the HP port is released at a random point meanwhile.
        gold_n = 0;
        fork
            begin
                wait_core(($random(seed) & 32'h7fffffff) % 150);
                u_mem.stall_pct = ($random(seed) & 32'h7fffffff) % 60;
            end
            begin
                drive_random(150 + (($random(seed) & 32'h7fffffff) % 300), 1, 2, tag, tag, tag | 32'h0FFF);
                drive_run(tag, 4);
            end
        join
        wait_core(20 + (($random(seed) & 32'h7fffffff) % 300));
        axi_write(LA_CFG, 32'h0);

        // 3. drain (STS.BUSY) and verify
        u_mem.stall_pct = ($random(seed) & 32'h7fffffff) % 60;
        wait_idle;
        axi_read(LA_CURRENT, cur);
        beats0 = u_mem.beat_count;
        wait_core(300);
        axi_read(LA_CURRENT, cur2);
        if (u_mem.beat_count != beats0 || cur2 !== cur)
        begin
            $display("    iter %0d: writes after BUSY=0 (%0d beats, CURRENT %08x -> %08x)",
                     it, u_mem.beat_count - beats0, cur, cur2);
            fail("BUSY cleared before the writer was idle");
        end
        u_mem.stall_pct = 0;
        words = (cur - BASE) >> 2;
        seams = 0;
        for (k=0;k<words;k=k+1)
            if (u_mem.mem[(BASE>>2)+k][15:12] != tag[15:12])
                seams = seams + 1;
        if (seams != 0)
        begin
            $display("    iter %0d: %0d of %0d words not from this capture", it, seams, words);
            fail("foreign data inside the CURRENT range");
        end
        decode(BASE, words, 16);
        i0 = 0;
        while (i0 < dec_n && dec[i0] == tag) i0 = i0 + 1;
        bad = 0;
        for (k=i0; k<dec_n; k=k+1)
            if (k-i0 < gold_n && dec[k] !== gold[k-i0]) bad = bad + 1;
        if (bad != 0)
        begin
            $display("    iter %0d: %0d samples differ", it, bad);
            fail("stored data differs from golden");
        end
        if (dec_n - i0 < gold_n - gold_last_len)
        begin
            $display("    iter %0d: %0d of %0d samples stored", it, dec_n - i0, gold_n - gold_last_len);
            fail("samples captured before the stop were not written");
        end
    end
    $display("    coverage: start mid-burst %0d, start with stale responses %0d, stop mid-burst %0d",
             cov_start_mid_burst, cov_start_stale, cov_stop_mid_burst);
    if (cov_start_stale == 0)    fail("start with outstanding responses never exercised");
    if (cov_start_mid_burst == 0) fail("start in the middle of a burst never exercised");
    if (cov_stop_mid_burst == 0) fail("stop in the middle of a burst never exercised");
    sample_half = 6.25;
    u_mem.stall_pct = 0;
    check_bus_clean;
    end_test("T14");

    //=============================================================
    begin_test("T15 sparse signal: stop right after the last edge, BUSY must cover it");
    // One or two RLE words sit in the otherwise empty buffer FIFO while
    // the writer waits for a burst to accumulate. A stop + STS read in
    // that window must still report BUSY; at BUSY=0 every word the core
    // accepted before the stop must be in memory. (Words still inside
    // the sample clock CDC at the stop are legitimately not captured.)
    sample_half = 5.0;
    u_mem.stall_pct = 0;
    hits = 0;
    for (it=0; it<40; it=it+1)
    begin
        park(32'h0000_0100, 8);
        start_capture(BASE, BASE + 32'hFFFC, W16, 0, 0, 0);
        park(32'h0000_0100, 40);
        drive_run(32'h0000_0200, 6);          // run of 0x100 ends -> 1 word
        park(32'h0000_0300, 1);               // run of 0x200 ends -> 1 word
        wait_core(it);                        // sweep the stop point
        axi_write(LA_CFG, 32'h0);
        wait_idle;
        axi_read(LA_CURRENT, cur);
        if (accepted_words > 0) hits = hits + 1;
        if (((cur - BASE) >> 2) != accepted_words)
        begin
            $display("    iter %0d: CURRENT says %0d words at BUSY=0, core accepted %0d",
                     it, (cur - BASE) >> 2, accepted_words);
            fail("BUSY=0 reported before every accepted word was written");
        end
        else if (accepted_words == 2 && u_mem.mem[(BASE>>2)+1] !== {16'd6, 16'h0200})
        begin
            $display("    iter %0d: word1 %08x", it, u_mem.mem[(BASE>>2)+1]);
            fail("last word content wrong");
        end
        u_mem.mem[(BASE>>2)+0] = 32'hDEADBEEF;
        u_mem.mem[(BASE>>2)+1] = 32'hDEADBEEF;
    end
    $display("    %0d of 40 stop points had words pending in the writer", hits);
    if (hits < 20) fail("stop window not exercised");
    sample_half = 6.25;
    check_bus_clean;
    end_test("T15");

    //=============================================================
    if (errors == 0) $display("\n=== FULL TEST PASSED ===\n");
    else             $display("\n=== FULL TEST FAILED (%0d errors) ===\n", errors);
    $finish;
end

initial
begin
    #20_000_000;
    $display("ERROR: global timeout");
    $finish;
end

endmodule
