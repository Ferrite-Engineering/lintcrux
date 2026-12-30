// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The checkrtl report parser on real plugin output.
//
// Every JSON document under test/fixtures/checkrtl/ was written by the
// checkrtl plugin (chipsalliance/uhdm2rtlil at 8c22b051) in Yosys 0.72+19,
// recorded by tool/record_checkrtl_fixtures.sh from the RTL beside it. The
// expected rule, kind, severity and location of each finding are read off
// those documents and the plugin's docs/rules.md, never off this parser.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_report.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

final String _fixtures = p.absolute('test', 'fixtures', 'checkrtl');

CheckrtlReport _report(String name) => CheckrtlReport.parse(
  File(p.join(_fixtures, '$name.json')).readAsStringSync(),
);

/// The resolver of a run from the fixture directory: Yosys ran there and
/// named the files relative to it, as the recording did.
YosysSpanPathResolver _paths(List<String> sources) => YosysSpanPathResolver(
  LintRunRequest(
    sourceFiles: <String>[for (final s in sources) p.join(_fixtures, s)],
    binary: const EngineBinaryConfig.system(),
    language: HdlLanguage.verilog,
    projectRoot: _fixtures,
  ),
);

const SourceLocation _nowhere = SourceLocation(file: '', line: 1, column: 1);

List<Violation> _violations(String name, List<String> sources) {
  final paths = _paths(sources);
  return <Violation>[
    for (final f in _report(name).findings)
      CheckrtlFindingMapper.toViolation(f, paths: paths, fallback: _nowhere),
  ];
}

Violation _one(List<Violation> all, String rule, String kind) =>
    all.singleWhere(
      (v) => v.ruleId == 'checkrtl/$rule' && v.raw['checkrtl.kind'] == kind,
    );

