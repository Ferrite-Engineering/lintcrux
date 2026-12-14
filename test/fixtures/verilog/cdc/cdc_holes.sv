module cdc_holes (
    input  logic       clk_a,
    input  logic       clk_b,
    input  logic       rst_b,
    input  logic       en_b,
    input  logic [5:0] d,
    output logic [5:0] q
);
  logic [5:0] a;  // six single-bit sources in clk_a
  always_ff @(posedge clk_a) a <= d;

  // 0: control, 2-flop synchronizer: silent (correct)
  (* ASYNC_REG = "TRUE" *) logic s0a, s0b;
  always_ff @(posedge clk_b) begin s0a <= a[0]; s0b <= s0a; end

  // 1: same synchronizer with a sync reset: reported as unsync-single-bit
  (* ASYNC_REG = "TRUE" *) logic s1a, s1b;
  always_ff @(posedge clk_b)
    if (rst_b) begin s1a <= 1'b0; s1b <= 1'b0; end
    else begin s1a <= a[1]; s1b <= s1a; end

  // 2: same synchronizer as a vector shift, no reset: reported as unsync-single-bit
  (* ASYNC_REG = "TRUE" *) logic [1:0] v2;
  always_ff @(posedge clk_b) v2 <= {v2[0], a[2]};

  // 3: vector shift with a sync reset: reported as a "2-bit bus a[3]"
  (* ASYNC_REG = "TRUE" *) logic [1:0] v3;
  always_ff @(posedge clk_b)
    if (rst_b) v3 <= '0; else v3 <= {v3[0], a[3]};

  // 4: raw crossing into a flop with enable + sync reset: NOT reported
  logic r4;
  always_ff @(posedge clk_b)
    if (rst_b) r4 <= 1'b0; else if (en_b) r4 <= a[4];

  // 5: control, raw crossing into a flop with enable only: reported (correct)
  logic r5;
  always_ff @(posedge clk_b) if (en_b) r5 <= a[5];

  assign q = {s0b, s1b, v2[1], v3[1], r4, r5};
endmodule
