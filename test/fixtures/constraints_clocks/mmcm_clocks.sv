// #60: clocks an MMCM derives, inside a clocking wizard as Vivado's IP
// writes it, into BUFGMUXes. Read with xilinx_mmcm_bb.v. Vivado names each
// derived clock after the net on the MMCM output: clk_out1_clk_wiz_0 and
// clk_out2_clk_wiz_0.
module clk_wiz_0 (
    input  logic clk_in1,
    output logic clk_out1,
    output logic clk_out2
);
  logic clk_out1_clk_wiz_0, clk_out2_clk_wiz_0, clkfbout_clk_wiz_0;
  MMCME2_BASE u_mmcm (
      .CLKIN1(clk_in1),
      .CLKFBIN(clkfbout_clk_wiz_0),
      .CLKFBOUT(clkfbout_clk_wiz_0),
      .CLKOUT0(clk_out1_clk_wiz_0),
      .CLKOUT1(clk_out2_clk_wiz_0)
  );
  BUFG u_buf1 (.I(clk_out1_clk_wiz_0), .O(clk_out1));
  BUFG u_buf2 (.I(clk_out2_clk_wiz_0), .O(clk_out2));
endmodule

module mmcm_clocks (
    input  logic       clk_in,
    input  logic       clk_b,
    input  logic [1:0] sel,
    input  logic [1:0] d,
    output logic [1:0] q
);
  logic clk1, clk2, mclk, bclk;
  clk_wiz_0 u_wiz (.clk_in1(clk_in), .clk_out1(clk1), .clk_out2(clk2));

  // p1: a BUFGMUX between the MMCM's two outputs
  BUFGMUX u_mux (.O(mclk), .I0(clk1), .I1(clk2), .S(sel[0]));
  always_ff @(posedge mclk) q[0] <= d[0];

  // p2: a BUFGMUX between an MMCM output and clk_b
  BUFGMUX u_mux_b (.O(bclk), .I0(clk1), .I1(clk_b), .S(sel[1]));
  always_ff @(posedge bclk) q[1] <= d[1];
endmodule
