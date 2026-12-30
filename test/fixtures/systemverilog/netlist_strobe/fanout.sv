module fanout (
  input  logic       clk,
  input  logic       go,
  input  logic [7:0] d,
  output logic [7:0] r0,
  output logic [7:0] r1,
  output logic [7:0] r2,
  output logic [7:0] r3,
  output logic [7:0] s0,
  output logic [7:0] s1,
  output logic [7:0] s2,
  output logic [7:0] f0,
  output logic [7:0] f1,
  output logic [7:0] f2,
  output logic [7:0] f3,
  output logic [7:0] f4,
  output logic [7:0] f5,
  output logic [7:0] f6,
  output logic [7:0] f7,
  output logic [7:0] g0,
  output logic [7:0] g1,
  output logic [7:0] g2,
  output logic [7:0] g3,
  output logic [7:0] g4,
  output logic [7:0] g5
);
logic [3:0] cnt;
logic       wrap_q;
always_ff @(posedge clk) begin
  cnt    <= (cnt == 4'd9) ? '0 : cnt + 4'd1;
  wrap_q <= (cnt == 4'd8);
end
// An unnamed compare is the enable of four registers.
always_ff @(posedge clk) if (cnt == 4'd9) begin
  r0 <= d;
  r1 <= r0;
  r2 <= r1;
  r3 <= r2;
end
// Another unnamed compare is the enable of three registers.
always_ff @(posedge clk) if (cnt == 4'd5) begin
  s0 <= d;
  s1 <= s0;
  s2 <= s1;
end
// A flop is the enable of eight registers.
always_ff @(posedge clk) if (wrap_q) begin
  f0 <= d;
  f1 <= f0;
  f2 <= f1;
  f3 <= f2;
  f4 <= f3;
  f5 <= f4;
  f6 <= f5;
  f7 <= f6;
end
// An input is the enable of six registers.
always_ff @(posedge clk) if (go) begin
  g0 <= d;
  g1 <= g0;
  g2 <= g1;
  g3 <= g2;
  g4 <= g3;
  g5 <= g4;
end
endmodule
