module pacer (
  input  logic       clk,
  input  logic [7:0] d,
  output logic       tick,
  output logic [7:0] q0,
  output logic [7:0] q1,
  output logic [7:0] q2,
  output logic [7:0] q3
);
logic [2:0] cnt;
always_ff @(posedge clk) cnt <= cnt + 3'd1;
assign tick = (cnt == 3'd7);
always_ff @(posedge clk) if (tick) begin
  q0 <= d;
  q1 <= q0;
  q2 <= q1;
  q3 <= q2;
end
endmodule

module hier (
  input  logic       clk,
  input  logic [7:0] d,
  output logic [7:0] a0,
  output logic [7:0] a1,
  output logic [7:0] a2,
  output logic [7:0] a3,
  output logic [7:0] b0,
  output logic [7:0] b1,
  output logic [7:0] b2,
  output logic [7:0] b3,
  output logic       line_stb
);
pacer u_a (.clk, .d, .tick(line_stb), .q0(a0), .q1(a1), .q2(a2), .q3(a3));
pacer u_b (.clk, .d, .tick(), .q0(b0), .q1(b1), .q2(b2), .q3(b3));
endmodule
