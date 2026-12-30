module plant (input logic clk, input logic rst, input logic [3:0] a,
              output logic q = 1'b0, output logic [7:0] d, output logic [3:0] fo);
  logic [3:0] cnt = '0;                                 // finding
  logic       flag;                                     // finding: initial below
  logic [3:0] ok;
  logic [7:0] rom [16];
  logic [7:0] rom2 [4] = '{8'h1, 8'h2, 8'h3, 8'h4};     // ROM: fine
  wire  [3:0] w = a + 4'd1;                             // net assignment: fine
  initial flag = 1'b1;
  initial $readmemh("rom.hex", rom);                    // ROM: fine
  function automatic logic [3:0] f(input logic [3:0] x);
    logic [3:0] t = 4'd1;                               // automatic: fine
    return t + x;
  endfunction
  always @(posedge clk) begin
    cnt  <= cnt + 4'd1;
    q    <= cnt[3];
    flag <= ~flag;
    if (rst) ok <= '0; else ok <= w;
    d    <= rom[cnt] ^ rom2[cnt[1:0]];
  end
  always_comb begin
    automatic logic [3:0] u = 4'd2;                     // automatic: fine
    fo = f(u ^ ok);
  end
endmodule
