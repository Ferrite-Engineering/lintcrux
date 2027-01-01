module decode (
  input  logic       clk,
  input  logic       go,
  input  logic [7:0] d,
  output logic [7:0] r0,
  output logic [7:0] r1,
  output logic [7:0] r2,
  output logic [7:0] r3,
  output logic [7:0] r4
);
typedef enum logic [1:0] {S_IDLE, S_LOAD, S_RUN} state_t;
state_t state;
always_ff @(posedge clk)
  case (state)
    S_IDLE:  if (go) state <= S_LOAD;
    S_LOAD:  state <= S_RUN;
    default: state <= S_IDLE;
  endcase
// A state decode is the enable of five registers: logic by design.
always_ff @(posedge clk) if (state == S_LOAD) begin
  r0 <= d;
  r1 <= r0;
  r2 <= r1;
  r3 <= r2;
  r4 <= r3;
end
endmodule
