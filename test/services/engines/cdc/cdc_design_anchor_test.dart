// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:path/path.dart' as p;

// A finding about the design as a whole (the summary, the analysis notes)
// cites the declaration of the top module that was analysed, not line 1 of
// the first source file.
//
// The fixture is the two files of the report: aaa.sv declares `other`, which
// is outside the elaborated design, and top2.sv declares `top2`, the top, with
// one always_ff. The netlist is what Yosys wrote for them, recorded
// (top2.yosys.json), so nothing here needs Yosys. The expected line is the
// one the RTL gives: `module top2` is on line 1 of top2.sv.

const _fixture = 'test/fixtures/systemverilog/cdc_design_anchor';

/// A Yosys stand-in that answers the probes and writes [json] where the
/// script asks for it.
class _FakeYosys implements ProcessRunner {
  _FakeYosys(this.json);

  final String json;

  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    Future<void>? cancelSignal,
    String? stdoutFilePath,
    void Function(String line)? onStderrLine,
  }) async {
    if (arguments.length == 1 && arguments.single == '-V') {
      return const ProcessRunResult(
        exitCode: 0,
        stdout: 'Yosys 0.70',
        stderr: '',
      );
    }
    final out = RegExp('write_json "([^"]+)"').firstMatch(arguments.last);
    if (out == null) {
      return const ProcessRunResult(exitCode: 1, stdout: '', stderr: 'no out');
    }
    File(out.group(1)!).writeAsStringSync(json);
    return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
  }
}

String get _recorded =>
    File(p.join(_fixture, 'top2.yosys.json')).readAsStringSync();

void main() {
  late Directory temp;
  late String aaa;
  late String top2;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp = Directory.systemTemp.createTempSync('cdc-design-anchor-');
    aaa = File(
      p.join(_fixture, 'aaa.sv'),
    ).copySync(p.join(temp.path, 'aaa.sv')).path;
    top2 = File(
      p.join(_fixture, 'top2.sv'),
    ).copySync(p.join(temp.path, 'top2.sv')).path;
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  Future<List<Violation>> run(String json) =>
      CdcEngine(
            processRunner: _FakeYosys(json),
            tempDirectory: temp,
          )
          .run(
            LintRunRequest(
              // aaa.sv first, as in the report.
              sourceFiles: <String>[aaa, top2],
              binary: const EngineBinaryConfig.system(),
              language: HdlLanguage.verilog,
              topModule: 'top2',
              projectRoot: temp.path,
            ),
          )
          .toList();

  test(
    'the summary and the notes cite the top module, not the first file',
    () async {
      final violations = await run(_recorded);

      final designLevel = violations
          .where(
            (v) => v.ruleId == 'cdc/summary' || v.ruleId == 'cdc/analysis-note',
          )
          .toList();
      expect(
        designLevel.map((v) => v.ruleId),
        contains('cdc/summary'),
        reason: 'ran: ${violations.map((v) => v.message).join(' | ')}',
      );
      for (final v in designLevel) {
        expect(v.location.file, top2, reason: v.ruleId);
        expect(v.location.line, 1, reason: v.ruleId);
      }
      expect(
        violations.where((v) => v.location.file == aaa),
        isEmpty,
        reason: 'aaa.sv holds `other`, which is not in the elaborated design',
      );
    },
  );

  test('a netlist whose top module has no src cites no file at all', () async {
    final withoutSrc = _recorded.replaceFirst(
      RegExp(r'"src": "top2\.sv:1\.1-7\.10"'),
      '"src_removed": "0"',
    );
    expect(withoutSrc, isNot(_recorded));

    final violations = await run(withoutSrc);

    final summary = violations.singleWhere((v) => v.ruleId == 'cdc/summary');
    expect(summary.location.file, isEmpty);
    expect(violations.where((v) => v.location.file == aaa), isEmpty);
  });

  test('an absolute src, as the built-in reader writes it, is kept', () async {
    final absolute = _recorded.replaceFirst(
      '"top2.sv:1.1-7.10"',
      '"$top2:1.1-7.10"',
    );
    final violations = await run(absolute);
    final summary = violations.singleWhere((v) => v.ruleId == 'cdc/summary');
    expect(summary.location.file, top2);
    expect(summary.location.line, 1);
  });

  group('CdcNetlistReader keeps the top module declaration', () {
    test('src is on the kept module, named top2 by name or by attribute', () {
      const reader = CdcNetlistReader();
      final byName = reader.readString(_recorded, topModule: 'top2');
      final byAttribute = reader.readString(_recorded);
      expect(byName.modules['top2']!.attributes['src'], 'top2.sv:1.1-7.10');
      expect(byAttribute.topModule!.attributes['src'], 'top2.sv:1.1-7.10');
    });
  });
}
