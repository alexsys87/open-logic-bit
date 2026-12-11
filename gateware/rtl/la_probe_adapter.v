//-----------------------------------------------------------------
//                         open-logic-bit
//                      Zynq-7000 (PL) port
//
//  License: Apache 2.0
//-----------------------------------------------------------------
//  la_probe_adapter
//
//  Width adapter between the physical probe pins and the fixed 32-bit
//  input of logic_analyzer_axi.
//
//  Purpose: in a block design the probe port of the capture core is
//  always 32 bits wide. Making it external directly creates 32 top
//  level pins, and every one of them has to be placed and constrained
//  even if the board only brings out 8 or 16 probes. This block sits
//  in between: it exposes exactly NUM_PROBES pins to the outside and
//  zero fills the remaining channels internally.
//
//      probes_i[NUM_PROBES-1:0]  ->  external port (make external)
//      probe_o[31:0]             ->  la/probe_i
//
//  Channel mapping is one to one and starts at channel 0:
//      probes_i[0] -> channel 0, probes_i[1] -> channel 1, ...
//      channels NUM_PROBES..31 read as constant 0
//
//  Note that this is purely about pin count. The number of channels
//  the capture engine records is chosen at runtime through
//  LA_BUFFER_CFG.WIDTH (16 / 24 / 32), and the number libsigrok shows
//  comes from the NUM_CHANNELS parameter of logic_analyzer_axi. Keep
//  all three consistent:
//
//      NUM_PROBES (pins)  <=  NUM_CHANNELS (reported)  <=  WIDTH (runtime)
//-----------------------------------------------------------------
module la_probe_adapter
#(
     parameter integer NUM_PROBES = 16   // 1 .. 32
)
(
     input  wire [NUM_PROBES-1:0]  probes_i
    ,output wire [31:0]            probe_o
);

//-----------------------------------------------------------------
// Parameter check
//
// An out of range value leaves an unresolvable module reference, so
// elaboration stops with the offending name in the message rather
// than silently truncating the probe bus.
//-----------------------------------------------------------------
generate
if ((NUM_PROBES < 1) || (NUM_PROBES > 32))
begin : g_bad_param
    ERROR_NUM_PROBES_must_be_between_1_and_32 u_err ();
end
endgenerate

//-----------------------------------------------------------------
// Zero extend to the 32-bit core input
//-----------------------------------------------------------------
generate
if (NUM_PROBES == 32)
begin : g_full
    assign probe_o = probes_i;
end
else
begin : g_pad
    assign probe_o = {{(32-NUM_PROBES){1'b0}}, probes_i};
end
endgenerate

endmodule
