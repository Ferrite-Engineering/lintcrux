// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Clock and reset cases for the checkrtl engine's parser tests. Each block
// is one case; the comment says what a structural CDC/RDC check should say.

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

module clocks_mix (
    input  wire       clk_a,
    input  wire       clk_b,
    input  wire       rst_n,
    input  wire [7:0] din,
    input  wire       go,
    output reg  [7:0] captured,
    output reg        mixed,
    output reg        both,
    output wire       twice,
    output reg  [7:0] held_b
);
  // Launching registers in clk_a.
  reg [7:0] data_a;
  reg       req_a;
  reg       fa;
  reg       fb;
  always @(posedge clk_a or negedge rst_n) begin
    if (!rst_n) begin
      data_a <= 8'd0;
      req_a  <= 1'b0;
      fa     <= 1'b0;
      fb     <= 1'b0;
    end else begin
      data_a <= din;
      req_a  <= go;
      fa     <= go;
      fb     <= ~go;
    end
  end

  // Case 1: `data_a` captured in clk_b under a synchronized enable
  // (checkrtl kind `qualified`, shown only with -all).
  wire req_b;
  sync2 u_req (.clk(clk_b), .d(req_a), .q(req_b));
  always @(posedge clk_b) if (req_b) captured <= data_a;

  // Case 2: logic between the source flop and the capture (kind `logic`).
  always @(posedge clk_b) mixed <= fa ^ fb;

  // Case 3: two flags synchronized apart, then combined (rule `reconv`).
  wire fa_b;
  wire fb_b;
  sync2 u_fa (.clk(clk_b), .d(fa), .q(fa_b));
  sync2 u_fb (.clk(clk_b), .d(fb), .q(fb_b));
  always @(posedge clk_b) both <= fa_b & fb_b;

  // Case 4: one flag synchronized twice into clk_b (rule `cdcdup`).
  wire go_b1;
  wire go_b2;
  sync2 u_go1 (.clk(clk_b), .d(req_a), .q(go_b1));
  sync2 u_go2 (.clk(clk_b), .d(req_a), .q(go_b2));
  assign twice = go_b1 | go_b2;

  // Case 5: an asynchronous reset computed from two register outputs
  // (rule `rstglitch`, kind `computed`).
  wire   glitchy_n = ~(fa & fb);
  reg    held;
  always @(posedge clk_a or negedge glitchy_n)
    if (!glitchy_n) held <= 1'b0;
    else held <= din[0];

  // Case 6: data held while its request crosses, captured under the
  // synchronized request (checkrtl kind `qualified`, hidden without -all).
  reg [7:0] data_h;
  reg       req_h;
  always @(posedge clk_a) begin
    if (go && !req_h) data_h <= din;
    req_h <= go;
  end
  wire req_hb;
  sync2 u_req_h (.clk(clk_b), .d(req_h), .q(req_hb));
  always @(posedge clk_b) if (req_hb) held_b <= data_h;
endmodule