void main() {
  group('CheckrtlReport.parse', () {
    test('reads the rules, clocks and findings of a report', () {
      final report = _report('cdc_two_flop');
      // `-rule clocks` without -sdc: the 13 rules of the group (rules.md).
      expect(report.rules, <String>[
        'cdc', 'cdcbus', 'cdcdup', 'clkdata', 'clkedge', 'clkgate', //
        'looppath', 'rdc', 'reconv', 'rstclk', 'rstglitch', 'rstmix',
        'rstsync',
      ]);
      expect(report.clockCount, 2);
      expect(report.flipFlopBits, 2);
      expect(report.findings, hasLength(1));
      final f = report.findings.single;
      expect(f.rule, 'cdc');
      expect(f.kind, 'single_flop');
      expect(f.severity, 'error');
      expect(f.module, 'cdc_two_flop');
      expect(f.wire, 'q');
      expect(f.src, 'cdc_two_flop.v:10.17-10.18');
      expect(f.sourceSrc, 'cdc_two_flop.v:12.7-12.10');
      expect(f.registerSrc, 'cdc_two_flop.v:14.3-14.36');
      expect(f.pins, <String>[
        'from clock clk_a',
        'to clock clk_b',
        'source a_q',
      ]);
    });

    test('refuses a document that is not a report', () {
      expect(() => CheckrtlReport.parse('[]'), throwsFormatException);
      expect(
        () => CheckrtlReport.parse('{"rules": []}'),
        throwsFormatException,
      );
      expect(() => CheckrtlReport.parse('{'), throwsFormatException);
    });
  });

  group('CheckrtlFindingMapper on recorded reports', () {
    test('a single-flop crossing: rule, severity, location, related', () {
      final v = _violations('cdc_two_flop', <String>['cdc_two_flop.v']).single;
      expect(v.engineId, 'checkrtl');
      expect(v.ruleId, 'checkrtl/cdc');
      expect(v.raw['checkrtl.kind'], 'single_flop');
      expect(v.severity, Severity.error);
      // register_src (the always block), not the declaration.
      expect(
        v.location,
        SourceLocation(
          file: p.join(_fixtures, 'cdc_two_flop.v'),
          line: 14,
          column: 3,
        ),
      );
      // source_src (the launching register), then the declaration.
      expect(v.relatedLocations, <SourceLocation>[
        SourceLocation(
          file: p.join(_fixtures, 'cdc_two_flop.v'),
          line: 12,
          column: 7,
        ),
        SourceLocation(
          file: p.join(_fixtures, 'cdc_two_flop.v'),
          line: 10,
          column: 17,
        ),
      ]);
      expect(v.message, startsWith('cdc_two_flop.q: register in clock clk_b'));
      expect(v.raw[MergeKey.rawKey], 'crossing/reg:cdc_two_flop.q');
      expect(v.raw['path'], 'q');
    });

    test('every clock and reset case of clocks_mix.v, graded as reported', () {
      final all = _violations('clocks_mix', <String>['clocks_mix.v']);
      expect(all, hasLength(7));
      // The report grades these errors (rules.md severity table)...
      expect(_one(all, 'cdc', 'not_held').severity, Severity.error);
      expect(_one(all, 'cdc', 'logic').severity, Severity.error);
      expect(_one(all, 'reconv', 'reconvergence').severity, Severity.error);
      expect(_one(all, 'rstglitch', 'computed').severity, Severity.error);
      expect(_one(all, 'rstsync', 'external').severity, Severity.error);
      // ...and this a warning.
      expect(_one(all, 'cdcdup', 'duplicate').severity, Severity.warning);
    });

    test(
      'a qualified crossing is a warning although the report says error',
      () {
        final report = _report('clocks_mix');
        final raw = report.findings.singleWhere((f) => f.kind == 'qualified');
        expect(raw.severity, 'error', reason: 'the recorded grade');
        final v = _one(
          _violations('clocks_mix', <String>['clocks_mix.v']),
          'cdc',
          'qualified',
        );
        expect(v.severity, Severity.warning);
        expect(v.raw['checkrtl.severity'], 'error');
        expect(v.location.line, 91, reason: 'register_src clocks_mix.v:91.3');
      },
    );

    test('merge keys: crossings and computed resets on their register', () {
      final all = _violations('clocks_mix', <String>['clocks_mix.v']);
      expect(
        _one(all, 'cdc', 'logic').raw[MergeKey.rawKey],
        'crossing/reg:clocks_mix.mixed',
      );
      expect(
        _one(all, 'rstglitch', 'computed').raw[MergeKey.rawKey],
        'reset/reg:clocks_mix.held',
      );
      // Rules no other engine reports carry no key.
      expect(
        _one(all, 'reconv', 'reconvergence').raw,
        isNot(contains(MergeKey.rawKey)),
      );
      expect(
        _one(all, 'cdcdup', 'duplicate').raw,
        isNot(contains(MergeKey.rawKey)),
      );
      expect(
        _one(all, 'rstsync', 'external').raw,
        isNot(contains(MergeKey.rawKey)),
      );
    });

    test('a reset computed from logic, gated or computed, is keyed by the '
        'bit of the register it resets, as the cdc engine keys it', () {
      final all = _violations('arst_extra_slang', <String>['arst_extra.sv']);
      // arst_extra.sv case 3 (line 24): q[0] cleared from rs[1] and the
      // port test_mode; case 4 (line 30): q[1] set from fa and fb.
      final gated = _one(all, 'rstglitch', 'gated');
      expect(gated.location.line, 24);
      expect(gated.raw[MergeKey.rawKey], 'reset/reg:arst_extra.q[0]');
      final computed = _one(all, 'rstglitch', 'computed');
      expect(computed.location.line, 30);
      expect(computed.raw[MergeKey.rawKey], 'reset/reg:arst_extra.q[1]');
      expect(all, hasLength(2));
    });

    test('with test_mode held, the gated reset is not reported', () {
      final all = _violations('arst_extra_held_slang', <String>[
        'arst_extra.sv',
      ]);
      expect(all.single.raw['checkrtl.kind'], 'computed');
      expect(all.single.location.line, 30);
    });

    test('registerName names part of a wire by its bits, all of it bare', () {
      CheckrtlFinding f(int? width, int? lo, int? hi) => CheckrtlFinding(
        rule: 'rstglitch',
        kind: 'computed',
        text: 't',
        wire: 'q',
        width: width,
        lo: lo,
        hi: hi,
      );
      expect(f(3, 1, 1).registerName, 'q[1]');
      expect(f(8, 0, 3).registerName, 'q[3:0]');
      expect(f(3, 0, 2).registerName, 'q');
      expect(f(1, 0, 0).registerName, 'q');
      expect(f(null, null, null).registerName, 'q');
      // Bits the wire does not have: the bare wire, never a made-up name.
      expect(f(3, 2, 5).registerName, 'q');
    });

    test('a finding in a submodule is keyed by its declaring module', () {
      final dup = _one(
        _violations('clocks_mix', <String>['clocks_mix.v']),
        'cdcdup',
        'duplicate',
      );
      expect(dup.raw['module'], 'sync2');
      expect(dup.message, startsWith('sync2.s1: '));
      expect(dup.location.line, 13, reason: 'register_src clocks_mix.v:13.3');
    });

    test('opt-in rules keep their own grade (xctrl is a warning)', () {
      final all = _violations('clocks_mix_optin', <String>['clocks_mix.v']);
      expect(_one(all, 'xctrl', 'unreset_control').severity, Severity.warning);
      // Keyed on the register with no reset, as netlist/unreset-control
      // keys the same register.
      expect(
        _one(all, 'xctrl', 'unreset_control').raw[MergeKey.rawKey],
        'unreset/reg:clocks_mix.req_h',
      );
    });

    test('a yosys-slang location has no range and resolves to the source', () {
      final v = _violations('pkg_cdc_slang', <String>['pkg_cdc.sv']).single;
      expect(v.ruleId, 'checkrtl/cdc');
      // register_src "pkg_cdc.sv:19.3": file:line.col, no range.
      expect(
        v.location,
        SourceLocation(
          file: p.join(_fixtures, 'pkg_cdc.sv'),
          line: 19,
          column: 3,
        ),
      );
      expect(v.raw[MergeKey.rawKey], 'crossing/reg:pkg_cdc.data_b');
    });

    test('a constraint on a missing object has no source and takes the '
        'fallback', () {
      final all = _violations('ghost_clock_sdc', <String>['cdc_two_flop.v']);
      final noObject = _one(all, 'sdc', 'no_object');
      expect(noObject.location, _nowhere);
      expect(noObject.relatedLocations, isEmpty);
      expect(noObject.raw['object'], 'clk_ghost');
      expect(noObject.severity, Severity.error);
      // No signal to name: the message is the plugin's text, which names the
      // SDC line.
      expect(
        noObject.message,
        'clock ghost (ghost_clock.sdc:7) is on `clk_ghost`, which is not in '
        'the design: no signal `clk_ghost` in the top module',
      );
      final unconstrained = _one(all, 'sdc', 'unconstrained');
      expect(unconstrained.location.line, 7, reason: 'src cdc_two_flop.v:7.17');
    });
  });

  group('CheckrtlFindingMapper rules', () {
    CheckrtlFinding finding({
      String rule = 'cdc',
      String kind = 'single_flop',
      String? severity = 'error',
      bool waived = false,
      String src = '',
      String registerSrc = '',
    }) => CheckrtlFinding(
      rule: rule,
      kind: kind,
      text: 't',
      severity: severity,
      module: 'm',
      wire: 'w',
      src: src,
      registerSrc: registerSrc,
      waived: waived,
      waiver: waived ? '(* checkrtl_waive *) on the signal' : '',
    );

    test('severity: info is a note, missing or unknown is an error', () {
      expect(
        CheckrtlFindingMapper.severityOf(finding(severity: 'info')),
        Severity.note,
      );
      expect(
        CheckrtlFindingMapper.severityOf(finding(severity: null)),
        Severity.error,
      );
      expect(
        CheckrtlFindingMapper.severityOf(finding(severity: 'fatal')),
        Severity.error,
      );
    });

    test('a waived crossing is a reviewed-crossing note carrying the reason, '
        'with no merge key', () {
      for (final rule in <String>['cdc', 'cdcbus']) {
        final f = finding(rule: rule, waived: true);
        expect(CheckrtlFindingMapper.severityOf(f), Severity.note);
        final v = CheckrtlFindingMapper.toViolation(
          f,
          paths: _paths(const <String>[]),
          fallback: _nowhere,
        );
        expect(v.ruleId, 'checkrtl/reviewed-crossing');
        expect(v.severity, Severity.note);
        expect(
          v.message,
          'm.w: t. This is a reviewed crossing, accepted with the reason: '
          '(* checkrtl_waive *) on the signal',
        );
        expect(v.raw['review_reason'], '(* checkrtl_waive *) on the signal');
        expect(v.raw['checkrtl.rule'], rule);
        expect(v.raw['waived'], isTrue);
        expect(v.raw.containsKey(MergeKey.rawKey), isFalse);
      }
    });

    test('another waived finding stays under its rule, as a note naming the '
        'waiver', () {
      final f = finding(rule: 'unused', kind: 'unused', waived: true);
      final v = CheckrtlFindingMapper.toViolation(
        f,
        paths: _paths(const <String>[]),
        fallback: _nowhere,
      );
      expect(v.ruleId, 'checkrtl/unused');
      expect(v.severity, Severity.note);
      expect(
        v.message,
        startsWith('Waived in the design ((* checkrtl_waive *)'),
      );
      expect(v.raw['waived'], isTrue);
      expect(v.raw.containsKey('review_reason'), isFalse);
    });

    test('a waived reset finding loses its merge key; the same finding '
        'unwaived keeps it', () {
      expect(
        CheckrtlFindingMapper.mergeKeyOf(
          finding(rule: 'rstglitch', kind: 'computed', waived: true),
        ),
        isNull,
      );
      expect(
        CheckrtlFindingMapper.mergeKeyOf(
          finding(rule: 'rstglitch', kind: 'computed'),
        ),
        'reset/reg:m.w',
      );
    });

    test('several spans joined by | anchor on the first', () {
      final v = CheckrtlFindingMapper.toViolation(
        finding(src: 'a.v:3.1-3.4|b.v:9.2-9.5'),
        paths: _paths(const <String>[]),
        fallback: _nowhere,
      );
      expect(v.location.line, 3);
      expect(v.location.file, p.join(_fixtures, 'a.v'));
    });

    test('a key that breaks the merge grammar is left off', () {
      expect(
        CheckrtlFindingMapper.mergeKeyOf(
          const CheckrtlFinding(
            rule: 'cdc',
            kind: 'k',
            text: 't',
            module: 'a b',
            wire: 'q',
          ),
        ),
        isNull,
      );
      expect(
        CheckrtlFindingMapper.mergeKeyOf(
          const CheckrtlFinding(rule: 'cdc', kind: 'k', text: 't', module: 'm'),
        ),
        isNull,
      );
    });
  });
}
