// Buses synchronized bit by bit and then decoded, two flags synchronized
// separately and then combined, and one signal synchronized twice.
module cdc_reconv_bus (
    input  logic       clk_a,
    input  logic       clk_b,
    input  logic       inc,
    input  logic       xi,
    input  logic       yi,
    output logic [3:0] q
);
  // sources in clk_a: a binary counter, a Gray counter, two flags
  logic [3:0] bin_a, gray_a, gbin;
  logic       x_a, y_a;
  assign gbin = gray_a ^ {1'b0, gbin[3:1]};
  always_ff @(posedge clk_a) begin
    if (inc) bin_a <= bin_a + 4'd1;
    if (inc) gray_a <= ((gbin + 4'd1) >> 1) ^ (gbin + 4'd1);
    x_a <= xi;
    y_a <= yi;
  end

  // b1: binary counter synchronized bit by bit, then compared
  logic [3:0] b1m, b1s;
  always_ff @(posedge clk_b) begin b1m <= bin_a; b1s <= b1m; end
  always_ff @(posedge clk_b) q[0] <= (b1s == 4'hf);

  // b2: control, Gray counter synchronized bit by bit, then compared: silent
  logic [3:0] b2m, b2s;
  always_ff @(posedge clk_b) begin b2m <= gray_a; b2s <= b2m; end
  always_ff @(posedge clk_b) q[1] <= (b2s == 4'h8);

  // r1: two flags synchronized separately, then combined
  logic xm, xs, ym, ys;
  always_ff @(posedge clk_b) begin xm <= x_a; xs <= xm; ym <= y_a; ys <= ym; end
  always_ff @(posedge clk_b) q[2] <= xs & ys;

  // d1: x_a synchronized a second time into clk_b
  logic xm2, xs2;
  always_ff @(posedge clk_b) begin xm2 <= x_a; xs2 <= xm2; end
  always_ff @(posedge clk_b) q[3] <= xs2;
endmodule
