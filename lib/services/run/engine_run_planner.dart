// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/services/engines/engine_binary_ids.dart';
import 'package:lintcrux/services/engines/engine_language_router.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/parallel_engine_runner.dart';
import 'package:meta/meta.dart';

/// Turns a [LintProject] plus an [EngineRegistry] into the list of
/// (engine, request) pairs a [ParallelEngineRunner] executes.
///
/// This is the run-planning half of what `LintRunNotifier` used to do
/// inline. It lives in `services/` and imports no Flutter, because two
/// callers need it and only one of them has a widget tree:
///
/// - `LintRunNotifier` (features layer, GUI) — reads the engine binary
///   configs out of `AppSettings` and the CLI `--<engine>-path`
///   overrides, then delegates here.
/// - `HeadlessRunner` (`bin/lintcrux.dart`) — has no settings store, so
///   it resolves binaries from `PATH` (or the CLI overrides) and
///   delegates here.
///
/// Keeping one planner is the point: a CI gate that disagrees with the
/// desktop app about *which engines ran against which files* would make
/// the two report different violation counts for the same project, and
/// the whole value of the gate is that it agrees with what the engineer
/// sees locally.
///
/// Routing rules (unchanged from the pre-extraction behavior):
///   - Candidate engines are [engineIdsOverride] when non-empty, else
///     the project's `enabledEngineIds`, else every registered engine
///     except a plugin engine with no plugin configured
///     (`EngineCapabilities.pluginOf`), plus every id in
///     [mandatoryEngineIds] that selection left out.
///   - An engine whose rules are all off by default
///     ([EngineCapabilities.runsOnlyWithEnabledRules]) joins the project
///     selection when the project sets `perEngineOptions.<id>.rules` to
///     anything but an empty list, and is dropped from the "every
///     registered engine" default when it does not.
///   - An engine that checks Liberty files
///     ([EngineCapabilities.readsLibertyFiles]) joins the selection when the
///     project names Liberty files and is dropped from it when it names
///     none; it receives no sources, only the project's Liberty groups.
///   - An engine that checks the sources against Liberty files
///     ([EngineCapabilities.needsLibertyFiles]) is selected by the same
///     rule and routed sources like any other engine.
///   - Every engine routed sources also receives the project's Liberty
///     groups and gate-level inputs (cell lists, tie cells, supply nets);
///     only the engines that read them look.
///   - Each engine receives only the project source files whose
///     effective language is in its
///     [EngineCapabilities.supportedLanguages].
///   - Engines left with zero compatible sources are dropped from the
///     returned pairs but remain visible in
///     [EngineRunPlan.routing] so a caller can report "ran against 0 of
///     N sources".
///   - The request's `language` is the engine's single supported
///     language when it declares exactly one, otherwise the project's
///     declared language.
class EngineRunPlanner {
  /// Creates an [EngineRunPlanner].
  const EngineRunPlanner();

