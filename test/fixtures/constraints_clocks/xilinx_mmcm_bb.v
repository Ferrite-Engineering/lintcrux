// Port directions of the Xilinx primitives mmcm_clocks.sv uses, as black
// boxes, with only the ports it connects.
(* blackbox *)
module MMCME2_BASE (input CLKIN1, input CLKFBIN, output CLKFBOUT, output CLKOUT0, output CLKOUT1);
endmodule

(* blackbox *)
module BUFG (input I, output O);
endmodule

(* blackbox *)
module BUFGMUX (output O, input I0, input I1, input S);
endmodule
