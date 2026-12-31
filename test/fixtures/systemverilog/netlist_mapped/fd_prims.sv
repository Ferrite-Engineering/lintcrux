module fd_prims (
    input  logic clk,
    input  logic rst,
    input  logic en,
    input  logic din,      // straight into an FDRE that is always enabled
    input  logic din_en,   // into an FDRE whose CE is en: through the enable
    output logic dout,     // from an FDCE that drives nothing else
    output logic dshared,  // from an FDRE whose Q also drives nshared
    output logic nshared   // driven by logic
);
  logic din_q, en_q;
  (* IOB = "TRUE" *) FDRE u_in (.C(clk), .CE(1'b1), .R(1'b0), .D(din), .Q(din_q));
  FDRE u_en (.C(clk), .CE(en), .R(1'b0), .D(din_en), .Q(en_q));
  (* IOB = "TRUE" *) FDCE u_out (.C(clk), .CE(1'b1), .CLR(rst), .D(din_q), .Q(dout));
  FDRE u_sh (.C(clk), .CE(1'b1), .R(1'b0), .D(en_q), .Q(dshared));
  assign nshared = ~dshared;
endmodule
