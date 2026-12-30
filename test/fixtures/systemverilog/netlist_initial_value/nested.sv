module leaf #(parameter int W = 4) (input logic clk, output logic [W-1:0] r);
  logic [W-1:0] acc = '0;
  always_ff @(posedge clk) acc <= acc + 1'b1;
  assign r = acc;
endmodule

module once (input logic clk, output logic o);
  logic s = 1'b1;
  always_ff @(posedge clk) s <= ~s;
  assign o = s;
endmodule

module top (input logic clk, output logic [3:0] a, output logic [3:0] b,
            output logic [7:0] c, output logic o);
  leaf u_a (.clk, .r(a));
  leaf u_b (.clk, .r(b));
  leaf #(.W(8)) u_c (.clk, .r(c));
  once u_once (.clk, .o);
endmodule
