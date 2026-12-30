// One combinational loop and one latch, for the Yosys check corpus.
module loop_and_latch (
  input  wire a,
  input  wire b,
  input  wire en,
  input  wire d,
  output wire y,
  output reg  q
);
  wire n1;
  wire n2;
  assign n1 = a & n2;
  assign n2 = b | n1;
  assign y = n2;
  always @* begin
    if (en) q = d;
  end
endmodule
