module stall (input logic clk, input logic we, input logic rdy,
              input logic nxt, output logic busy);
  logic vld, stall;
  assign stall = vld & we & ~rdy;           // rdy comes back from vld via the bus
  always_ff @(posedge clk) if (!stall) vld <= nxt;   // no reset: X forever
  assign busy = vld;
endmodule
