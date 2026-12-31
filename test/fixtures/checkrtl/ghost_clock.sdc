# Copyright 2026 Ferrite Engineering LLC
# SPDX-License-Identifier: Apache-2.0

# Constraints for cdc_two_flop.v: clk_b is declared, clk_a is not, and
# clk_ghost names no object of the design.
create_clock -name clk_b -period 10 [get_ports clk_b]
create_clock -name ghost -period 8 [get_ports clk_ghost]
