module iob_srl (
    input  logic clk,
    input  logic clk_b,
    input  logic en,
    input  logic din,    // 1: reaches its flop through a mux, no IOB flop
    output logic dout,   // 2: its flop also feeds logic, no IOB flop
    output logic led,    // 3: driven by logic, not by a flop
    input  logic a,
    output logic q,
    output logic y
);
  logic d_q, o_q;
  always_ff @(posedge clk) begin
    if (en) d_q <= din;  // a mux before the flop
    o_q <= d_q;
  end
  assign dout = o_q;
  assign y    = o_q ^ d_q;  // o_q also feeds logic
  assign led  = ~d_q;
  // 4: a 3-flop synchronizer: Yosys synth_xilinx packs it into an SRL16E
  (* ASYNC_REG = "TRUE" *) logic s1, s2, s3;
  always_ff @(posedge clk_b) begin
    s1 <= a;
    s2 <= s1;
    s3 <= s2;
  end
  assign q = s3;
endmodule
