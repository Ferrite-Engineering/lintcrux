// #60: two clocks combined in logic, a divided clock, an MMCM output
// through a BUFG, and a control. Read with xilinx_clock_bb.v.
module more_clocks (
    input  logic       clk_a,
    input  logic       clk_b,
    input  logic       clk_in,
    input  logic [3:0] d,
    output logic [3:0] q
);
  // n1: clk_a and clk_b combined in logic reach one flop
  logic both;
  assign both = clk_a ^ clk_b;
  always_ff @(posedge both) q[0] <= d[0];

  // n2: a clock divided by a register
  logic div;
  always_ff @(posedge clk_a) div <= ~div;
  always_ff @(posedge div) q[1] <= d[1];

  // n3: an MMCM output, a clock derived from clk_in, through a BUFG
  logic mmcm_out, fb, gclk;
  MMCME2_BASE u_mmcm (.CLKIN1(clk_in), .CLKFBIN(fb), .CLKFBOUT(fb), .CLKOUT0(mmcm_out));
  BUFG u_bufg (.I(mmcm_out), .O(gclk));
  always_ff @(posedge gclk) q[2] <= d[2];

  // n4: control, a flop on clk_b
  always_ff @(posedge clk_b) q[3] <= d[3];
endmodule