  /// Plans the run for [project] against [registry].
  ///
  /// [binaryConfigFor] resolves the [EngineBinaryConfig] for an engine
  /// id — the seam that keeps `AppSettings` (a features-layer concern)
  /// out of this file. It is asked for the id whose binary the engine
  /// runs ([binaryEngineIdFor]), which is `yosys` for the CDC engine.
  /// [engineIdsOverride], when non-empty, replaces the
  /// project's engine selection. [topModuleOverride], when non-null and
  /// non-empty, replaces the project's `topModule` for this run
  /// (the `--top` flag).
  ///
  /// [mandatoryEngineIds] are the engines the organization's policy
  /// requires on every run. They are **added** to whatever the selection
  /// above produced, never substituted for it: a mandate is a restriction
  /// on the run, and a project or a `--engine` flag that could leave a
  /// mandated engine out would make it a default. The ids the mandate
  /// added, beyond what was already selected, are reported on the plan as
  /// [EngineRunPlan.addedByMandate] so a caller can say why an engine the
  /// project did not ask for ran.
  ///
  /// [unknownEngineIds] on the result reports any id in
  /// [engineIdsOverride], the project's selection or [mandatoryEngineIds]
  /// that the registry does not know, so a caller can fail loudly on
  /// `--engine verlator` instead of running nothing.
  EngineRunPlan plan({
    required LintProject project,
    required EngineRegistry registry,
    required EngineBinaryConfig Function(String engineId) binaryConfigFor,
    List<String> engineIdsOverride = const <String>[],
    List<String> mandatoryEngineIds = const <String>[],
    String? topModuleOverride,
  }) {
    final selected = selectedEngineIds(
      project: project,
      registry: registry,
      engineIdsOverride: engineIdsOverride,
      binaryConfigFor: binaryConfigFor,
    );
    final addedByMandate = <String>[
      for (final id in mandatoryEngineIds)
        if (!selected.contains(id)) id,
    ];
    final requested = <String>[...selected, ...addedByMandate];

    final unknown = <String>[];
    final candidates = <LintEngine>[];
    final libertyEngines = <LintEngine>[];
    // An engine that checks sources against Liberty files, selected by
    // `--engine`, by `enabledEngineIds` or by a mandate when the run names
    // no Liberty file, has nothing to check them against.
    final sourceEnginesWithoutLiberty = <String>[];
    for (final id in requested) {
      final engine = registry.get(id);
      if (engine == null) {
        // Only an explicit `--engine <id>` (or an explicit project
        // `enabledEngineIds` entry) can name an engine the registry does
        // not have; the "every registered engine" default cannot.
        unknown.add(id);
        continue;
      }
      // An engine that reads Liberty files instead of sources has no
      // language routing: it is never "an engine without sources".
      if (engine.capabilities.readsLibertyFiles) {
        libertyEngines.add(engine);
      } else if (engine.capabilities.needsLibertyFiles &&
          !project.hasLibertyFiles) {
        sourceEnginesWithoutLiberty.add(engine.id);
      } else {
        candidates.add(engine);
      }
    }
    final libertyGroups = project.libertyCornerGroups;

    const router = EngineLanguageRouter();
    final routing = router.computeRouting(
      project: project,
      engines: candidates,
    );

    final effectiveTop =
        (topModuleOverride != null && topModuleOverride.isNotEmpty)
        ? topModuleOverride
        : project.topModule;

    final pairs = <EngineRunPair>[];
    for (final engine in candidates) {
      final selection = routing.selectionFor(engine.id);
      if (selection == null || !selection.hasAnySource) continue;
      pairs.add(
        EngineRunPair(
          engine: engine,
          request: LintRunRequest(
            sourceFiles: selection.sourcesUsed,
            sourceLanguages: selection.sourceLanguages,
            droppedSources: selection.sourcesDropped,
            includePaths: project.includePaths,
            defines: project.defines,
            parameters: project.parameters,
            topModule: effectiveTop,
            // An engine that runs another engine's binary (CDC runs Yosys)
            // is configured by that engine's binary settings, so a Custom
            // path and `--yosys-path` reach both from one place.
            binary: binaryConfigFor(binaryEngineIdFor(engine.id)),
            language: selection.requestLanguage,
            options: project.perEngineOptions[engine.id] ?? const {},
            projectRoot: project.rootPath,
            constraintFiles: project.constraintFiles,
            testModePins: project.testModePins,
            // The Yosys check reads them as black boxes before the sources
            // (its cache key covers them), and the gatelevel engine checks
            // the cells against them. Every other engine ignores them.
            libertyGroups: libertyGroups,
            dontUseCellLists: project.dontUseCellLists,
            tieCells: project.tieCells,
            supplyNets: project.supplyNets,
            // A plugin engine (checkrtl in Yosys) gets the host's binary
            // setting beside its own, which names the plugin file.
            hostBinary: switch (engine.capabilities.pluginOf) {
              final String host => binaryConfigFor(host),
              null => null,
            },
          ),
          sourcesUsed: selection.sourcesUsed.length,
          sourcesTotal: selection.sourcesTotal,
        ),
      );
    }

    // An engine that reads Liberty files, selected by `--engine`, by
    // `enabledEngineIds` or by a mandate when the run names no Liberty file,
    // has nothing to check. Planned, it would show as having run clean.
    final withoutLibertyFiles = <String>[
      if (!project.hasLibertyFiles)
        for (final engine in libertyEngines) engine.id,
      ...sourceEnginesWithoutLiberty,
    ];
    for (final engine in libertyEngines) {
      if (!project.hasLibertyFiles) continue;
      pairs.add(
        EngineRunPair(
          engine: engine,
          request: LintRunRequest(
            sourceFiles: const <String>[],
            binary: binaryConfigFor(binaryEngineIdFor(engine.id)),
            language: project.language,
            topModule: effectiveTop,
            options: project.perEngineOptions[engine.id] ?? const {},
            projectRoot: project.rootPath,
            libertyGroups: libertyGroups,
          ),
          sourcesUsed: 0,
          sourcesTotal: project.sourceFiles.length,
        ),
      );
    }

    return EngineRunPlan(
      pairs: List<EngineRunPair>.unmodifiable(pairs),
      routing: routing,
      unknownEngineIds: List<String>.unmodifiable(unknown),
      addedByMandate: List<String>.unmodifiable(addedByMandate),
      enginesWithoutLibertyFiles: List<String>.unmodifiable(
        withoutLibertyFiles,
      ),
    );
  }

  /// Whether [engineId] is a plugin engine (`EngineCapabilities.pluginOf`)
  /// whose binary setting names no plugin file.
  ///
  /// Nothing ships such a plugin, so an engine nobody configured is off: it
  /// is left out of the default selection rather than reported unavailable
  /// on every run of every project. A project, `--engine` or a policy that
  /// names it still gets it, and then a missing plugin is reported.
  static bool _isUnconfiguredPlugin(
    String engineId,
    EngineRegistry registry,
    EngineBinaryConfig Function(String engineId) binaryConfigFor,
  ) {
    final engine = registry.get(engineId);
    if (engine == null || engine.capabilities.pluginOf == null) return false;
    final config = binaryConfigFor(engineId);
    final path = config.path;
    return config.source != EngineBinarySource.custom ||
        path == null ||
        path.isEmpty;
  }

