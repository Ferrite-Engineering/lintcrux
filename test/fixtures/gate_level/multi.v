// Two INV outputs on one wire, for the yosys engine's cache key test: with
// cells_bad.lib (whose INV Y is an input) Yosys sees no driver at all; with
// INV Y an output it sees two. Not a real design.
module top (input a, input b, output y);
  wire w_multi;
  INV u_m1 (.A(a), .Y(w_multi));
  INV u_m2 (.A(b), .Y(w_multi));
  INV u_use (.A(w_multi), .Y(y));
endmodule
