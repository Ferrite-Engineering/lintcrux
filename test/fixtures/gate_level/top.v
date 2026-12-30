// Hand-written gate-level netlist with planted defects, over cells.lib.
// Unpowered: no instance connects a pg_pin. The expected findings are in
// README.md, written before the engine. Not a real design.
module leaf (input t, output y);
  INV u_inv (.A(t), .Y(y));
endmodule

module top (
  input VPWR,
  input VCCIO,
  input VPWR_EN,
  input a,
  input b
);
  wire VDD = VPWR;
  supply1 vdd;
  wire hi;
  wire w;
  wire w_multi;
  wire y_const, y_tied, y_vdd, y_leaf, y_vpwr, y_alias, y_io, y_en;
  wire y_big, y_lp, y_empty, y_omit, y_x, y_undriven, y_tiemux, y_tiebuf;

  NAND2 u_const (.A(a), .B(1'b1), .Y(y_const));
  TIEHI u_tie (.Y(hi));
  NAND2 u_tied (.A(a), .B(hi), .Y(y_tied));
  INV u_vdd (.A(vdd), .Y(y_vdd));
  leaf u_leaf (.t(1'b0), .y(y_leaf));
  INV u_vpwr (.A(VPWR), .Y(y_vpwr));
  INV u_alias (.A(VDD), .Y(y_alias));
  INV u_io (.A(VCCIO), .Y(y_io));
  INV u_en (.A(VPWR_EN), .Y(y_en));
  BUF_X16 u_big (.A(a), .Y(y_big));
  NAND2_LP2 u_lp (.A(a), .B(b), .Y(y_lp));
  FILL u_fill ();
  ANT u_ant (.DIODE(a));
  INV u_empty (.A(), .Y(y_empty));
  NAND2 u_omit (.A(a), .Y(y_omit));
  INV u_x (.A(1'bx), .Y(y_x));
  INV u_undriven (.A(w), .Y(y_undriven));
  INV u_m1 (.A(a), .Y(w_multi));
  INV u_m2 (.A(b), .Y(w_multi));
  TIEMUX u_tiemux (.EN(1'b1), .Y(y_tiemux));
  TIEBUF u_tiebuf (.A(VPWR), .Y(y_tiebuf));
endmodule
