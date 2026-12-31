// #60: clocks gated in logic, whose enable passes through a multiplexer,
// beside a multiplexer in logic between a clock and a divided clock.
// Checked with clk_a declared.
module gated_clocks (
    input  logic       clk_a,
    input  logic       mode,
    input  logic       en_b,
    input  logic       en_c,
    input  logic       sel,
    input  logic       d_en,
    input  logic [3:0] d,
    output logic [3:0] q
);
  logic en_a;
  always_ff @(posedge clk_a) en_a <= d_en;

  // g1: clk_a gated by an enable a multiplexer selects; the multiplexer
  // selects enables, not clocks (silent)
  logic gclk1;
  assign gclk1 = clk_a & (mode ? en_a : en_b);
  always_ff @(posedge gclk1) q[0] <= d[0];

  // g2: the same enable written as an if/else (silent)
  logic en2, gclk2;
  always_comb begin
    if (mode) en2 = en_a;
    else en2 = en_b;
  end
  assign gclk2 = clk_a & en2;
  always_ff @(posedge gclk2) q[1] <= d[1];

  // g3: a clock gate written as a multiplexer with a constant (silent)
  logic gclk3;
  assign gclk3 = en_c ? clk_a : 1'b0;
  always_ff @(posedge gclk3) q[2] <= d[2];

  // g4: a multiplexer in logic between clk_a and clk_a divided by a register
  // (reported as a multiplexer)
  logic div, dmux;
  always_ff @(posedge clk_a) div <= ~div;
  assign dmux = sel ? clk_a : div;
  always_ff @(posedge dmux) q[3] <= d[3];
endmodule
