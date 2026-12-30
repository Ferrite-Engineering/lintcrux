// Asynchronous pins driven by logic of one flop and a port, an asynchronous
// set from logic, and an inverter of a synchronizer that must stay silent.
module arst_extra (
    input  logic       clk,
    input  logic       arst_n,
    input  logic       test_mode,
    input  logic       a,
    input  logic       b,
    input  logic [2:0] d,
    output logic [2:0] q
);
  logic [1:0] rs;
  always_ff @(posedge clk or negedge arst_n)
    if (!arst_n) rs <= 2'b00; else rs <= {rs[0], 1'b1};
  logic rst_n_sync;
  assign rst_n_sync = rs[1];

  logic fa, fb;
  always_ff @(posedge clk) begin fa <= a; fb <= b; end

  // 3: async clear from logic of one flop (the synchronizer) and a port
  logic clr3_n;
  assign clr3_n = rst_n_sync | test_mode;
  always_ff @(posedge clk or negedge clr3_n)
    if (!clr3_n) q[0] <= 1'b0; else q[0] <= d[0];

  // 4: async SET from logic of two flops
  logic set4;
  assign set4 = fa & fb;
  always_ff @(posedge clk or posedge set4)
    if (set4) q[1] <= 1'b1; else q[1] <= d[1];

  // 5: control, async reset through an inverter of the synchronizer: silent
  logic rst5;
  assign rst5 = ~rst_n_sync;
  always_ff @(posedge clk or posedge rst5)
    if (rst5) q[2] <= 1'b0; else q[2] <= d[2];
endmodule
