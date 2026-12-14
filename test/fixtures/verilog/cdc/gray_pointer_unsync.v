// A gray-coded pointer captured by a single flop in the other domain.
//
// Gray coding keeps the bus coherent: one bit changes per increment, so the
// receiver never sees a value the pointer did not hold. It does nothing about
// metastability. With no second stage, the capturing flop's output can still
// be resolving when the read domain uses it, so this crossing is unsafe and
// is reported as the unsynchronized bus it is, whatever the name says.
module gray_pointer_unsync (
    input  wire       clk_a,
    input  wire       clk_b,
    input  wire       rst_n,
    input  wire [3:0] wptr_bin,
    output reg  [3:0] rptr_seen
);

  reg [3:0] wptr_gray;
  always @(posedge clk_a or negedge rst_n) begin
    if (!rst_n) wptr_gray <= 4'd0;
    else wptr_gray <= wptr_bin ^ (wptr_bin >> 1);
  end

  always @(posedge clk_b or negedge rst_n) begin
    if (!rst_n) rptr_seen <= 4'd0;
    else rptr_seen <= wptr_gray;
  end

endmodule
