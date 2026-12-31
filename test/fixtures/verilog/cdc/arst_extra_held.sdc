# arst_extra.sv in test mode: the bypass of the reset synchronizer is held.
create_clock -name clk -period 10.000 [get_ports clk]
set_case_analysis 0 [get_ports test_mode]
