module srl_port (
    input  logic clk,
    input  logic a,
    output logic q
);
  // An ASYNC_REG synchronizer whose last stage is the output port itself.
  (* ASYNC_REG = "TRUE" *) logic s1, s2;
  always_ff @(posedge clk) begin
    s1 <= a;
    s2 <= s1;
    q  <= s2;
  end
endmodule
