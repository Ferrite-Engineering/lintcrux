module tick (
  input  logic       clk,
  input  logic       run,
  input  logic [3:0] limit,
  input  logic [3:0] d4,
  input  logic [7:0] d,
  output logic [7:0] a0,
  output logic [7:0] a1,
  output logic [7:0] b0,
  output logic [7:0] b1,
  output logic [7:0] c0,
  output logic [7:0] c1,
  output logic [7:0] e0,
  output logic [7:0] e1,
  output logic [7:0] h0,
  output logic [7:0] h1,
  output logic [7:0] o0,
  output logic [7:0] o1,
  output logic [7:0] s0,
  output logic [7:0] s1
);
logic [3:0] cnt, down, held, nxt;
always_ff @(posedge clk) begin
  cnt  <= (cnt == 4'd9) ? '0 : cnt + 4'd1;
  down <= (down == 4'd0) ? 4'd11 : down - 4'd1;
  held <= d4;
  nxt  <= held + 4'd1;
end
// A counter compared with a constant is the enable of two registers: a tick.
always_ff @(posedge clk) if (cnt == 4'd4) begin
  a0 <= d;
  a1 <= a0;
end
// The same kind of tick ANDed with an input, two registers: still a tick.
always_ff @(posedge clk) if (run & (cnt == 4'd7)) begin
  b0 <= d;
  b1 <= b0;
end
// A down counter compared with zero, two registers: a tick.
always_ff @(posedge clk) if (down == 4'd0) begin
  e0 <= d;
  e1 <= e0;
end
// The counter compared with an input, two registers: not a constant.
always_ff @(posedge clk) if (cnt == limit) begin
  c0 <= d;
  c1 <= c0;
end
// A register loaded with another register plus one, two registers.
always_ff @(posedge clk) if (nxt == 4'd5) begin
  h0 <= d;
  h1 <= h0;
end
// A counter compare ORed with an input, two registers: not an AND.
always_ff @(posedge clk) if ((cnt == 4'd2) | run) begin
  o0 <= d;
  o1 <= o0;
end
// A state decode ANDed with a counter compare, two registers: the state
// decode is not a flop, an input or a counter compare.
logic [1:0] mode;
always_ff @(posedge clk)
  case (mode)
    2'd0:    mode <= 2'd1;
    2'd1:    if (run) mode <= 2'd2;
    default: mode <= 2'd0;
  endcase
always_ff @(posedge clk) if ((mode == 2'd1) & (cnt == 4'd6)) begin
  s0 <= d;
  s1 <= s0;
end
endmodule
