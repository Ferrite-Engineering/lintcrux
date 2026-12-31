// #66: a design with one clock whose inputs are all synchronous to it: a
// synchronous reset, an enable and a data bus into an accumulator, and the
// enable registered once into an output.
module cdc_sync_inputs (
    input  logic       clk,
    input  logic       rst,
    input  logic       en,
    input  logic [7:0] din,
    output logic [7:0] acc,
    output logic       valid_q
);
  always_ff @(posedge clk)
    if (rst) acc <= 8'd0; else if (en) acc <= acc + din;

  always_ff @(posedge clk) valid_q <= en;
endmodule
