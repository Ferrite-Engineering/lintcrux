// The asynchronous-FIFO pointer crossing: a gray-coded write pointer
// synchronized into the read domain, one two-flop chain per bit.
//
// This is correct. Gray coding changes one bit per increment, so when the
// receiver samples the pointer mid-transition each synchronized bit resolves to
// either its old or its new value, and the pointer the read domain sees is
// the old one or the new one, never a value the pointer did not hold. A chain
// per bit is the standard construction here, not the classic wrong fix of
// per_bit_sync_bus.v: the difference is the code, not the structure.
//
// A structural analysis cannot tell the two apart. Both are a 4-bit register
// feeding a per-bit two-flop chain. What separates them is the Gray property
// of the source register, which the netlist does not carry, so the analysis
// recognises it by the `gray` token in the name (`wptr_gray`).
module gray_pointer_sync (
    input  wire       wclk,
    input  wire       rclk,
    input  wire       rst_n,
    input  wire       winc,
    output reg  [3:0] wptr_in_read_domain
);

  // Write domain: a binary counter and its gray-coded copy.
  reg  [3:0] wbin;
  reg  [3:0] wptr_gray;
  wire [3:0] wbin_next = wbin + {3'd0, winc};
  always @(posedge wclk or negedge rst_n) begin
    if (!rst_n) begin
      wbin      <= 4'd0;
      wptr_gray <= 4'd0;
    end else begin
      wbin      <= wbin_next;
      wptr_gray <= wbin_next ^ (wbin_next >> 1);
    end
  end

  // Read domain: the two-flop synchronizer on the gray pointer.
  reg [3:0] rq1_ptr;
  reg [3:0] rq2_ptr;
  always @(posedge rclk or negedge rst_n) begin
    if (!rst_n) begin
      rq1_ptr <= 4'd0;
      rq2_ptr <= 4'd0;
    end else begin
      rq1_ptr <= wptr_gray;
      rq2_ptr <= rq1_ptr;
    end
  end

  always @(posedge rclk or negedge rst_n) begin
    if (!rst_n) wptr_in_read_domain <= 4'd0;
    else wptr_in_read_domain <= rq2_ptr;
  end

endmodule
