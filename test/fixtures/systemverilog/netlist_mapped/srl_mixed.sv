module srl_mixed (
    input  logic clk_a,
    input  logic clk_b,
    input  logic d,
    input  logic s,
    output logic q_shift,
    output logic q_sync,
    output logic q_use
);
  // A plain shift register, not a synchronizer: an SRL is what it should be.
  logic [3:0] sh;
  always_ff @(posedge clk_b) sh <= {sh[2:0], d};
  assign q_shift = sh[3];
  // `d` is also used where it is, in a flop that feeds itself: it is not an
  // asynchronous input that only a synchronizer samples, so `sh` stays a
  // plain shift register.
  logic use_q;
  always_ff @(posedge clk_b) use_q <= d ^ use_q;
  assign q_use = use_q;
  // A crossing from clk_a into a flop chain in clk_b, with no ASYNC_REG:
  // m1 and m2 are the two-flop synchronizer the CDC analysis recognises.
  logic src_q;
  always_ff @(posedge clk_a) src_q <= s;
  logic m1, m2, m3;
  always_ff @(posedge clk_b) begin
    m1 <= src_q;
    m2 <= m1;
    m3 <= m2;
  end
  assign q_sync = m3;
endmodule
