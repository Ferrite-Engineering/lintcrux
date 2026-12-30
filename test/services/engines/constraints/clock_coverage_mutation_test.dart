// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Mutation proof for the clock coverage checks (standing rule 8): which clock
// reaches a clock pin (propagation through logic and clock primitives),
// whether two clocks are related (clock groups, false paths both ways), what
// a clock pin's source is (an undriven net or a port), which multiplexer in
// logic is a clock multiplexer, which cells are on a clock path, and the
// suppression behind a clock-buffer multiplexer with an unclocked input.
//
// Each oracle states the right answer for one recorded netlist and one
// constraint text, read off the fixture's RTL and the constraint text by
// hand (the same answers clock_coverage_test.dart holds). The real code keeps
// every oracle; each deliberately broken variant, run through the same
// function, must be rejected by at least one.

import 'package:crux_netlist/crux_netlist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/constraints/clock_coverage.dart';
import 'package:lintcrux/services/engines/constraints/constraint_checks.dart';

import 'clock_fixture_support.dart';

typedef _Check =
    List<ConstraintFinding> Function(
      Module module,
      List<ParsedConstraintFile> files,
    );

const _miiGrouped =
    'create_clock -period 10.000 [get_ports sys_clk]\n'
    'create_clock -period 8.000 -name clk_125 [get_ports clk_125]\n'
    'create_clock -period 40.000 -name clk_25 [get_ports clk_25]\n'
    'set_clock_groups -physically_exclusive -group clk_125 -group clk_25\n';

const _more =
    'create_clock -name clk_a -period 10 [get_ports clk_a]\n'
    'create_clock -name clk_b -period 8 [get_ports clk_b]\n'
    'create_clock -name clk_in -period 10 [get_ports clk_in]\n';

/// Every oracle that [check] breaks, by name.
List<String> _oracle(_Check check) {
  final problems = <String>[];
  void expectFindings(
    String name,
    String top,
    ParsedConstraintFile file,
    List<String> want,
  ) {
    final got = summarize(check(flatModule(top), [file]));
    if (got.join('\n') != want.join('\n')) problems.add('$name: $got');
  }

  expectFindings(
    'i60 k1 to k6',
    'i60_clocks',
    tclFile('i60_clocks.sdc', fixtureText('i60_clocks.sdc')),
    [
      'clock-mux-in-fabric|i60_clocks.sv|27',
      'clock-mux-unclocked-input|i60_clocks.sv|21',
      'no-clock|i60_clocks.sv|17',
      'undriven-clock|i60_clocks.sv|14',
    ],
  );
  expectFindings(
    'mii with the input clocks grouped',
    'mii_clocks',
    tclFile('mii_clocks.xdc', _miiGrouped),
    [
      'clock-mux-unclocked-input|mii_clocks.sv|17',
      'clock-mux-unclocked-input|mii_clocks.sv|17',
      'clock-mux-unclocked-input|mii_clocks.sv|18',
      'clock-mux-unclocked-input|mii_clocks.sv|18',
    ],
  );
  expectFindings(
    'mii with nothing relating the input clocks',
    'mii_clocks',
    tclFile('mii_clocks.xdc', fixtureText('mii_clocks.xdc')),
    [
      'clock-mux-unclocked-input|mii_clocks.sv|17',
      'clock-mux-unclocked-input|mii_clocks.sv|17',
      'clock-mux-unclocked-input|mii_clocks.sv|18',
      'clock-mux-unclocked-input|mii_clocks.sv|18',
      'clock-mux-unconstrained|mii_clocks.sv|25',
    ],
  );
  expectFindings('more_clocks', 'more_clocks', tclFile('more.sdc', _more), [
    'multiple-clocks|more_clocks.sv|13',
    'no-clock|more_clocks.sv|18',
  ]);
  expectFindings(
    'gated clocks: only g4 is a clock multiplexer',
    'gated_clocks',
    tclFile(
      'gated.sdc',
      'create_clock -name clk_a -period 10 [get_ports clk_a]\n',
    ),
    ['clock-mux-in-fabric|gated_clocks.sv|41'],
  );
  expectFindings(
    'mmcm outputs related by their Vivado names',
    'mmcm_clocks',
    tclFile('mmcm.xdc', _mmcmGrouped),
    ['clock-mux-unconstrained|mmcm_clocks.sv|37'],
  );
  expectFindings(
    'mii with a clock group LintCrux cannot resolve',
    'mii_clocks',
    tclFile(
      'mii_clocks.xdc',
      '${fixtureText('mii_clocks.xdc')}'
          'set_clock_groups -asynchronous '
          '-group [get_clocks -of_objects [get_pins u_gmux/O]]\n',
    ),
    [
      'clock-coverage-incomplete|mii_clocks.xdc|4',
      'clock-mux-unclocked-input|mii_clocks.sv|17',
      'clock-mux-unclocked-input|mii_clocks.sv|17',
      'clock-mux-unclocked-input|mii_clocks.sv|18',
      'clock-mux-unclocked-input|mii_clocks.sv|18',
    ],
  );
  return problems;
}

const _mmcmGrouped =
    'create_clock -name clk_in -period 10 [get_ports clk_in]\n'
    'create_clock -name clk_b -period 8 [get_ports clk_b]\n'
    'set_clock_groups -logically_exclusive '
    '-group clk_out1_clk_wiz_0 -group clk_out2_clk_wiz_0\n';

List<ConstraintFinding> _real(Module m, List<ParsedConstraintFile> f) =>
    checkClockCoverage(module: m, files: f);

void main() {
  test('the real checks keep every oracle', () {
    expect(_oracle(_real), isEmpty);
  });

  final mutants = <String, _Check>{
    'every pair of clocks related': (m, f) =>
        checkClockCoverage(module: m, files: f, related: (_, _) => true),
    'no pair of clocks related': (m, f) =>
        checkClockCoverage(module: m, files: f, related: (a, b) => a == b),
    'a clock goes through no cell': (m, f) =>
        checkClockCoverage(module: m, files: f, propagates: (_) => false),
    'a clock does not go through the clock primitives': (m, f) =>
        checkClockCoverage(
          module: m,
          files: f,
          propagates: (c) => !kXilinxClockPrimitives.containsKey(c.type),
        ),
    'a clock does not go through logic': (m, f) => checkClockCoverage(
      module: m,
      files: f,
      propagates: (c) => !c.type.startsWith(r'$'),
    ),
    'an undriven clock read as a port': (m, f) => checkClockCoverage(
      module: m,
      files: f,
      classifyRoot: (k) => k == ClockRootKind.undriven ? ClockRootKind.port : k,
    ),
    'a port read as an undriven clock': (m, f) => checkClockCoverage(
      module: m,
      files: f,
      classifyRoot: (k) => k == ClockRootKind.port ? ClockRootKind.undriven : k,
    ),
    'every multiplexer on a clock path is a clock multiplexer': (m, f) =>
        checkClockCoverage(module: m, files: f, isClockMux: (_, _) => true),
    'no multiplexer in logic is a clock multiplexer': (m, f) =>
        checkClockCoverage(module: m, files: f, isClockMux: (_, _) => false),
    'nothing behind an unclocked multiplexer is covered': (m, f) =>
        checkClockCoverage(
          module: m,
          files: f,
          coverBehindUnclockedMux: false,
        ),
    'the clock path follows every input of a gate': (m, f) =>
        checkClockCoverage(module: m, files: f, clockAwareCone: false),
  };
  for (final MapEntry(key: name, value: mutant) in mutants.entries) {
    test('the oracle rejects: $name', () {
      expect(_oracle(mutant), isNotEmpty);
    });
  }
}
