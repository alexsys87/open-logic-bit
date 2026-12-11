//-----------------------------------------------------------------
// open-logic-bit / Zynq-7010 port
//
// Reset synchroniser: asynchronous assert, synchronous de-assert.
// Used to bring the (PS derived) reset into the sample clock domain.
//
// License: Apache 2.0
//-----------------------------------------------------------------
module la_rst_sync
(
     input   clk_i
    ,input   rst_i      // Asynchronous, active high
    ,output  rst_o      // Active high, de-asserted synchronously to clk_i
);

(* ASYNC_REG = "TRUE" *) reg rst_ms_q;
(* ASYNC_REG = "TRUE" *) reg rst_q;

always @ (posedge clk_i or posedge rst_i)
if (rst_i)
begin
    rst_ms_q <= 1'b1;
    rst_q    <= 1'b1;
end
else
begin
    rst_ms_q <= 1'b0;
    rst_q    <= rst_ms_q;
end

assign rst_o = rst_q;

endmodule
