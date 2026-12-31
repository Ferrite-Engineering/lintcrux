// Hand-written powered netlist over cells.lib: it connects the pg_pins, which
// Yosys does not read from Liberty, so the gatelevel engine cannot check it
// and says so (gatelevel/powered-netlist). Not a real design.
module top (input VPWR, input VGND, input a, output y);
  INV u_inv (.A(a), .Y(y), .VPWR(VPWR), .VGND(VGND));
endmodule
