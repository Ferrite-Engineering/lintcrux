// #60: a flop no clock reaches, a clock with no constraint, a BUFGMUX with
// an unconstrained input, a fabric clock mux, against i60_clocks.sdc.
module i60_clocks (
    input  logic       clk_a,
    input  logic       clk_b,
    input  logic       clk_c,
    input  logic       mii_clk,
    input  logic       sel,
    input  logic [5:0] d,
    output logic [5:0] q
);
  // k1: a flop whose clock is undriven: no clock reaches it
  logic nclk;
  always_ff @(posedge nclk) q[0] <= d[0];

  // k2: a flop on clk_c, which the SDC does not declare
  always_ff @(posedge clk_c) q[1] <= d[1];

  // k3: a BUFGMUX between clk_a and mii_clk; mii_clk has no SDC clock
  logic gmux;
  BUFGMUX u_bufgmux (.O(gmux), .I0(clk_a), .I1(mii_clk), .S(sel));
  always_ff @(posedge gmux) q[2] <= d[2];

  // k4: a clock mux in fabric between two declared clocks, with no clock
  // group, generated clocks or exclusivity for its output
  logic cmux;
  assign cmux = sel ? clk_a : clk_b;
  always_ff @(posedge cmux) q[3] <= d[3];

  // k6: control, flops on declared clocks: silent
  always_ff @(posedge clk_a) q[4] <= d[4];
  always_ff @(posedge clk_b) q[5] <= d[5];
endmodule
