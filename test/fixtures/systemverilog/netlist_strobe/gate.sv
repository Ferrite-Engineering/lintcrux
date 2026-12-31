module gate (
  input  logic       clk,
  input  logic       run,
  input  logic       stall,
  input  logic [7:0] d,
  output logic [7:0] p0,
  output logic [7:0] p1,
  output logic [7:0] p2,
  output logic [7:0] p3,
  output logic [7:0] q0,
  output logic [7:0] q1,
  output logic [7:0] q2,
  output logic [7:0] q3,
  output logic [7:0] m0,
  output logic [7:0] m1,
  output logic [7:0] m2,
  output logic [7:0] m3
);
logic [3:0] cnt;
logic       tick_ok;
always_ff @(posedge clk) begin
  cnt     <= (cnt == 4'd9) ? '0 : cnt + 4'd1;
  tick_ok <= (cnt == 4'd8);
end
// Logic at the point of use: a flop and an input, four registers.
always_ff @(posedge clk) if (tick_ok & run) begin
  p0 <= d;
  p1 <= p0;
  p2 <= p1;
  p3 <= p2;
end
// Logic at the point of use: a flop, an input and an inverted input.
always_ff @(posedge clk) if (tick_ok && run && !stall) begin
  q0 <= d;
  q1 <= q0;
  q2 <= q1;
  q3 <= q2;
end
// A compare gated by an input: the tick itself is logic.
always_ff @(posedge clk) if ((cnt == 4'd9) & run) begin
  m0 <= d;
  m1 <= m0;
  m2 <= m1;
  m3 <= m2;
end
endmodule
