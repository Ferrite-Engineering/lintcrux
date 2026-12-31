// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Two clock domains: `a_q` crosses into clk_b through one flop only.
// The checkrtl engine's probe design has this shape.
module cdc_two_flop (
    input  wire clk_a,
    input  wire clk_b,
    input  wire d,
    output reg  q
);
  reg a_q;
  always @(posedge clk_a) a_q <= d;
  always @(posedge clk_b) q <= a_q;
endmodule
