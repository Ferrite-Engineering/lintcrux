// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// A module the reader cannot parse: the `always` block is missing its `end`.
module syntax_error (
    input  wire clk,
    input  wire d,
    output reg  q
);
  always @(posedge clk) begin
    q <= d;
endmodule
