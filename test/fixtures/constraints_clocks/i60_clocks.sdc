create_clock -name clk_a -period 10 [get_ports clk_a]
create_clock -name clk_b -period 8 [get_ports clk_b]
# k5: a clock on a port that does not exist
create_clock -name ghost -period 5 [get_ports clk_ghost]
