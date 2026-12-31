// A synchronous clear is a reset only when a reset-named net drives it.
module sync_clear (
    input  logic       clk,
    input  logic       rst,
    input  logic       clr,
    input  logic       go_in,
    input  logic [3:0] a,
    input  logic [3:0] b,
    output logic [3:0] y_rst,
    output logic [3:0] y_clr,
    output logic [3:0] m0
);
  // go_r: cleared by rst, a reset. Selects a mux: silent.
  logic go_r;
  always_ff @(posedge clk) if (rst) go_r <= 1'b0; else go_r <= go_in;
  assign y_rst = go_r ? a : b;

  // go_c: cleared by clr, not a reset. Selects a mux: reported.
  logic go_c;
  always_ff @(posedge clk) if (clr) go_c <= 1'b0; else go_c <= go_in;
  assign y_clr = go_c ? a : b;

  // A declaration initializer is not a reset: init_q is a memory's write
  // enable and is reported.
  logic init_q = 1'b0;
  logic [3:0] mem [0:3];
  always_ff @(posedge clk) init_q <= go_in;
  always_ff @(posedge clk) if (init_q) mem[a[1:0]] <= b;
  assign m0 = mem[0];
endmodule
