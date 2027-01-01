module buf_prims (
    input  logic clk_pad,  // through an IBUF and a BUFG: exempt
    input  logic d_pad,    // into an IBUF: exempt
    output logic q_pad     // from an OBUF: exempt
);
  logic clk_in, clk, d, q;
  IBUF #(.IOSTANDARD("LVCMOS33")) u_clk_ibuf (.I(clk_pad), .O(clk_in));
  BUFG u_clk_bufg (.I(clk_in), .O(clk));
  IBUF #(.IOSTANDARD("LVCMOS33")) u_d_ibuf (.I(d_pad), .O(d));
  always_ff @(posedge clk) q <= d;
  OBUF #(.IOSTANDARD("LVCMOS33")) u_q_obuf (.I(q), .O(q_pad));
endmodule
