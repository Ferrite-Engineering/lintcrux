module io_prims (
    input  logic clk,
    input  logic rx_p,     // differential pair into an IBUFDS: exempt
    input  logic rx_n,
    output logic tx,       // driven by an ODDR: exempt
    input  logic d_rise,   // the ODDR's data inputs: exempt
    input  logic d_fall,
    input  logic spi_clk,  // into STARTUPE2: exempt
    output logic eos,      // from STARTUPE2: exempt
    input  logic usr_in,   // straight into its flop: no finding
    output logic usr_out   // straight from a flop that drives nothing else
);
  logic rx;
  IBUFDS u_rx (.I(rx_p), .IB(rx_n), .O(rx));
  ODDR u_tx (.Q(tx), .C(clk), .CE(1'b1), .D1(d_rise), .D2(d_fall), .R(1'b0), .S(1'b0));
  STARTUPE2 u_startup (.USRCCLKO(spi_clk), .USRCCLKTS(1'b0), .EOS(eos));
  logic in_q, out_q;
  always_ff @(posedge clk) begin
    in_q  <= usr_in;
    out_q <= rx ^ in_q;
  end
  assign usr_out = out_q;
endmodule
