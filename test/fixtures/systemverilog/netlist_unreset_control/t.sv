module t (input logic clk, input logic rst, input logic [7:0] d, input logic d_vld,
          input logic rdy, output logic [7:0] q, output logic q_vld);
  logic       vld;   // reset
  logic [7:0] data;  // data: no reset
  wire load = d_vld & (~vld | (rdy & ~data[0]));
  always_ff @(posedge clk or posedge rst) begin   // (1) also: always_ff @(posedge clk)
    if (rst) vld <= 1'b0;
    else if (load) vld <= 1'b1;
    else if (rdy) vld <= 1'b0;
  end
  always_ff @(posedge clk) if (load) data <= d;
  assign q = data;
  assign q_vld = vld;
endmodule
