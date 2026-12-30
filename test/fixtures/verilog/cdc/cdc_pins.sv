// #62: a crossing into each flop pin, logic mixing domains before a flop,
// logic before a synchronizer, and synchronizers with and without ASYNC_REG.
module cdc_pins (
    input  logic       clk_a,
    input  logic       clk_b,
    input  logic       clk_c,
    input  logic       rst_b_n,
    input  logic       en_b,
    input  logic       x,
    input  logic [7:0] d,
    input  logic       dc,
    output logic [8:0] q
);
  logic [7:0] a;                       // sources in clk_a
  always_ff @(posedge clk_a) a <= d;
  logic cq;                            // source in clk_c
  always_ff @(posedge clk_c) cq <= dc;
  logic bq;                            // a clk_b flop
  always_ff @(posedge clk_b) bq <= x;

  // p1: crossing on D, nothing else
  logic r1;
  always_ff @(posedge clk_b) r1 <= a[0];

  // p2: crossing on the enable of a flop with an async reset
  logic r2;
  always_ff @(posedge clk_b or negedge rst_b_n)
    if (!rst_b_n) r2 <= 1'b0; else if (a[1]) r2 <= x;

  // p3: crossing on the sync reset of a flop with an enable of its own clock
  logic r3;
  always_ff @(posedge clk_b)
    if (a[2]) r3 <= 1'b0; else if (en_b) r3 <= x;

  // p4: logic mixing two foreign domains (clk_a, clk_c) before a clk_b flop
  logic r4;
  always_ff @(posedge clk_b) r4 <= a[3] & cq;

  // p5: logic mixing a foreign domain and the flop's own before it
  logic r5;
  always_ff @(posedge clk_b) r5 <= a[4] ^ bq;

  // p6: an inverter before a two-flop chain
  logic r6, r6b;
  always_ff @(posedge clk_b) begin r6 <= ~a[5]; r6b <= r6; end

  // p7: control, two-flop synchronizer marked ASYNC_REG: silent
  (* ASYNC_REG = "TRUE" *) logic s7a, s7b;
  always_ff @(posedge clk_b) begin s7a <= a[6]; s7b <= s7a; end

  // p8: two-flop synchronizer with no ASYNC_REG
  logic s8a, s8b;
  always_ff @(posedge clk_b) begin s8a <= a[7]; s8b <= s8a; end

  // p9: one flop marked ASYNC_REG whose output goes straight into logic
  (* ASYNC_REG = "TRUE" *) logic s9;
  always_ff @(posedge clk_b) s9 <= a[0];

  assign q = {r1 ^ x, r2, r3, r4, r5, r6b, s7b, s8b, s9 & x};
endmodule
