// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/liberty/liberty_engine.dart';
import 'package:lintcrux/services/run/engine_run_planner.dart';

class _SourceEngine implements LintEngine {
  @override
  String get id => 'verilator';
  @override
  String get displayName => id;
  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.verilog, HdlLanguage.systemVerilog},
  );
  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async => '1';
  @override
  Stream<Violation> run(LintRunRequest request) => const Stream.empty();
  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changed,
  ) => const Stream.empty();
  @override
  void cancel() {}
}

void main() {
  const planner = EngineRunPlanner();
  final registry = EngineRegistry(<LintEngine>[
    _SourceEngine(),
    LibertyEngine(),
  ]);
  EngineBinaryConfig binaryFor(String _) => const EngineBinaryConfig.system();

  const design = LintProject(
    name: 'design',
    rootPath: '/repo',
    sourceFiles: <String>['/repo/top.sv'],
  );

  List<String> planned(LintProject project, {List<String>? override}) =>
      <String>[
        for (final pair
            in planner
                .plan(
                  project: project,
                  registry: registry,
                  binaryConfigFor: binaryFor,
                  engineIdsOverride: override ?? const <String>[],
                )
                .pairs)
          pair.engine.id,
      ];

  test('a project without Liberty files never plans the liberty engine', () {
    expect(planned(design), <String>['verilator']);
    final plan = planner.plan(
      project: design,
      registry: registry,
      binaryConfigFor: binaryFor,
    );
    // Not even as "an engine without sources": it has no status row at all.
    expect(plan.enginesWithoutSources, isEmpty);
  });

  test('Liberty files plan it, with the groups and no sources', () {
    final project = design.copyWith(
      libertyFiles: <String>['/repo/tt.lib', '/repo/ss.lib'],
      libertyGroups: <String, List<String>>{
        'sram': <String>['/repo/sram.lib'],
      },
    );
    final plan = planner.plan(
      project: project,
      registry: registry,
      binaryConfigFor: binaryFor,
    );
    final liberty = plan.pairs.singleWhere((p) => p.engine.id == 'liberty');
    expect(liberty.request.sourceFiles, isEmpty);
    expect(liberty.request.libertyGroups, <String, List<String>>{
      'default': <String>['/repo/tt.lib', '/repo/ss.lib'],
      'sram': <String>['/repo/sram.lib'],
    });
    expect(liberty.request.libertyFiles, <String>[
      '/repo/tt.lib',
      '/repo/ss.lib',
      '/repo/sram.lib',
    ]);
    // The source engine sees no Liberty files.
    final verilator = plan.pairs.singleWhere(
      (p) => p.engine.id == 'verilator',
    );
    expect(verilator.request.libertyGroups, isEmpty);
  });

  test('a library check with no sources plans only the liberty engine', () {
    const project = LintProject(
      name: 'liberty',
      rootPath: '/repo',
      libertyFiles: <String>['/repo/tt.lib'],
    );
    expect(planned(project), <String>['liberty']);
  });

  test('naming the files runs it whatever enabledEngineIds says', () {
    final project = design.copyWith(
      enabledEngineIds: <String>['verilator'],
      libertyFiles: <String>['/repo/tt.lib'],
    );
    expect(planned(project), <String>['verilator', 'liberty']);
  });

  test('--engine replaces the selection, Liberty files or not', () {
    final project = design.copyWith(libertyFiles: <String>['/repo/tt.lib']);
    expect(planned(project, override: <String>['verilator']), <String>[
      'verilator',
    ]);
    expect(planned(project, override: <String>['liberty']), <String>[
      'liberty',
    ]);
  });

  test('a libertyGroups entry named default joins libertyFiles', () {
    final project = design.copyWith(
      libertyFiles: <String>['/repo/tt.lib'],
      libertyGroups: <String, List<String>>{
        'default': <String>['/repo/ss.lib', '/repo/tt.lib'],
      },
    );
    expect(project.libertyCornerGroups, <String, List<String>>{
      'default': <String>['/repo/tt.lib', '/repo/ss.lib'],
    });
  });
}
