// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/constraints/clock_coverage.dart';
import 'package:lintcrux/services/engines/constraints/constraint_checks.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';

import 'clock_fixture_support.dart';

// The clock coverage checks over recorded netlists: the flattened Yosys
// `write_json` of each fixture in test/fixtures/constraints_clocks (how they
// were recorded is in its PROVENANCE.md). Every expectation is read off the
// fixture's RTL and constraint text, case by case (the comment beside each
// case in the RTL says what it does), and was written before the checks ran.

List<ConstraintFinding> run(
  String top,
  List<ParsedConstraintFile> files,
) => checkClockCoverage(module: flatModule(top), files: files);

const _miiClocks =
    'create_clock -period 10.000 [get_ports sys_clk]\n'
    'create_clock -period 8.000 -name clk_125 [get_ports clk_125]\n'
    'create_clock -period 40.000 -name clk_25 [get_ports clk_25]\n';

const _moreClocks =
    'create_clock -name clk_a -period 10 [get_ports clk_a]\n'
    'create_clock -name clk_b -period 8 [get_ports clk_b]\n'
    'create_clock -name clk_in -period 10 [get_ports clk_in]\n';

void main() {
  group('i60_clocks.sv against i60_clocks.sdc', () {
    late List<ConstraintFinding> findings;
    setUpAll(() {
      findings = run('i60_clocks', [
        tclFile('i60_clocks.sdc', fixtureText('i60_clocks.sdc')),
      ]);
    });

    test('k1 to k6: one finding per case, k6 silent', () {
      expect(summarize(findings), [
        // k4: the `assign cmux = sel ? clk_a : clk_b;` of line 27.
        'clock-mux-in-fabric|i60_clocks.sv|27',
        // k3: the BUFGMUX instance of line 21, input I1 (mii_clk).
        'clock-mux-unclocked-input|i60_clocks.sv|21',
        // k2: the flop on clk_c, line 17.
        'no-clock|i60_clocks.sv|17',
        // k1: the flop on nclk, line 14.
        'undriven-clock|i60_clocks.sv|14',
      ]);
    });

    test('k1 names the undriven net and merges with checkrtl on it', () {
      final f = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.undrivenClock,
      );
      expect(f.severity, Severity.error);
      expect(f.message, contains('`nclk`'));
      expect(f.message, contains('nothing drives'));
      expect(f.extra[MergeKey.rawKey], 'unconstrained/clock:nclk');
    });

    test('k2 names the port no create_clock declares', () {
      final f = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.noClock,
      );
      expect(f.severity, Severity.warning);
      expect(f.message, contains('port `clk_c`'));
      expect(f.extra['registers'], 1);
      expect(f.extra[MergeKey.rawKey], 'unconstrained/clock:clk_c');
    });

    test('k3 names the multiplexer input and mii_clk', () {
      final f = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.clockMuxUnclockedInput,
      );
      expect(f.message, startsWith('Input I1 of BUFGMUX `u_bufgmux`'));
      expect(f.message, contains('`mii_clk`'));
      expect(f.extra['mux_input'], 'I1');
      expect(f.extra[MergeKey.rawKey], 'unconstrained/clock:mii_clk');
    });

    test('k4 is a multiplexer, and sel is its select, never a clock', () {
      final f = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.clockMuxInFabric,
      );
      expect(f.extra['mux_inputs'], ['`clk_a`', '`clk_b`']);
      expect(f.extra['mux_select'], ['`sel`']);
      expect(f.message, contains('drives `cmux`'));
      expect(f.message, contains('between `clk_a` and `clk_b` on `sel`'));
      // No set_clock_groups relates clk_a and clk_b.
      expect(f.message, contains('no set_clock_groups between'));
      for (final other in findings) {
        final sources = other.extra['sources'];
        if (sources is List) expect(sources, isNot(contains('`sel`')));
      }
      expect(
        findings.where((f) => f.ruleId == ConstraintRuleIds.multipleClocks),
        isEmpty,
        reason: 'the flop behind the multiplexer is the same problem',
      );
    });

    test('a clock group between clk_a and clk_b drops the advice, not the '
        'multiplexer', () {
      final f = run('i60_clocks', [
        tclFile(
          'i60_clocks.sdc',
          '${fixtureText('i60_clocks.sdc')}'
              'set_clock_groups -logically_exclusive -group clk_a '
              '-group clk_b\n',
        ),
      ]).singleWhere((f) => f.ruleId == ConstraintRuleIds.clockMuxInFabric);
      expect(f.message, isNot(contains('no set_clock_groups')));
    });

    test('declaring mii_clk and clk_c leaves the multiplexer and nclk', () {
      final more = run('i60_clocks', [
        tclFile(
          'i60_clocks.sdc',
          '${fixtureText('i60_clocks.sdc')}'
              'create_clock -name mii_clk -period 40 [get_ports mii_clk]\n'
              'create_clock -name clk_c -period 20 [get_ports clk_c]\n',
        ),
      ]);
      // The BUFGMUX now selects between clk_a and mii_clk with nothing
      // relating them.
      expect(summarize(more), [
        'clock-mux-in-fabric|i60_clocks.sv|27',
        'clock-mux-unconstrained|i60_clocks.sv|21',
        'undriven-clock|i60_clocks.sv|14',
      ]);
    });

    test('a clock source LintCrux cannot resolve: a note, and only the '
        'checks that need no constraint', () {
      final partial = run('i60_clocks', [
        tclFile(
          'i60_clocks.sdc',
          'create_clock -name clk_a -period 10 '
              '[get_ports -filter {NAME == clk_a}]\n'
              'create_clock -name clk_b -period 8 [get_ports clk_b]\n',
        ),
      ]);
      expect(summarize(partial), [
        'clock-coverage-incomplete|i60_clocks.sdc|1',
        'clock-mux-in-fabric|i60_clocks.sv|27',
        'undriven-clock|i60_clocks.sv|14',
      ]);
      final note = partial.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.clockCoverageIncomplete,
      );
      expect(note.severity, Severity.note);
      expect(note.message, contains('i60_clocks.sdc:1'));
    });

    test('a pin file alone is not checked for clocks', () {
      expect(
        run('i60_clocks', [tclFile('pins.pcf', 'set_io clk_a 1\n')]),
        isEmpty,
      );
    });
  });

  group('mii_clocks.sv: the BUFGMUX case of the issue', () {
    test('m1: one finding per MII TX clock pin, m2: the BUFGMUX between two '
        'clocks, m3 silent', () {
      final findings = run('mii_clocks', [
        tclFile('mii_clocks.xdc', fixtureText('mii_clocks.xdc')),
      ]);
      expect(summarize(findings), [
        'clock-mux-unclocked-input|mii_clocks.sv|17',
        'clock-mux-unclocked-input|mii_clocks.sv|17',
        'clock-mux-unclocked-input|mii_clocks.sv|18',
        'clock-mux-unclocked-input|mii_clocks.sv|18',
        'clock-mux-unconstrained|mii_clocks.sv|25',
      ]);
      final inputs = {
        for (final f in findings)
          if (f.ruleId == ConstraintRuleIds.clockMuxUnclockedInput)
            '${f.extra['clock_mux']}/${f.extra['mux_input']}':
                f.extra['sources'],
      };
      expect(inputs, {
        'u_tx01/I0': ['`mii_tx_clk[0]`'],
        'u_tx01/I1': ['`mii_tx_clk[1]`'],
        'u_tx23/I0': ['`mii_tx_clk[2]`'],
        'u_tx23/I1': ['`mii_tx_clk[3]`'],
      });
      final mux = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.clockMuxUnconstrained,
      );
      expect(mux.extra['clocks'], ['clk_125', 'clk_25']);
      expect(mux.message, startsWith('BUFGMUX `u_gmux` selects between'));
    });

    List<String> m2(String extra) => summarize(
      run('mii_clocks', [tclFile('mii_clocks.xdc', '$_miiClocks$extra')]),
    ).where((s) => s.contains('|25')).toList();

    test('m2: a set_clock_groups between the input clocks covers it', () {
      expect(
        m2(
          'set_clock_groups -physically_exclusive -group clk_125 '
          '-group clk_25\n',
        ),
        isEmpty,
      );
      expect(
        m2(
          'set_clock_groups -asynchronous '
          '-group [get_clocks clk_125] -group [get_clocks clk_25]\n',
        ),
        isEmpty,
      );
    });

    test('m2: one generated clock per input, physically exclusive, covers '
        'it; without the group it does not', () {
      const generated =
          'create_generated_clock -name g125 -divide_by 1 '
          '-source [get_pins u_gmux/I0] [get_pins u_gmux/O]\n'
          'create_generated_clock -name g25 -divide_by 1 -add '
          '-master_clock clk_25 -source [get_pins u_gmux/I1] '
          '[get_pins u_gmux/O]\n';
      expect(
        m2(
          '${generated}set_clock_groups -physically_exclusive -group g125 '
          '-group g25\n',
        ),
        isEmpty,
      );
      expect(m2(generated), ['clock-mux-unconstrained|mii_clocks.sv|25']);
    });

    test('m2: false paths count only when they go both ways', () {
      const oneWay =
          'set_false_path -from [get_clocks clk_125] -to [get_clocks clk_25]\n';
      const back =
          'set_false_path -from [get_clocks clk_25] -to [get_clocks clk_125]\n';
      expect(m2(oneWay), ['clock-mux-unconstrained|mii_clocks.sv|25']);
      expect(m2('$oneWay$back'), isEmpty);
    });

    test('m1: a clock group LintCrux cannot resolve still gives one finding '
        'per pin, with the note', () {
      final findings = run('mii_clocks', [
        tclFile(
          'mii_clocks.xdc',
          '${fixtureText('mii_clocks.xdc')}'
              'set_clock_groups -asynchronous '
              '-group [get_clocks -of_objects [get_pins u_gmux/O]]\n',
        ),
      ]);
      // Which clock reaches a pin does not depend on a clock group; only the
      // check of m2, which needs the group, is left out.
      expect(summarize(findings), [
        'clock-coverage-incomplete|mii_clocks.xdc|4',
        'clock-mux-unclocked-input|mii_clocks.sv|17',
        'clock-mux-unclocked-input|mii_clocks.sv|17',
        'clock-mux-unclocked-input|mii_clocks.sv|18',
        'clock-mux-unclocked-input|mii_clocks.sv|18',
      ]);
      final note = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.clockCoverageIncomplete,
      );
      expect(note.message, contains('mii_clocks.xdc:4'));
      expect(note.message, contains('-of_objects'));
      expect(note.message, isNot(contains('which clock reaches')));
    });

    test('m1: declaring the four pins clears them and leaves the tree '
        'unrelated', () {
      final findings = run('mii_clocks', [
        tclFile(
          'mii_clocks.xdc',
          '$_miiClocks'
              'create_clock -period 40 -name tx0 [get_ports {mii_tx_clk[0]}]\n'
              'create_clock -period 40 -name tx1 [get_ports {mii_tx_clk[1]}]\n'
              'create_clock -period 40 -name tx2 [get_ports {mii_tx_clk[2]}]\n'
              'create_clock -period 40 -name tx3 [get_ports {mii_tx_clk[3]}]\n'
              'set_clock_groups -physically_exclusive -group clk_125 '
              '-group clk_25\n',
        ),
      ]);
      // Each BUFGMUX of the tree now selects between clocks nothing relates.
      expect(summarize(findings), [
        'clock-mux-unconstrained|mii_clocks.sv|17',
        'clock-mux-unconstrained|mii_clocks.sv|18',
        'clock-mux-unconstrained|mii_clocks.sv|19',
      ]);
    });
  });

  group('more_clocks.sv', () {
    test('n1: two clocks in logic, n2: a divided clock; the MMCM output and '
        'the control are silent', () {
      final findings = run('more_clocks', [
        tclFile('more.sdc', _moreClocks),
      ]);
      expect(summarize(findings), [
        'multiple-clocks|more_clocks.sv|13',
        'no-clock|more_clocks.sv|18',
      ]);
      final multiple = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.multipleClocks,
      );
      expect(multiple.extra['clocks'], ['clk_a', 'clk_b']);
      final divided = findings.singleWhere(
        (f) => f.ruleId == ConstraintRuleIds.noClock,
      );
      expect(divided.message, contains('the output of register `div`'));
      expect(divided.message, contains('create_generated_clock'));
      expect(
        divided.extra.containsKey(MergeKey.rawKey),
        isFalse,
        reason: 'a register output is no clock checkrtl names',
      );
    });

    test('n1: a clock group or both-way false paths relate the clocks', () {
      List<String> n1(String extra) => summarize(
        run('more_clocks', [tclFile('more.sdc', '$_moreClocks$extra')]),
      ).where((s) => s.startsWith('multiple-clocks')).toList();
      expect(
        n1('set_clock_groups -asynchronous -group clk_a -group clk_b\n'),
        isEmpty,
      );
      expect(n1('set_clock_groups -asynchronous -group clk_a\n'), isEmpty);
      expect(
        n1('set_false_path -from [get_clocks clk_a] -to [get_clocks clk_b]\n'),
        ['multiple-clocks|more_clocks.sv|13'],
      );
    });

    test('n2: a generated clock on the divider register declares it', () {
      final findings = run('more_clocks', [
        tclFile(
          'more.sdc',
          '$_moreClocks'
              'create_generated_clock -name div_clk -source [get_ports clk_a] '
              '-divide_by 2 [get_pins div_reg/Q]\n',
        ),
      ]);
      expect(summarize(findings), ['multiple-clocks|more_clocks.sv|13']);
    });

    test('n3: without clk_in the flop behind the MMCM and the BUFG is '
        'traced back to the port', () {
      final findings = run('more_clocks', [
        tclFile(
          'more.sdc',
          'create_clock -name clk_a -period 10 [get_ports clk_a]\n'
              'create_clock -name clk_b -period 8 [get_ports clk_b]\n'
              'set_clock_groups -asynchronous -group clk_a -group clk_b\n'
              'create_generated_clock -name div_clk -source [get_ports clk_a] '
              '-divide_by 2 [get_pins div_reg/Q]\n',
        ),
      ]);
      final f = findings.single;
      expect(f.ruleId, ConstraintRuleIds.noClock);
      expect(f.declaration?.line, 24);
      expect(f.message, contains('port `clk_in`'));
      expect(f.extra[MergeKey.rawKey], 'unconstrained/clock:clk_in');
    });
  });

  group('gated_clocks.sv: clocks gated through a multiplexed enable', () {
    test('g1 to g3 silent, g4 a multiplexer between clk_a and div', () {
      final findings = run('gated_clocks', [
        tclFile(
          'gated.sdc',
          'create_clock -name clk_a -period 10 '
              '[get_ports clk_a]\n',
        ),
      ]);
      // g4: the `assign dmux = sel ? clk_a : div;` of line 41.
      expect(summarize(findings), ['clock-mux-in-fabric|gated_clocks.sv|41']);
      final f = findings.single;
      expect(f.extra['mux_inputs'], ['`clk_a`', '`div`']);
      expect(f.extra['mux_select'], ['`sel`']);
    });
  });

  group('mmcm_clocks.sv: clocks an MMCM derives', () {
    const mmcmClocks =
        'create_clock -name clk_in -period 10 [get_ports clk_in]\n'
        'create_clock -name clk_b -period 8 [get_ports clk_b]\n';
    List<ConstraintFinding> mmcm(String extra) =>
        run('mmcm_clocks', [tclFile('mmcm.xdc', '$mmcmClocks$extra')]);
    List<String> p(String extra) => summarize(mmcm(extra));

    test('p1 and p2: each BUFGMUX between clocks nothing relates, named as '
        'Vivado names them', () {
      final findings = mmcm('');
      expect(summarize(findings), [
        'clock-mux-unconstrained|mmcm_clocks.sv|33',
        'clock-mux-unconstrained|mmcm_clocks.sv|37',
      ]);
      final byMux = {
        for (final f in findings) f.extra['clock_mux']: f.extra['clocks'],
      };
      expect(byMux, {
        'u_mux': ['clk_out1_clk_wiz_0', 'clk_out2_clk_wiz_0'],
        'u_mux_b': ['clk_b', 'clk_out1_clk_wiz_0'],
      });
    });

    test('p1: a clock group in Vivado names for the derived clocks covers '
        'it', () {
      expect(
        p(
          'set_clock_groups -logically_exclusive '
          '-group clk_out1_clk_wiz_0 -group clk_out2_clk_wiz_0\n',
        ),
        ['clock-mux-unconstrained|mmcm_clocks.sv|37'],
      );
      expect(
        p(
          'set_clock_groups -logically_exclusive '
          '-group [get_clocks clk_out1*] -group [get_clocks clk_out2*]\n',
        ),
        ['clock-mux-unconstrained|mmcm_clocks.sv|37'],
      );
    });

    test('p1: the derived clocks by MMCM pin cover it too', () {
      expect(
        p(
          'set_clock_groups -physically_exclusive '
          '-group [get_clocks u_wiz/u_mmcm/CLKOUT0] '
          '-group [get_clocks u_wiz/u_mmcm/CLKOUT1]\n',
        ),
        ['clock-mux-unconstrained|mmcm_clocks.sv|37'],
      );
    });

    test('p2: -include_generated_clocks brings in the derived clocks', () {
      expect(
        p(
          'set_clock_groups -asynchronous '
          '-group [get_clocks -include_generated_clocks clk_in] '
          '-group [get_clocks clk_b]\n',
        ),
        ['clock-mux-unconstrained|mmcm_clocks.sv|33'],
      );
      // Without it the group holds clk_in alone, which reaches no BUFGMUX.
      expect(p('set_clock_groups -asynchronous -group clk_in -group clk_b\n'), [
        'clock-mux-unconstrained|mmcm_clocks.sv|33',
        'clock-mux-unconstrained|mmcm_clocks.sv|37',
      ]);
    });

    test('the derived clocks are handed out by every name they can be '
        'written by', () {
      Set<String>? names;
      checkClockCoverage(
        module: flatModule('mmcm_clocks'),
        files: [tclFile('mmcm.xdc', mmcmClocks)],
        onDerivedClockNames: (n) => names = n,
      );
      // The MMCM's CLKOUT0 and CLKOUT1 (lines 15 and 16), by pin, by the net
      // on the pin with its hierarchy, and as Vivado names the clock.
      expect(
        names,
        containsAll(<String>[
          'u_wiz/u_mmcm/CLKOUT0',
          'u_wiz/u_mmcm/CLKOUT1',
          'u_wiz/clk_out1_clk_wiz_0',
          'u_wiz/clk_out2_clk_wiz_0',
          'clk_out1_clk_wiz_0',
          'clk_out2_clk_wiz_0',
        ]),
      );
      // The declared clocks are not among them.
      expect(names, isNot(contains('clk_in')));
      expect(names, isNot(contains('clk_b')));
    });

    test('a group naming no clock LintCrux knows: the note, and no relation '
        'judged', () {
      final findings = mmcm(
        'set_clock_groups -asynchronous -group clk_out9 -group clk_b\n',
      );
      expect(summarize(findings), ['clock-coverage-incomplete|mmcm.xdc|3']);
      expect(findings.single.message, contains('`clk_out9`'));
    });
  });

  test('a design past the walk limit gets only the note', () {
    final findings = checkClockCoverage(
      module: flatModule('i60_clocks'),
      files: [tclFile('i60_clocks.sdc', fixtureText('i60_clocks.sdc'))],
      maxWalkSteps: 3,
    );
    expect(summarize(findings), ['clock-coverage-incomplete|i60_clocks.sdc|1']);
    expect(findings.single.severity, Severity.note);
    expect(findings.single.message, contains('limit of 3 '));
    expect(findings.single.extra['walk_limit'], 3);
  });

  test('the primitive table covers the clock pins of the primitives it '
      'names', () {
    expect(kXilinxClockPrimitives['BUFGMUX']!.clockInputs, ['I0', 'I1']);
    expect(kXilinxClockPrimitives['BUFGCTRL']!.kind, ClockPrimitiveKind.mux);
    expect(kXilinxClockPrimitives['BUFGCE']!.clockInputs, ['I']);
    expect(
      kXilinxClockPrimitives['MMCME2_ADV']!.kind,
      ClockPrimitiveKind.generator,
    );
    expect(kXilinxClockPrimitives['MMCME2_ADV']!.outputs, contains('CLKOUT6'));
    expect(kXilinxClockPrimitives['PLLE2_BASE']!.clockInputs, ['CLKIN1']);
    expect(kXilinxClockPrimitives.containsKey('BUFR'), isFalse);
  });
}
