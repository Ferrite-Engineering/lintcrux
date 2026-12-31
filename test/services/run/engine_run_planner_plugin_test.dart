// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// A plugin engine (checkrtl in Yosys) in the run planner: off until its
// plugin is configured, run when named, and handed the host's binary
// setting beside its own.

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/services/engines/default_engine_registry.dart';
import 'package:lintcrux/services/run/engine_run_planner.dart';

void main() {
  const planner = EngineRunPlanner();
  final registry = defaultEngineRegistry();

  const project = LintProject(
    name: 'design',
    rootPath: '/repo',
    sourceFiles: <String>['/repo/top.sv'],
  );

  const yosys = EngineBinaryConfig(
    source: EngineBinarySource.custom,
    path: '/opt/oss-cad-suite/bin/yosys',
  );
  const plugin = EngineBinaryConfig(
    source: EngineBinarySource.custom,
    path: '/opt/checkrtl/checkrtl.so',
  );

  EngineBinaryConfig Function(String) settings({
    EngineBinaryConfig? checkrtl,
  }) =>
      (id) => switch (id) {
        'yosys' => yosys,
        'checkrtl' => checkrtl ?? const EngineBinaryConfig.system(),
        _ => const EngineBinaryConfig.system(),
      };

  List<String> planned(EngineRunPlan plan) => <String>[
    for (final pair in plan.pairs) pair.engine.id,
  ];

  test('with no plugin configured, the default selection leaves it out', () {
    final plan = planner.plan(
      project: project,
      registry: registry,
      binaryConfigFor: settings(),
    );
    expect(planned(plan), isNot(contains('checkrtl')));
    expect(planned(plan), contains('cdc'));
    expect(plan.unknownEngineIds, isEmpty);
  });

  test('a Custom setting with an empty path is still unconfigured', () {
    final plan = planner.plan(
      project: project,
      registry: registry,
      binaryConfigFor: settings(
        checkrtl: const EngineBinaryConfig(
          source: EngineBinarySource.custom,
          path: '',
        ),
      ),
    );
    expect(planned(plan), isNot(contains('checkrtl')));
  });

  test(
    'with a plugin configured it runs, with the Yosys setting beside it',
    () {
      final plan = planner.plan(
        project: project,
        registry: registry,
        binaryConfigFor: settings(checkrtl: plugin),
      );
      final pair = plan.pairs.singleWhere((p) => p.engine.id == 'checkrtl');
      expect(pair.request.binary.path, '/opt/checkrtl/checkrtl.so');
      expect(pair.request.hostBinary?.path, '/opt/oss-cad-suite/bin/yosys');
    },
  );

  test('named by --engine without a plugin, it is planned (and the engine '
      'then reports it unavailable)', () {
    final plan = planner.plan(
      project: project,
      registry: registry,
      binaryConfigFor: settings(),
      engineIdsOverride: const <String>['checkrtl'],
    );
    expect(planned(plan), <String>['checkrtl']);
  });

  test('named by the project or a policy, it is planned', () {
    final named = planner.plan(
      project: const LintProject(
        name: 'design',
        rootPath: '/repo',
        sourceFiles: <String>['/repo/top.sv'],
        enabledEngineIds: <String>['checkrtl'],
      ),
      registry: registry,
      binaryConfigFor: settings(),
    );
    expect(planned(named), <String>['checkrtl']);
    final mandated = planner.plan(
      project: project,
      registry: registry,
      binaryConfigFor: settings(),
      mandatoryEngineIds: const <String>['checkrtl'],
    );
    expect(planned(mandated), contains('checkrtl'));
  });

  test('other engines get no host binary', () {
    final plan = planner.plan(
      project: project,
      registry: registry,
      binaryConfigFor: settings(checkrtl: plugin),
    );
    for (final pair in plan.pairs) {
      if (pair.engine.id == 'checkrtl') continue;
      expect(pair.request.hostBinary, isNull, reason: pair.engine.id);
    }
  });
}
