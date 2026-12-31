// Port directions of the Xilinx primitives more_clocks.sv uses, as black
// boxes, with only the ports it connects.
(* blackbox *)
module MMCME2_BASE (input CLKIN1, input CLKFBIN, output CLKFBOUT, output CLKOUT0);
endmodule

(* blackbox *)
module BUFG (input I, output O);
endmodule
