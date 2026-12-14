// The narrow-name guard for gray recognition: an 8-bit bus whose name merely
// contains the letters "gray" crosses with no synchronizer at all.
//
// `grayscale_pix` is a pixel value, not a gray-coded pointer, and it changes
// many bits per step. Recognition matches `gray` only as a whole token
// (`wptr_gray`, `gray_next`), so this crossing is reported as the
// unsynchronized bus it is. A heuristic that suppresses a warning must not
// suppress this one.
module grayscale_unsync (
    input  wire       clk_a,
    input  wire       clk_b,
    input  wire       rst_n,
    input  wire [7:0] pix_in,
    output reg  [7:0] pix_out
);

  reg [7:0] grayscale_pix;
  always @(posedge clk_a or negedge rst_n) begin
    if (!rst_n) grayscale_pix <= 8'd0;
    else grayscale_pix <= pix_in;
  end

  always @(posedge clk_b or negedge rst_n) begin
    if (!rst_n) pix_out <= 8'd0;
    else pix_out <= grayscale_pix;
  end

endmodule
