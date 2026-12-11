//-----------------------------------------------------------------
// Self-checking testbench for logic_analyzer_axi
//
// - configures the core through the AXI4-Lite register port
// - drives a known pattern on probe_i in the sample clock domain
// - lets the core write RLE compressed samples into an AXI4 slave
//   memory model (stand-in for the PS S_AXI_HP / DDR path)
// - decodes what landed in memory and compares it against the
//   golden list of (value, run length) pairs applied to the probes
//-----------------------------------------------------------------
`timescale 1ns/1ps

module tb_logic_analyzer_axi;

localparam CLK_PERIOD    = 10;   // 100 MHz core / AXI clock
localparam SAMPLE_PERIOD = 10;   // 100 MHz sample clock

// Register map
localparam LA_BUFFER_CFG         = 12'h00;
localparam LA_BUFFER_STS         = 12'h04;
localparam LA_BUFFER_BASE        = 12'h08;
localparam LA_BUFFER_END         = 12'h0c;
localparam LA_BUFFER_CURRENT     = 12'h10;
localparam LA_BUFFER_SAMPLES     = 12'h14;
localparam LA_BUFFER_TRIG_ENABLE = 12'h18;
localparam LA_BUFFER_TRIG_SENSE  = 12'h1c;
localparam LA_BUFFER_TRIG_LEVEL  = 12'h20;

localparam MEM_BASE = 32'h0000_1000;
localparam MEM_END  = 32'h0000_2FFC;   // Last word of the buffer

reg clk_q;
reg sample_clk_q;
reg resetn_q;

initial clk_q = 1'b0;
always #(CLK_PERIOD/2) clk_q = ~clk_q;

initial sample_clk_q = 1'b0;
always #(SAMPLE_PERIOD/2) sample_clk_q = ~sample_clk_q;

//-----------------------------------------------------------------
// DUT interface
//-----------------------------------------------------------------
reg  [31:0] probe_q;

reg  [11:0] s_awaddr_q;
reg         s_awvalid_q;
wire        s_awready_w;
reg  [31:0] s_wdata_q;
reg         s_wvalid_q;
wire        s_wready_w;
wire [ 1:0] s_bresp_w;
wire        s_bvalid_w;
reg         s_bready_q;
reg  [11:0] s_araddr_q;
reg         s_arvalid_q;
wire        s_arready_w;
wire [31:0] s_rdata_w;
wire [ 1:0] s_rresp_w;
wire        s_rvalid_w;
reg         s_rready_q;

wire [ 3:0] m_awid_w;
wire [31:0] m_awaddr_w;
wire [ 7:0] m_awlen_w;
wire [ 2:0] m_awsize_w;
wire [ 1:0] m_awburst_w;
wire        m_awlock_w;
wire [ 3:0] m_awcache_w;
wire [ 2:0] m_awprot_w;
wire [ 3:0] m_awqos_w;
wire        m_awvalid_w;
wire        m_awready_w;
wire [31:0] m_wdata_w;
wire [ 3:0] m_wstrb_w;
wire        m_wlast_w;
wire        m_wvalid_w;
wire        m_wready_w;
wire [ 3:0] m_bid_w;
wire [ 1:0] m_bresp_w;
wire        m_bvalid_w;
wire        m_bready_w;
wire [ 3:0] m_arid_w;
wire [31:0] m_araddr_w;
wire [ 7:0] m_arlen_w;
wire [ 2:0] m_arsize_w;
wire [ 1:0] m_arburst_w;
wire        m_arlock_w;
wire [ 3:0] m_arcache_w;
wire [ 2:0] m_arprot_w;
wire [ 3:0] m_arqos_w;
wire        m_arvalid_w;
wire        m_arready_w;
wire [ 3:0] m_rid_w;
wire [31:0] m_rdata_w;
wire [ 1:0] m_rresp_w;
wire        m_rlast_w;
wire        m_rvalid_w;
wire        m_rready_w;

wire        status_enabled_w;
wire        status_triggered_w;
wire        status_overflow_w;

logic_analyzer_axi
#(
     .NUM_CHANNELS(32)
    ,.AXI_ID(0)
    ,.EXT_CLK_SUPPORT(0)
)
u_dut
(
     .s_axi_aclk(clk_q)
    ,.s_axi_aresetn(resetn_q)
    ,.sample_clk_i(sample_clk_q)
    ,.ext_clk_i(1'b0)
    ,.probe_i(probe_q)

    ,.s_axi_awaddr(s_awaddr_q)
    ,.s_axi_awprot(3'b0)
    ,.s_axi_awvalid(s_awvalid_q)
    ,.s_axi_awready(s_awready_w)
    ,.s_axi_wdata(s_wdata_q)
    ,.s_axi_wstrb(4'hF)
    ,.s_axi_wvalid(s_wvalid_q)
    ,.s_axi_wready(s_wready_w)
    ,.s_axi_bresp(s_bresp_w)
    ,.s_axi_bvalid(s_bvalid_w)
    ,.s_axi_bready(s_bready_q)
    ,.s_axi_araddr(s_araddr_q)
    ,.s_axi_arprot(3'b0)
    ,.s_axi_arvalid(s_arvalid_q)
    ,.s_axi_arready(s_arready_w)
    ,.s_axi_rdata(s_rdata_w)
    ,.s_axi_rresp(s_rresp_w)
    ,.s_axi_rvalid(s_rvalid_w)
    ,.s_axi_rready(s_rready_q)

    ,.m_axi_awid(m_awid_w)
    ,.m_axi_awaddr(m_awaddr_w)
    ,.m_axi_awlen(m_awlen_w)
    ,.m_axi_awsize(m_awsize_w)
    ,.m_axi_awburst(m_awburst_w)
    ,.m_axi_awlock(m_awlock_w)
    ,.m_axi_awcache(m_awcache_w)
    ,.m_axi_awprot(m_awprot_w)
    ,.m_axi_awqos(m_awqos_w)
    ,.m_axi_awvalid(m_awvalid_w)
    ,.m_axi_awready(m_awready_w)
    ,.m_axi_wdata(m_wdata_w)
    ,.m_axi_wstrb(m_wstrb_w)
    ,.m_axi_wlast(m_wlast_w)
    ,.m_axi_wvalid(m_wvalid_w)
    ,.m_axi_wready(m_wready_w)
    ,.m_axi_bid(m_bid_w)
    ,.m_axi_bresp(m_bresp_w)
    ,.m_axi_bvalid(m_bvalid_w)
    ,.m_axi_bready(m_bready_w)
    ,.m_axi_arid(m_arid_w)
    ,.m_axi_araddr(m_araddr_w)
    ,.m_axi_arlen(m_arlen_w)
    ,.m_axi_arsize(m_arsize_w)
    ,.m_axi_arburst(m_arburst_w)
    ,.m_axi_arlock(m_arlock_w)
    ,.m_axi_arcache(m_arcache_w)
    ,.m_axi_arprot(m_arprot_w)
    ,.m_axi_arqos(m_arqos_w)
    ,.m_axi_arvalid(m_arvalid_w)
    ,.m_axi_arready(m_arready_w)
    ,.m_axi_rid(m_rid_w)
    ,.m_axi_rdata(m_rdata_w)
    ,.m_axi_rresp(m_rresp_w)
    ,.m_axi_rlast(m_rlast_w)
    ,.m_axi_rvalid(m_rvalid_w)
    ,.m_axi_rready(m_rready_w)

    ,.status_enabled_o(status_enabled_w)
    ,.status_triggered_o(status_triggered_w)
    ,.status_overflow_o(status_overflow_w)
    ,.cfg_clk_src_ext_o()
);

axi4_slave_mem
#(
     .ADDR_BITS(16)
    ,.BASE(32'h0)
)
u_mem
(
     .clk_i(clk_q)
    ,.rst_i(~resetn_q)

    ,.awid_i(m_awid_w)
    ,.awaddr_i(m_awaddr_w)
    ,.awlen_i(m_awlen_w)
    ,.awsize_i(m_awsize_w)
    ,.awburst_i(m_awburst_w)
    ,.awvalid_i(m_awvalid_w)
    ,.awready_o(m_awready_w)
    ,.wdata_i(m_wdata_w)
    ,.wstrb_i(m_wstrb_w)
    ,.wlast_i(m_wlast_w)
    ,.wvalid_i(m_wvalid_w)
    ,.wready_o(m_wready_w)
    ,.bid_o(m_bid_w)
    ,.bresp_o(m_bresp_w)
    ,.bvalid_o(m_bvalid_w)
    ,.bready_i(m_bready_w)

    ,.arid_i(m_arid_w)
    ,.araddr_i(m_araddr_w)
    ,.arlen_i(m_arlen_w)
    ,.arsize_i(m_arsize_w)
    ,.arburst_i(m_arburst_w)
    ,.arvalid_i(m_arvalid_w)
    ,.arready_o(m_arready_w)
    ,.rid_o(m_rid_w)
    ,.rdata_o(m_rdata_w)
    ,.rresp_o(m_rresp_w)
    ,.rlast_o(m_rlast_w)
    ,.rvalid_o(m_rvalid_w)
    ,.rready_i(m_rready_w)
);

//-----------------------------------------------------------------
// AXI4-Lite bus functional model
//-----------------------------------------------------------------
task axi_write;
    input [11:0] addr;
    input [31:0] data;
begin
    @(posedge clk_q);
    s_awaddr_q  <= addr;
    s_awvalid_q <= 1'b1;
    s_wdata_q   <= data;
    s_wvalid_q  <= 1'b1;
    s_bready_q  <= 1'b1;

    // Wait for both address and data to be accepted
    fork
        begin : aw
            while (!(s_awvalid_q && s_awready_w)) @(posedge clk_q);
            @(posedge clk_q);
            s_awvalid_q <= 1'b0;
        end
        begin : w
            while (!(s_wvalid_q && s_wready_w)) @(posedge clk_q);
            @(posedge clk_q);
            s_wvalid_q <= 1'b0;
        end
    join

    while (!s_bvalid_w) @(posedge clk_q);
    @(posedge clk_q);
    s_bready_q <= 1'b0;
    if (s_bresp_w != 2'b00)
    begin
        $display("ERROR: write response %b at 0x%03x", s_bresp_w, addr);
        errors = errors + 1;
    end
end
endtask

// Write with the data channel presented several cycles BEFORE the
// address channel - legal AXI ordering that the original gateware
// mishandled (it sampled cfg_wdata_i at write_en time).
task axi_write_data_first;
    input [11:0] addr;
    input [31:0] data;
begin
    @(posedge clk_q);
    s_wdata_q   <= data;
    s_wvalid_q  <= 1'b1;
    s_bready_q  <= 1'b1;
    while (!(s_wvalid_q && s_wready_w)) @(posedge clk_q);
    @(posedge clk_q);
    s_wvalid_q  <= 1'b0;
    s_wdata_q   <= 32'hBADC0FFE;   // Data is gone from the bus
    repeat (4) @(posedge clk_q);

    s_awaddr_q  <= addr;
    s_awvalid_q <= 1'b1;
    while (!(s_awvalid_q && s_awready_w)) @(posedge clk_q);
    @(posedge clk_q);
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
    s_araddr_q  <= addr;
    s_arvalid_q <= 1'b1;
    s_rready_q  <= 1'b1;
    while (!(s_arvalid_q && s_arready_w)) @(posedge clk_q);
    @(posedge clk_q);
    s_arvalid_q <= 1'b0;
    while (!s_rvalid_w) @(posedge clk_q);
    data = s_rdata_w;
    @(posedge clk_q);
    s_rready_q <= 1'b0;
    if (s_rresp_w != 2'b00)
    begin
        $display("ERROR: read response %b at 0x%03x", s_rresp_w, addr);
        errors = errors + 1;
    end
end
endtask

//-----------------------------------------------------------------
// Golden pattern generator (sample clock domain)
//-----------------------------------------------------------------
localparam MAX_RUNS = 512;

reg [15:0] gold_value [0:MAX_RUNS-1];
reg [15:0] gold_count [0:MAX_RUNS-1];
integer    gold_runs;
integer    gold_enable;
integer    errors;

integer    seed;

task drive_runs;
    input integer count;
    integer i;
    integer j;
    integer len;
    reg [15:0] val;
begin
    for (i=0;i<count;i=i+1)
    begin
        // Pseudo random value and run length (1..8 samples)
        val = $random(seed);
        len = ($random(seed) % 8);
        if (len < 0) len = -len;
        len = len + 1;

        gold_value[gold_runs] = val;
        gold_count[gold_runs] = len[15:0];
        gold_runs = gold_runs + 1;

        for (j=0;j<len;j=j+1)
        begin
            @(posedge sample_clk_q);
            probe_q <= {16'h0000, val};
        end
    end
end
endtask

//-----------------------------------------------------------------
// Test
//-----------------------------------------------------------------
integer    idx;
integer    words;
reg [31:0] rdata;
reg [31:0] value;
reg [31:0] mem_word;
integer    mismatches;
integer    first_run;
integer    decoded_runs;

initial
begin
    $dumpfile("tb.vcd");
    $dumpvars(0, tb_logic_analyzer_axi);

    errors       = 0;
    mismatches   = 0;
    gold_runs    = 0;
    seed         = 32'h1234_5678;
    probe_q      = 32'h0;
    s_awaddr_q   = 12'b0;
    s_awvalid_q  = 1'b0;
    s_wdata_q    = 32'b0;
    s_wvalid_q   = 1'b0;
    s_bready_q   = 1'b0;
    s_araddr_q   = 12'b0;
    s_arvalid_q  = 1'b0;
    s_rready_q   = 1'b0;
    resetn_q     = 1'b0;

    repeat (20) @(posedge clk_q);
    resetn_q = 1'b1;
    repeat (20) @(posedge clk_q);

    //-------------------------------------------------------------
    // 1. Register read/write sanity
    //-------------------------------------------------------------
    axi_write(LA_BUFFER_BASE, MEM_BASE);
    axi_write(LA_BUFFER_END,  MEM_END);
    axi_read (LA_BUFFER_BASE, rdata);
    if (rdata !== MEM_BASE)
    begin
        $display("ERROR: BASE readback 0x%08x != 0x%08x", rdata, MEM_BASE);
        errors = errors + 1;
    end
    axi_read (LA_BUFFER_END, rdata);
    if (rdata !== MEM_END)
    begin
        $display("ERROR: END readback 0x%08x != 0x%08x", rdata, MEM_END);
        errors = errors + 1;
    end
    // Write data channel ahead of the address channel
    axi_write_data_first(LA_BUFFER_TRIG_ENABLE, 32'h1234_ABCD);
    axi_read(LA_BUFFER_TRIG_ENABLE, rdata);
    if (rdata !== 32'h1234_ABCD)
    begin
        $display("ERROR: W-before-AW write gave 0x%08x, expected 0x1234ABCD", rdata);
        errors = errors + 1;
    end
    else
        $display("INFO: W-before-AW ordering OK");

    axi_read (LA_BUFFER_STS, rdata);
    if (rdata[29:24] !== 6'd32)
    begin
        $display("ERROR: STS.NUM_CHANNELS = %0d, expected 32", rdata[29:24]);
        errors = errors + 1;
    end
    $display("INFO: register access OK (STS = 0x%08x)", rdata);

    //-------------------------------------------------------------
    // 2. Configure: 16-bit width, no clock divide, no triggers
    //-------------------------------------------------------------
    axi_write(LA_BUFFER_CFG, 32'h0);                 // Stop
    axi_write(LA_BUFFER_CFG, 32'h0);                 // width=0 (16b), div=0
    axi_write(LA_BUFFER_TRIG_ENABLE, 32'h0);
    axi_write(LA_BUFFER_TRIG_SENSE,  32'h0);
    axi_write(LA_BUFFER_TRIG_LEVEL,  32'h0);

    // Park the probes on a known value before enabling
    probe_q = 32'h0000_AAAA;
    repeat (10) @(posedge sample_clk_q);

    //-------------------------------------------------------------
    // 3. Start capture and drive the pattern
    //-------------------------------------------------------------
    axi_write(LA_BUFFER_CFG, 32'h1);                 // ENABLED
    repeat (10) @(posedge clk_q);

    drive_runs(64);

    // Flush the last run by changing the value, then let the pipeline
    // and the AXI writes drain.
    probe_q <= 32'h0000_5555;
    repeat (50) @(posedge sample_clk_q);
    repeat (300) @(posedge clk_q);

    // Snapshot how much was captured by the golden pattern phase
    axi_read(LA_BUFFER_CURRENT, rdata);
    words = (rdata - MEM_BASE) >> 2;

    // Phase 2: toggle on every sample clock. This produces one RLE word
    // per sample and forces the memory writer into 8-beat burst mode.
    for (idx=0; idx<600; idx=idx+1)
    begin
        @(posedge sample_clk_q);
        probe_q <= {16'h0, idx[15:0]};
    end
    repeat (500) @(posedge clk_q);

    //-------------------------------------------------------------
    // 4. Stop and read status
    //-------------------------------------------------------------
    axi_read(LA_BUFFER_SAMPLES, rdata);
    $display("INFO: LA_BUFFER_SAMPLES = %0d", rdata);

    axi_read(LA_BUFFER_CURRENT, rdata);
    $display("INFO: LA_BUFFER_CURRENT = 0x%08x (%0d words total, %0d from phase 1)",
             rdata, (rdata - MEM_BASE) >> 2, words);

    axi_read(LA_BUFFER_STS, rdata);
    if (rdata[2])
    begin
        $display("ERROR: STS.DATA_LOSS set - capture FIFO overflowed");
        errors = errors + 1;
    end
    if (!rdata[0])
    begin
        $display("ERROR: STS.TRIG not set - nothing was captured");
        errors = errors + 1;
    end

    axi_write(LA_BUFFER_CFG, 32'h0);                 // Stop

    //-------------------------------------------------------------
    // 5. Decode the RLE stream from memory and compare
    //-------------------------------------------------------------
    if (words < 10)
    begin
        $display("ERROR: only %0d words captured", words);
        errors = errors + 1;
    end

    // The very first recorded run starts before the pattern (parked
    // value 0xAAAA), so line up on the first golden run.
    first_run    = -1;
    decoded_runs = 0;

    for (idx=0; idx<words; idx=idx+1)
    begin
        mem_word = u_mem.mem[(MEM_BASE >> 2) + idx];
        value    = mem_word[15:0];

        if (first_run < 0)
        begin
            if (value === gold_value[0][15:0])
                first_run = idx;
        end

        if (first_run >= 0 && (idx - first_run) < (gold_runs-1))
        begin
            decoded_runs = decoded_runs + 1;
            if (mem_word[15:0] !== gold_value[idx-first_run][15:0])
            begin
                $display("ERROR: run %0d value 0x%04x != golden 0x%04x",
                         idx-first_run, mem_word[15:0], gold_value[idx-first_run]);
                mismatches = mismatches + 1;
            end
            else if (mem_word[31:16] !== gold_count[idx-first_run])
            begin
                $display("ERROR: run %0d (value 0x%04x) count %0d != golden %0d",
                         idx-first_run, mem_word[15:0],
                         mem_word[31:16], gold_count[idx-first_run]);
                mismatches = mismatches + 1;
            end
        end
    end

    if (first_run < 0)
    begin
        $display("ERROR: could not align capture with golden pattern");
        errors = errors + 1;
    end
    else
        $display("INFO: aligned at word %0d, checked %0d RLE runs",
                 first_run, decoded_runs);

    if (decoded_runs < 32)
    begin
        $display("ERROR: only %0d runs checked, expected >= 32", decoded_runs);
        errors = errors + 1;
    end

    errors = errors + mismatches;

    //-------------------------------------------------------------
    // 6. AXI protocol observations
    //-------------------------------------------------------------
    $display("INFO: AXI writes: %0d beats, %0d bursts, %0d singles",
             u_mem.beat_count, u_mem.burst_count, u_mem.single_count);
    if (u_mem.proto_errors != 0)
    begin
        $display("ERROR: %0d AXI protocol violations observed", u_mem.proto_errors);
        errors = errors + u_mem.proto_errors;
    end
    if (u_mem.burst_count == 0)
    begin
        $display("ERROR: no 8-beat bursts were issued");
        errors = errors + 1;
    end

    //-------------------------------------------------------------
    if (errors == 0)
        $display("\n=== TEST PASSED ===\n");
    else
        $display("\n=== TEST FAILED (%0d errors) ===\n", errors);

    $finish;
end

initial
begin
    #2_000_000;
    $display("ERROR: timeout");
    $finish;
end

endmodule