  /// The engine ids a run of [project] selects, before any policy mandate
  /// is added: [engineIdsOverride] when non-empty, else the project's
  /// `enabledEngineIds`, else every registered engine, with the opt-in
  /// rule ([EngineCapabilities.runsOnlyWithEnabledRules]) applied.
  ///
  /// [plan] uses it, and so does anything that describes what a run
  /// selects (the issue reporter's "Engines enabled"), so the description
  /// and the run cannot disagree. [binaryConfigFor], when given, leaves out a
  /// plugin engine nobody configured (`EngineCapabilities.pluginOf`), as
  /// [plan] does; the reporter has no binary settings and omits it. Ids the
  /// registry does not know are kept; [plan] reports them as [EngineRunPlan.unknownEngineIds].
  static List<String> selectedEngineIds({
    required LintProject project,
    required EngineRegistry registry,
    List<String> engineIdsOverride = const <String>[],
    EngineBinaryConfig Function(String engineId)? binaryConfigFor,
  }) {
    if (engineIdsOverride.isNotEmpty) return engineIdsOverride;
    // An engine whose rules are all off by default runs when the project
    // turned one on, and only then, whatever else the project selects.
    // Named in `enabledEngineIds` it is an explicit request and stays. An
    // engine that reads Liberty files follows the same rule with the files
    // as the request.
    final base = project.enabledEngineIds.isEmpty
        ? <String>[
            for (final id in registry.engineIds)
              if ((binaryConfigFor == null ||
                      !_isUnconfiguredPlugin(id, registry, binaryConfigFor)) &&
                  (!_isOptIn(registry, id) || _hasEnabledRules(project, id)) &&
                  (!_readsLiberty(registry, id) || project.hasLibertyFiles))
                id,
          ]
        : project.enabledEngineIds;
    return <String>[
      ...base,
      for (final id in registry.engineIds)
        if (((_isOptIn(registry, id) && _hasEnabledRules(project, id)) ||
                (_readsLiberty(registry, id) && project.hasLibertyFiles)) &&
            !base.contains(id))
          id,
    ];
  }

  /// Whether [id] is an engine that runs only when Liberty files are named:
  /// one that checks them instead of sources, or one that checks the
  /// sources against them.
  static bool _readsLiberty(EngineRegistry registry, String id) {
    final capabilities = registry.get(id)?.capabilities;
    return capabilities != null &&
        (capabilities.readsLibertyFiles || capabilities.needsLibertyFiles);
  }

  /// Whether [id] is an engine whose rules are all off by default.
  static bool _isOptIn(EngineRegistry registry, String id) =>
      registry.get(id)?.capabilities.runsOnlyWithEnabledRules ?? false;

  /// Whether [project] says anything under `perEngineOptions.<id>.rules`
  /// other than an empty list. Whether the value names rules is the
  /// engine's to say: a misspelled name, or a value that is not a list at
  /// all (`"rules": "initial-value"`), runs the engine so it reports
  /// `unknown-rule`, rather than turning the engine off with no message.
  static bool _hasEnabledRules(LintProject project, String id) {
    final rules =
        project.perEngineOptions[id]?[EngineCapabilities.enabledRulesOption];
    return rules != null && !(rules is List && rules.isEmpty);
  }
}

/// The outcome of [EngineRunPlanner.plan].
@immutable
class EngineRunPlan {
  /// Creates an [EngineRunPlan].
  const EngineRunPlan({
    required this.pairs,
    required this.routing,
    required this.unknownEngineIds,
    this.addedByMandate = const <String>[],
    this.enginesWithoutLibertyFiles = const <String>[],
  });

  /// Engines that have at least one compatible source file, paired with
  /// the request each should receive. Feed straight to
  /// [ParallelEngineRunner.runAll].
  final List<EngineRunPair> pairs;

  /// The full routing snapshot, including engines dropped for having no
  /// compatible source files. Drives the "ran against N of M sources"
  /// indicator in the GUI and the corresponding CLI diagnostic line.
  final EngineLanguageRouting routing;

  /// Requested engine ids the registry does not know about. Non-empty
  /// means the caller should fail rather than run a narrower set than
  /// the user asked for.
  final List<String> unknownEngineIds;

  /// Mandated engine ids the project's own selection (or the `--engine`
  /// override) had left out, in mandate order. Empty when no mandate
  /// applied or every mandated engine was already selected. Lets a caller
  /// tell the user why an engine they did not ask for ran.
  final List<String> addedByMandate;

  /// Ids of engines that read Liberty files which were selected (by
  /// `--engine`, `enabledEngineIds` or a mandate) although the run names no
  /// Liberty file. They are left out of [pairs], since an engine with
  /// nothing to check would show as having run clean; a caller says why.
  final List<String> enginesWithoutLibertyFiles;

  /// Ids of engines that were candidates but received zero compatible
  /// source files — e.g. GHDL in a SystemVerilog-only project.
  List<String> get enginesWithoutSources => <String>[
    for (final entry in routing.perEngine.entries)
      if (!entry.value.hasAnySource) entry.key,
  ];
}
