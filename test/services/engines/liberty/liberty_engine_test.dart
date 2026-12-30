// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/engine_binary_ids.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart';
import 'package:lintcrux/services/engines/liberty/liberty_engine.dart';

import 'liberty_fixture_support.dart';

LintRunRequest _request(Map<String, List<String>> groups) => LintRunRequest(
  sourceFiles: const <String>[],
  binary: const EngineBinaryConfig(source: EngineBinarySource.system),
  language: HdlLanguage.systemVerilog,
  libertyGroups: groups,
);

void main() {
  final tt = fixture('fx_tt.lib');
  final ss = fixture('fx_ss.lib');
  final ff = fixture('fx_ff.lib');

  test('identity and capabilities', () {
    final engine = LibertyEngine();
    expect(engine.id, 'liberty');
    expect(engine.displayName, 'Liberty');
    expect(engine.capabilities.cacheable, isFalse);
    expect(engine.capabilities.readsLibertyFiles, isTrue);
    expect(engine.capabilities.elaboratesWithYosys, isFalse);
    // No program to configure in Settings > Engines.
    expect(hasOwnBinary('liberty'), isFalse);
  });

  test('a run with no Liberty files reports nothing', () async {
    final violations = await LibertyEngine()
        .run(_request(const <String, List<String>>{}))
        .toList();
    expect(violations, isEmpty);
  });

  test(
    'the three-corner run gives the oracle as liberty/ violations',
    () async {
      final violations = await LibertyEngine()
          .run(
            _request(<String, List<String>>{
              'default': <String>[tt, ss, ff],
            }),
          )
          .toList();
      expect(
        sorted(<Expected>[
          for (final v in violations)
            (
              rule: v.ruleId.substring('liberty/'.length),
              file: v.location.file,
              line: v.location.line,
            ),
        ]),
        sorted(threeCornerExpected()),
      );
      for (final v in violations) {
        expect(v.engineId, 'liberty');
        expect(v.ruleId, startsWith('liberty/'));
        expect(v.raw.containsKey(Violation.analysisFailedKey), isFalse);
      }
      final nand = violations.singleWhere(
        (v) =>
            v.location.file == ss &&
            v.location.line == lineOf(ss, 'ss-NAND2-B'),
      );
      expect(nand.relatedLocations.single.file, tt);
      expect(nand.relatedLocations.single.line, lineOf(tt, 'tt-NAND2-B'));
      expect(nand.raw['cell'], 'NAND2');
      expect(nand.raw['pin'], 'B');
      expect(nand.raw['liberty_group'], 'default');
    },
  );

  test(
    'an unreadable file is a finding that says the check did not run',
    () async {
      final violations = await LibertyEngine()
          .run(
            _request(<String, List<String>>{
              'default': <String>[fixture('broken.lib')],
            }),
          )
          .toList();
      final failed = violations.singleWhere(
        (v) => v.ruleId == 'liberty/${LibertyRules.parseFailed}',
      );
      expect(failed.raw[Violation.analysisFailedKey], isTrue);
    },
  );

  test('cancel before the result ends the stream with nothing', () async {
    final engine = LibertyEngine();
    final stream = engine.run(
      _request(<String, List<String>>{
        'default': <String>[tt, ss, ff],
      }),
    );
    final collected = <Violation>[];
    final done = stream.listen(collected.add).asFuture<void>();
    await Future<void>.delayed(Duration.zero);
    engine.cancel();
    await done;
    expect(collected, isEmpty);
  });
}
