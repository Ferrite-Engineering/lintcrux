// The hazards that sit next to the synchronizer shapes of cdc_holes.sv. Each
// crossing here is unprotected and must stay reported: seeing through a
// reset or enable multiplexer may not turn a stage in use into a
// synchronizer, or drop a crossing that drives a select.
module cdc_sync_negatives (
    input  logic       clk_a,
    input  logic       clk_b,
    input  logic       rst_b,
    input  logic       x,
    input  logic [3:0] d,
    output logic [3:0] q
);
  logic [3:0] a;
  always_ff @(posedge clk_a) a <= d;

  // n0: a two-flop chain with a sync reset, but the first stage is also used
  logic n0a, n0b, n0use;
  always_ff @(posedge clk_b)
    if (rst_b) begin n0a <= 1'b0; n0b <= 1'b0; end
    else begin n0a <= a[0]; n0b <= n0a; end
  always_ff @(posedge clk_b) n0use <= n0a ^ x;

  // n1: a vector shift whose first bit is also used
  logic [1:0] v1;
  always_ff @(posedge clk_b) v1 <= {v1[0], a[1]};

  // n2: the crossing is a synchronous reset
  logic n2;
  always_ff @(posedge clk_b)
    if (a[2]) n2 <= 1'b0; else n2 <= x;

  // n3: the crossing is an enable
  logic n3;
  always_ff @(posedge clk_b)
    if (a[3]) n3 <= x;

  assign q = {n0b ^ n0use, v1[0] ^ v1[1], n2, n3};
endmodule
