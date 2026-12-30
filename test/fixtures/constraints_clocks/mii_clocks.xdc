create_clock -period 10.000 [get_ports sys_clk]
create_clock -period 8.000 -name clk_125 [get_ports clk_125]
create_clock -period 40.000 -name clk_25 [get_ports clk_25]
