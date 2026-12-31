// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The desktop app's run (LintRunNotifier.runAll) gives the same answer as the
// headless binary for an svlint parse error another engine parsed: the store
// the table and inspector read holds the note, with the recorded output of
// real engines (test/fixtures/cross_engine/svlint_parse_limitation).

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/features/run/providers/lint_run_notifier.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/engine_registry_provider.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';
import 'package:lintcrux/services/violations/violation_store_provider.dart';

import '../../../support/svlint_parse_limitation_fixture.dart';
import '../../../support/telemetry_test_store.dart';

void main() {
  late Directory tmp;
  late String root;
  late Map<String, String> src;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_parse_limit_gui_');
    root = tmp.path;
    src = copyParseLimitationSources(root);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<InMemoryViolationStore> runDesktop(
    String caseName,
    List<String> engines,
  ) async {
    final store = InMemoryViolationStore();
    final container = ProviderContainer(
      overrides: [
        ...telemetryDeclinedOverrides(),
        engineRegistryProvider.overrideWithValue(
          EngineRegistry([
            for (final id in kRecordedEngineIds)
              RecordedEngine(
                id,
                findings: (_) => recordedFindings(caseName, id, root),
              ),
          ]),
        ),
        violationStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(lintRunProvider.notifier)
        .runAll(
          LintProject(
            name: 'design',
            rootPath: root,
            sourceFiles: <String>[src[kParseLimitationCases[caseName]!]!],
            enabledEngineIds: engines,
          ),
        );
    return store;
  }

  test('`inside` in a generate-if condition is a note in the table', () async {
    final store = await runDesktop('inside_generate_if', kRecordedEngineIds);
    final v = store.byEngineOf('svlint').single;
    expect(v.ruleId, 'svlint/parse-limitation');
    expect(v.severity, Severity.note);
    expect(v.raw['parsed_by'], <String>['slang', 'verible', 'verilator']);
    expect(store.bySeverity[Severity.error], isNull);
  });

  test('svlint alone keeps the error', () async {
    final store = await runDesktop('resetall_header', <String>['svlint']);
    final v = store.byEngineOf('svlint').single;
    expect(v.ruleId, 'svlint/parse_error');
    expect(v.severity, Severity.error);
  });
}
