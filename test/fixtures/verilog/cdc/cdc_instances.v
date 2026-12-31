// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Crossings captured by a register inside an instance, for the merge of the
// CDC engine's and the checkrtl engine's findings. Each top module is one
// case; its comment says what the RTL does. Read each with its own top.

// A two-flop synchronizer: `s1` captures `d`, `q` is the second stage.
module sync2 (
    input  wire clk,
    input  wire d,
    output reg  q
);
  reg s1;
  always @(posedge clk) begin
    s1 <= d;
    q  <= s1;
  end
endmodule

// The same synchronizer, `W` bits wide.
module syncw #(
    parameter W = 1
) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output reg  [W-1:0] q
);
  reg [W-1:0] s1;
  always @(posedge clk) begin
    s1 <= d;
    q  <= s1;
  end
endmodule

// Case 1: `fa & go`, the clk_a register `fa` gated by the input `go`, enters
// the synchronizer u_go1 in clk_b. The gate can glitch, and `u_go1.s1`
// (register `s1` of module sync2) can capture the glitch: one crossing, from
// `fa`, with logic before its synchronizer, captured in sync2's `s1`.
module inst_once (
    input  wire clk_a,
    input  wire clk_b,
    input  wire go,
    output wire go_b
);
  reg fa;
  reg fb;
  always @(posedge clk_a) begin
    fa <= go;
    fb <= ~go;
  end
  sync2 u_go1 (.clk(clk_b), .d(fa & go), .q(go_b));
endmodule

// Case 2: the same through two instances of sync2, from `fa` into u_x and
// from `fb` into u_y. Two crossings, one per instance, both captured in
// register `s1` of module sync2.
module inst_twice (
    input  wire clk_a,
    input  wire clk_b,
    input  wire go,
    output wire go_x,
    output wire go_y
);
  reg fa;
  reg fb;
  always @(posedge clk_a) begin
    fa <= go;
    fb <= ~go;
  end
  sync2 u_x (.clk(clk_b), .d(fa & go), .q(go_x));
  sync2 u_y (.clk(clk_b), .d(fb & go), .q(go_y));
endmodule

// Case 3: the same through syncw with W overridden to 2, so the module that
// captures the crossing is a parameterised copy of syncw. Bit 0 enters as
// `fa & go` and bit 1 as `fb & go`: logic before the synchronizer on both.
module inst_param (
    input  wire       clk_a,
    input  wire       clk_b,
    input  wire       go,
    output wire [1:0] go_w
);
  reg fa;
  reg fb;
  always @(posedge clk_a) begin
    fa <= go;
    fb <= ~go;
  end
  syncw #(.W(2)) u_w (.clk(clk_b), .d({fb & go, fa & go}), .q(go_w));
endmodule
