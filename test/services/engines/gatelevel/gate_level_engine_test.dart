// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_checks.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_engine.dart';
import 'package:lintcrux/services/engines/yosys/yosys_check_engine.dart';
import 'package:path/path.dart' as p;

import 'gate_level_fixture_support.dart';

// The gatelevel engine end to end behind a live Yosys (skipped where none is
// on PATH; Linux CI installs one), and the yosys engine reading the same
// Liberty file. Expected sets are the README's.

final String _dir = p.absolute(gateLevelFixtures);
String _abs(String name) => p.join(_dir, name);

LintRunRequest _request(
  String source, {
  List<String> liberty = const <String>['cells.lib'],
  bool lists = true,
}) => LintRunRequest(
  sourceFiles: <String>[_abs(source)],
  binary: const EngineBinaryConfig.system(),
  language: HdlLanguage.verilog,
  topModule: 'top',
  projectRoot: _dir,
  libertyGroups: <String, List<String>>{
    if (liberty.isNotEmpty)
      'default': <String>[for (final l in liberty) _abs(l)],
  },
  dontUseCellLists: <String>[if (lists) _abs('exclude.cells')],
  tieCells: <String>[if (lists) 'TIEBUF'],
  supplyNets: <String>[if (lists) 'VCCIO'],
);

String _describe(Violation v) =>
    '${v.ruleId.substring('gatelevel/'.length)} ${v.raw['instance']} '
    '${v.raw['pin'] ?? '-'} ${v.location.line}';

