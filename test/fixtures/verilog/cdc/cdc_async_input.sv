// #66: asynchronous serial inputs in a design with one clock, each reaching
// a two-flop synchronizer: through a loopback multiplexer, through an
// inverter, and straight in. `loopback` is sampled by one flop in use.
module cdc_async_uart (
    input  logic       clk,
    input  logic       rx,
    input  logic       rx2,
    input  logic       rx3,
    input  logic       loopback,
    output logic [3:0] q
);
  logic tx_q, lb_q;
  always_ff @(posedge clk) tx_q <= ~tx_q;
  always_ff @(posedge clk) lb_q <= loopback;

  // u1: rx through the loopback multiplexer into a two-flop synchronizer
  logic rx_in;
  assign rx_in = lb_q ? tx_q : rx;
  logic u1a, u1b;
  always_ff @(posedge clk) begin u1a <= rx_in; u1b <= u1a; end

  // u2: rx2 through an inverter into a two-flop synchronizer
  logic u2a, u2b;
  always_ff @(posedge clk) begin u2a <= ~rx2; u2b <= u2a; end

  // u3: rx3 straight into a two-flop synchronizer
  logic u3a, u3b;
  always_ff @(posedge clk) begin u3a <= rx3; u3b <= u3a; end

  assign q = {tx_q, u1b, u2b, u3b};
endmodule
