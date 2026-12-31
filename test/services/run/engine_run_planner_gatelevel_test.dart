// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/services/engines/default_engine_registry.dart';
import 'package:lintcrux/services/run/engine_run_planner.dart';

// The gatelevel engine checks the sources against the run's Liberty files
// (EngineCapabilities.needsLibertyFiles): selected when Liberty files are
// named, routed sources like any other engine, and reported rather than run
// clean when named explicitly without them.

void main() {
  const planner = EngineRunPlanner();
  final registry = defaultEngineRegistry();
  EngineBinaryConfig binaryFor(String _) => const EngineBinaryConfig.system();

  const design = LintProject(
    name: 'design',
    rootPath: '/repo',
    sourceFiles: <String>['/repo/top.v'],
    topModule: 'top',
    enabledEngineIds: <String>['yosys'],
  );
  final gateLevel = design.copyWith(
    libertyFiles: <String>['/repo/hd_tt.lib'],
    dontUseCellLists: <String>['/repo/drc_exclude.cells'],
    tieCells: <String>['MYTIE*'],
    supplyNets: <String>['VCCIO'],
  );

  EngineRunPlan plan(
    LintProject project, {
    List<String> override = const <String>[],
    List<String> mandate = const <String>[],
  }) => planner.plan(
    project: project,
    registry: registry,
    binaryConfigFor: binaryFor,
    engineIdsOverride: override,
    mandatoryEngineIds: mandate,
  );

  List<String> ids(EngineRunPlan plan) => <String>[
    for (final pair in plan.pairs) pair.engine.id,
  ];

  test('a design without Liberty files never plans it', () {
    final p = plan(design);
    expect(ids(p), <String>['yosys']);
    expect(p.enginesWithoutLibertyFiles, isEmpty);
    // Every registered engine (no enabledEngineIds) leaves it out too.
    final all = plan(design.copyWith(enabledEngineIds: const <String>[]));
    expect(ids(all), isNot(contains('gatelevel')));
  });

  test('Liberty files plan it with the sources, the groups and the '
      'gate-level inputs', () {
    final p = plan(gateLevel);
    expect(ids(p), containsAll(<String>['yosys', 'liberty', 'gatelevel']));
    final pair = p.pairs.singleWhere((x) => x.engine.id == 'gatelevel');
    final request = pair.request;
    expect(request.sourceFiles, <String>['/repo/top.v']);
    expect(request.topModule, 'top');
    expect(request.libertyFiles, <String>['/repo/hd_tt.lib']);
    expect(request.dontUseCellLists, <String>['/repo/drc_exclude.cells']);
    expect(request.tieCells, <String>['MYTIE*']);
    expect(request.supplyNets, <String>['VCCIO']);
    // It runs the Yosys binary setting.
    expect(request.binary, const EngineBinaryConfig.system());
  });

  test('the yosys engine receives the Liberty files it reads', () {
    final yosys = plan(gateLevel).pairs.singleWhere(
      (x) => x.engine.id == 'yosys',
    );
    expect(yosys.request.libertyFiles, <String>['/repo/hd_tt.lib']);
  });

  test('--engine gatelevel without Liberty files is reported, not run', () {
    final p = plan(design, override: const <String>['gatelevel']);
    expect(p.pairs, isEmpty);
    expect(p.enginesWithoutLibertyFiles, <String>['gatelevel']);
    expect(p.unknownEngineIds, isEmpty);
  });

  test('a mandate without Liberty files is reported, not run', () {
    final p = plan(design, mandate: const <String>['gatelevel']);
    expect(ids(p), <String>['yosys']);
    expect(p.enginesWithoutLibertyFiles, <String>['gatelevel']);
  });

  test('a mixed VHDL and SystemVerilog design with Liberty files routes it '
      'every source and drops none', () {
    final p = plan(
      gateLevel.copyWith(
        sourceFiles: <String>['/repo/pkg.sv', '/repo/top.sv', '/repo/io.vhd'],
      ),
    );
    final pair = p.pairs.singleWhere((x) => x.engine.id == 'gatelevel');
    expect(pair.request.sourceFiles, <String>[
      '/repo/pkg.sv',
      '/repo/top.sv',
      '/repo/io.vhd',
    ]);
    // A dropped source would stop the engine with elaboration-failed.
    expect(pair.request.droppedSources, isEmpty);
    expect(p.enginesWithoutSources, isNot(contains('gatelevel')));
  });

  test('selection: the engine joins whenever Liberty files are named', () {
    expect(
      EngineRunPlanner.selectedEngineIds(
        project: gateLevel,
        registry: registry,
      ),
      containsAll(<String>['yosys', 'liberty', 'gatelevel']),
    );
    expect(
      EngineRunPlanner.selectedEngineIds(project: design, registry: registry),
      <String>['yosys'],
    );
  });

  test('capabilities: a source engine that needs Liberty files', () {
    final c = registry.get('gatelevel')!.capabilities;
    expect(c.needsLibertyFiles, isTrue);
    expect(c.readsLibertyFiles, isFalse);
    expect(
      const EngineCapabilities(supportedLanguages: {}).needsLibertyFiles,
      isFalse,
    );
  });
}
