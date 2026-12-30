module arst_combo (
    input  logic       clk,
    input  logic       arst_n,  // board reset, asynchronous
    input  logic       a,
    input  logic       b,
    input  logic [2:0] d,
    output logic [2:0] q
);
  // reset synchronizer: async assert, sync release
  logic [1:0] rs;
  always_ff @(posedge clk or negedge arst_n)
    if (!arst_n) rs <= 2'b00; else rs <= {rs[0], 1'b1};
  logic rst_n_sync;
  assign rst_n_sync = rs[1];

  logic fa, fb;
  always_ff @(posedge clk) begin fa <= a; fb <= b; end

  // 0: control, async clear from a flop (the synchronizer): clean
  always_ff @(posedge clk or negedge rst_n_sync)
    if (!rst_n_sync) q[0] <= 1'b0; else q[0] <= d[0];

  // 1: async clear from logic of two flops: can glitch, should be reported
  logic clr1_n;
  assign clr1_n = ~(fa & fb);
  always_ff @(posedge clk or negedge clr1_n)
    if (!clr1_n) q[1] <= 1'b0; else q[1] <= d[1];

  // 2: async clear from logic of the synchronized reset and a flop: same
  logic clr2_n;
  assign clr2_n = rst_n_sync & ~fa;
  always_ff @(posedge clk or negedge clr2_n)
    if (!clr2_n) q[2] <= 1'b0; else q[2] <= d[2];
endmodule
