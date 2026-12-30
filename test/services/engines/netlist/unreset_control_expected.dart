// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The oracle for `netlist/unreset-control`: which registers each fixture in
// test/fixtures/systemverilog/netlist_unreset_control/ reports. The answers
// come from lintcrux#58 and from reading the RTL (see that directory's
// PROVENANCE.md), never from the rule's output.

/// The fixture directory.
const String unresetControlFixture =
    'test/fixtures/systemverilog/netlist_unreset_control';

/// The registers lintcrux#58 and the RTL say are reported, per design.
const Map<String, Set<String>> expectedUnresetRegisters = <String, Set<String>>{
  // The issue's first example: vld gates its own enable.
  'stall': <String>{'vld'},
  // The issue's module `t`: the reset vld decides load through ~vld from
  // reset on, so data is masked.
  't': <String>{},
  // The same with the synchronous reset of the issue's note (1).
  't_sync': <String>{},
  // `t` without the ~vld term: data decides its own enable.
  't_unmasked': <String>{'data'},
  // c1 vld (its own enable), c2 mode (a select), c3 clr (a synchronous
  // clear) reported; c4's data pipeline p1, pipe silent.
  'noreset_ctrl': <String>{'vld', 'mode', 'clr'},
  // go_r is cleared by rst, a reset; go_c by clr, which is not one;
  // init_q has a declaration initializer and no reset.
  'sync_clear': <String>{'go_c', 'init_q'},
};
