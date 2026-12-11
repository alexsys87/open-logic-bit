`timescale 1ns/1ps
module tb_probe;
  reg  [0:0]  p1;   wire [31:0] o1;
  reg  [7:0]  p8;   wire [31:0] o8;
  reg  [15:0] p16;  wire [31:0] o16;
  reg  [23:0] p24;  wire [31:0] o24;
  reg  [31:0] p32;  wire [31:0] o32;
  integer errors = 0;

  la_probe_adapter #(.NUM_PROBES(1))  u1  (.probes_i(p1),  .probe_o(o1));
  la_probe_adapter #(.NUM_PROBES(8))  u8  (.probes_i(p8),  .probe_o(o8));
  la_probe_adapter #(.NUM_PROBES(16)) u16 (.probes_i(p16), .probe_o(o16));
  la_probe_adapter #(.NUM_PROBES(24)) u24 (.probes_i(p24), .probe_o(o24));
  la_probe_adapter #(.NUM_PROBES(32)) u32 (.probes_i(p32), .probe_o(o32));

  task chk; input [31:0] got; input [31:0] exp; input [127:0] name;
  begin
    if (got !== exp) begin
      $display("ERROR %0s: got 0x%08x expected 0x%08x", name, got, exp);
      errors = errors + 1;
    end
  end
  endtask

  initial begin
    p1 = 1'b1; p8 = 8'hA5; p16 = 16'hBEEF; p24 = 24'hC0FFEE; p32 = 32'hDEADBEEF;
    #1;
    chk(o1,  32'h00000001, "n1");
    chk(o8,  32'h000000A5, "n8");
    chk(o16, 32'h0000BEEF, "n16");
    chk(o24, 32'h00C0FFEE, "n24");
    chk(o32, 32'hDEADBEEF, "n32");
    p1 = 1'b0; p8 = 8'hFF; p16 = 16'hFFFF; p24 = 24'hFFFFFF;
    #1;
    chk(o1,  32'h00000000, "n1 zero");
    chk(o8,  32'h000000FF, "n8 ones");
    chk(o16, 32'h0000FFFF, "n16 ones");
    chk(o24, 32'h00FFFFFF, "n24 ones");
    if (errors == 0) $display("=== PROBE ADAPTER TEST PASSED ===");
    else             $display("=== PROBE ADAPTER TEST FAILED (%0d) ===", errors);
    $finish;
  end
endmodule