void main() {
  final yosys = _yosysOnPath() ? false : 'yosys not on PATH';

  test('top.v gives exactly the README set, at top.v lines', () async {
    final violations = await GateLevelEngine().run(_request('top.v')).toList();
    expect(violations.map(_describe).toSet(), kTopExpected);
    expect(violations, hasLength(kTopExpected.length));
    expect(violations.map((v) => v.location.file).toSet(), {_abs('top.v')});
    expect(violations.every((v) => v.engineId == 'gatelevel'), isTrue);
    expect(
      violations.where((v) => v.raw.containsKey(Violation.analysisFailedKey)),
      isEmpty,
    );
  }, skip: yosys);

  test('mutation proof: without flatten, u_leaf.u_inv is lost', () async {
    final violations = await GateLevelEngine(
      options: const GateLevelCheckOptions(flatten: false),
    ).run(_request('top.v')).toList();
    final got = violations.map(_describe).toSet();
    expect(got, isNot(kTopExpected));
    expect(kTopExpected.difference(got), {
      'input-tied-to-constant u_leaf.u_inv A 5',
    });
  }, skip: yosys);

  test('a powered netlist is one powered-netlist analysis failure', () async {
    final violations = await GateLevelEngine()
        .run(_request('powered.v'))
        .toList();
    expect(violations, hasLength(1));
    final v = violations.single;
    expect(v.ruleId, 'gatelevel/powered-netlist');
    expect(v.raw[Violation.analysisFailedKey], isTrue);
    expect(v.raw['instance'], 'u_inv');
    expect(v.message, contains('VGND'));
  }, skip: yosys);

  test('an unknown cell is an elaboration failure, never a pass', () async {
    final temp = Directory.systemTemp.createTempSync('gatelevel_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final netlist = File(p.join(temp.path, 'unknown.v'))
      ..writeAsStringSync(
        'module top (input a, output y);\n'
        '  XOR9 u_x (.A(a), .Y(y));\n'
        'endmodule\n',
      );
    final violations = await GateLevelEngine()
        .run(
          _request('top.v').copyWith(
            sourceFiles: <String>[netlist.path],
            projectRoot: temp.path,
          ),
        )
        .toList();
    expect(violations, hasLength(1));
    expect(violations.single.ruleId, 'gatelevel/elaboration-failed');
    expect(violations.single.raw[Violation.analysisFailedKey], isTrue);
    expect(violations.single.message, contains('XOR9'));
  }, skip: yosys);

  test(
    'a Liberty file that cannot be read stops the run before Yosys',
    () async {
      final temp = Directory.systemTemp.createTempSync('gatelevel_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final broken = File(p.join(temp.path, 'broken.lib'))
        ..writeAsStringSync('library (x) {\n  cell (A) {\n');
      final violations = await GateLevelEngine()
          .run(
            LintRunRequest(
              sourceFiles: <String>[_abs('top.v')],
              binary: const EngineBinaryConfig.system(),
              language: HdlLanguage.verilog,
              libertyGroups: <String, List<String>>{
                'default': <String>[broken.path],
              },
            ),
          )
          .toList();
      expect(violations, hasLength(1));
      expect(violations.single.ruleId, 'gatelevel/elaboration-failed');
      expect(violations.single.location.file, broken.path);
      expect(violations.single.raw[Violation.analysisFailedKey], isTrue);
    },
  );

  test('a cell list that cannot be read stops the run before Yosys', () async {
    final violations = await GateLevelEngine()
        .run(
          _request('top.v').copyWith(
            dontUseCellLists: <String>[_abs('no_such.cells')],
          ),
        )
        .toList();
    expect(violations.single.ruleId, 'gatelevel/elaboration-failed');
    expect(violations.single.message, contains('no_such.cells'));
  });

  test('no Liberty files or no sources: nothing to do', () async {
    expect(
      await GateLevelEngine()
          .run(_request('top.v', liberty: const <String>[]))
          .toList(),
      isEmpty,
    );
    expect(
      await GateLevelEngine()
          .run(_request('top.v').copyWith(sourceFiles: const <String>[]))
          .toList(),
      isEmpty,
    );
  });

  test('a dropped source is an analysis failure', () async {
    final violations = await GateLevelEngine()
        .run(
          _request('top.v').copyWith(droppedSources: <String>['/x/a.sdc']),
        )
        .toList();
    expect(violations.single.ruleId, 'gatelevel/elaboration-failed');
    expect(violations.single.raw[Violation.analysisFailedKey], isTrue);
  });

  test('capabilities: needs Liberty files, not cacheable, runs Yosys', () {
    final c = GateLevelEngine().capabilities;
    expect(c.needsLibertyFiles, isTrue);
    expect(c.readsLibertyFiles, isFalse);
    expect(c.cacheable, isFalse);
    expect(c.elaboratesWithYosys, isTrue);
    // VHDL is lowered through ghdl, never a dropped source.
    expect(c.supportedLanguages, {
      HdlLanguage.verilog,
      HdlLanguage.systemVerilog,
      HdlLanguage.vhdl,
    });
    expect(GateLevelEngine().id, GateLevelEngine.engineId);
  });

  group('the yosys engine over the Liberty cells', () {
    test('reports the undriven wire and the multiple drivers of top.v, and '
        'nothing the gatelevel engine reports', () async {
      final violations = await YosysCheckEngine()
          .run(_request('top.v'))
          .toList();
      final rules = violations.map((v) => v.ruleId).toList();
      expect(rules, contains('yosys/undriven-wire'));
      expect(rules, contains('yosys/multiple-drivers'));
      expect(
        violations
            .where((v) => v.ruleId == 'yosys/undriven-wire')
            .map((v) => v.message),
        everyElement(contains(r'\w ')),
      );
      expect(rules, isNot(contains('yosys/unknown-module')));
      expect(rules, isNot(contains('yosys/check-not-run')));
    }, skip: yosys);

    test('without the Liberty file Yosys stops on the unknown cells', () async {
      final violations = await YosysCheckEngine()
          .run(_request('top.v', liberty: const <String>[]))
          .toList();
      final rules = violations.map((v) => v.ruleId).toSet();
      expect(rules, isNot(contains('yosys/multiple-drivers')));
      expect(rules, contains('yosys/check-not-run'));
    }, skip: yosys);
  });
}

bool _yosysOnPath() {
  final pathVar = Platform.environment['PATH'] ?? '';
  final exe = Platform.isWindows ? 'yosys.exe' : 'yosys';
  for (final d in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (d.isEmpty) continue;
    if (File('$d${Platform.pathSeparator}$exe').existsSync()) return true;
  }
  return false;
}
