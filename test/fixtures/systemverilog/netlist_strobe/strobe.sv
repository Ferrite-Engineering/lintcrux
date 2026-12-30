module strobe (
  input  logic       clk,
  input  logic       run,
  output logic [7:0] a,
  output logic [7:0] b
);
logic [3:0] cnt;
logic       tick_ok, tick_bad;
always_ff @(posedge clk) begin
  cnt     <= (cnt == 4'd9) ? '0 : cnt + 4'd1;
  tick_ok <= (cnt == 4'd8);                    // pass: a flop, one count early
end
assign tick_bad = (cnt == 4'd9);               // fail: a compare
always_ff @(posedge clk) if (tick_ok & run) a <= a + 1'b1;  // pass: logic at use
always_ff @(posedge clk) if (tick_bad) b <= b + 1'b1;
endmodule
