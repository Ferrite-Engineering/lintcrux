// lintcrux#58: flops with no reset whose output decides what registers capture.
module noreset_ctrl (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       we,
    input  logic       nxt,
    input  logic       mode_in,
    input  logic       clr_in,
    input  logic [7:0] din,
    output logic [7:0] cnt,
    output logic [7:0] acc,
    output logic [7:0] pipe,
    output logic       busy
);
  // c1: the #58 shape. vld has no reset and gates its own enable through
  // the bus ready, which comes back from vld: X after reset, forever.
  logic vld, rdy, stall;
  assign rdy   = ~vld;                 // the bus answers what vld asked
  assign stall = vld & we & ~rdy;
  always_ff @(posedge clk) if (!stall) vld <= nxt;
  assign busy = vld;

  // c2: mode has no reset and is the select of a reset counter's next value
  logic mode;
  always_ff @(posedge clk) mode <= mode_in;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) cnt <= '0; else cnt <= mode ? cnt + 8'd1 : cnt;

  // c3: clr has no reset and is the synchronous clear of a reset register
  logic clr;
  always_ff @(posedge clk) clr <= clr_in;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) acc <= '0; else if (clr) acc <= '0; else acc <= acc + din;

  // c4: control, a data pipeline with no reset: silent
  logic [7:0] p1;
  always_ff @(posedge clk) begin p1 <= din; pipe <= p1; end
endmodule
