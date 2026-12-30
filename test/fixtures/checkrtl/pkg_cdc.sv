// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// A package-based design: Yosys's built-in reader stops on the package
// scoping, yosys-slang reads it. `data_b` captures a clk_a register with one
// flop.
package pkg_cdc_types;
  typedef logic [3:0] nibble_t;
endpackage

module pkg_cdc (
    input  logic                  clk_a,
    input  logic                  clk_b,
    input  pkg_cdc_types::nibble_t din,
    output pkg_cdc_types::nibble_t data_b
);
  pkg_cdc_types::nibble_t data_a;
  always_ff @(posedge clk_a) data_a <= din;
  always_ff @(posedge clk_b) data_b <= data_a;
endmodule
