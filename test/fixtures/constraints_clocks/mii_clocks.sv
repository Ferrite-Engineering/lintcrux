// #60, the issue's case: four MII TX clock pins into BUFGMUXes with no
// clock on any of them, beside a BUFGMUX between two declared clocks.
// Read with xilinx_bb.v and checked against mii_clocks.xdc.
module mii_clocks (
    input  logic       sys_clk,
    input  logic       clk_125,
    input  logic       clk_25,
    input  logic [3:0] mii_tx_clk,
    input  logic [1:0] sel,
    input  logic       gsel,
    input  logic [2:0] d,
    output logic [2:0] q
);
  // m1: no clock on any of the four pins; the second level only sees the
  // first level's outputs
  logic tx01, tx23, tx_clk;
  BUFGMUX u_tx01 (.O(tx01), .I0(mii_tx_clk[0]), .I1(mii_tx_clk[1]), .S(sel[0]));
  BUFGMUX u_tx23 (.O(tx23), .I0(mii_tx_clk[2]), .I1(mii_tx_clk[3]), .S(sel[0]));
  BUFGMUX u_tx (.O(tx_clk), .I0(tx01), .I1(tx23), .S(sel[1]));
  always_ff @(posedge tx_clk) q[0] <= d[0];

  // m2: a BUFGMUX between clk_125 and clk_25, which the XDC declares; what
  // makes them exclusive depends on the XDC
  logic gclk;
  BUFGMUX u_gmux (.O(gclk), .I0(clk_125), .I1(clk_25), .S(gsel));
  always_ff @(posedge gclk) q[1] <= d[1];

  // m3: control, a flop on sys_clk
  always_ff @(posedge sys_clk) q[2] <= d[2];
endmodule
