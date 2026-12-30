// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:meta/meta.dart';

/// The central plugin contract for a wrapped lint engine.
///
/// One concrete implementation per engine (Verilator, Verible, Slang,
/// GHDL, Yosys check, Svlint, CDC, Constraints, Netlist, custom regex).
///
/// Plugins do *not* evaluate rules — they wrap an existing engine
/// subprocess, parse its output, and emit normalized [Violation]
/// objects.
abstract class LintEngine {
  /// Stable identifier — appears as the `<engineId>` prefix in every
  /// [Violation.ruleId] this engine produces and in the engine-toggle
  /// UI. Lowercase, ASCII, no spaces (e.g. `"verilator"`).
  String get id;

  /// Human-readable display name (e.g. `"Verilator"`).
  String get displayName;

  /// Detect the installed engine version. Returns `null` if the engine
  /// cannot be found or refuses to run with `--version` (or its
  /// equivalent). Used by the diagnostics panel and the trend store.
  Future<String?> detectVersion(EngineBinaryConfig config);

  /// Run a lint pass over the given project files. Implementations
  /// stream [Violation]s as they parse the engine's output so the UI
  /// can render partial results during long runs (Verilator on a
  /// large SoC project can take 30+ seconds).
  ///
  /// Implementations must propagate cancellation: when the caller
  /// invokes [cancel], the returned stream closes promptly and the
  /// subprocess is killed.
  Stream<Violation> run(LintRunRequest request);

  /// Re-lint only the source files in [changedFiles] (each
  /// a path that appears in `request.sourceFiles`). Engines that
  /// declare [EngineCapabilities.supportsIncrementalPerFile] override
  /// this with a faster subprocess invocation that scopes the work to
  /// the changed files (e.g. Verilator's `--lint-only <files>` over
  /// just the edited file rather than the whole project).
  ///
  /// The default implementation falls back to a full [run] using the
  /// same request — safe for engines that don't support incremental
  /// re-runs (Yosys, GHDL). The orchestration layer reads
  /// [EngineCapabilities.supportsIncrementalPerFile] to decide
  /// whether the call is worth making in the first place; engines
  /// that say they support it should produce a meaningfully smaller
  /// workload here.
  ///
  /// Cancellation semantics match [run].
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) {
    return run(request);
  }

  /// Cancel an in-progress run. Idempotent — safe to call when nothing
  /// is running.
  void cancel();

  /// Static declaration of what this engine can do. Consulted by the
  /// engine-routing layer when deciding which engines to invoke for a
  /// given project's [LintRunRequest].
  EngineCapabilities get capabilities;
}

/// An engine that, for some requests, synthesizes the design with Yosys
/// after elaborating it (the `netlist` engine with `netlist/sync-in-srl`
/// on).
///
/// Synthesis takes far longer than elaboration on the same sources, so
/// `ParallelEngineRunner` gives such a run the synthesis budget of
/// `YosysEngineBudget` instead of the elaboration one.
abstract interface class SynthesizingEngine {
  /// Whether running [request] synthesizes the design.
  bool synthesizes(LintRunRequest request);
}

/// One invocation request for a [LintEngine].
@immutable
class LintRunRequest {
  /// Creates a [LintRunRequest].
  const LintRunRequest({
    required this.sourceFiles,
    required this.binary,
    required this.language,
    this.droppedSources = const <String>[],
    this.sourceLanguages = const <String, HdlLanguage>{},
    this.includePaths = const <String>[],
    this.defines = const <String, String>{},
    this.parameters = const <String, String>{},
    this.topModule,
    this.options = const <String, Object?>{},
    this.projectRoot = '',
    this.constraintFiles = const <String>[],
    this.hostBinary,
    this.testModePins = const <String, int>{},
    this.libertyGroups = const <String, List<String>>{},
    this.dontUseCellLists = const <String>[],
    this.tieCells = const <String>[],
    this.supplyNets = const <String>[],
  });

  /// Liberty files as absolute paths, by library group: group name to the
  /// files of its corners in the order given, the first the reference
  /// corner (`LintProject.libertyCornerGroups`). The project's
  /// `libertyFiles` and `--liberty` form the group `default`;
  /// `libertyGroups` and `--liberty-group` the rest.
  ///
  /// The `liberty` engine checks them, comparing files only within one
  /// group; the `gatelevel` engine reads their cells, and the `yosys` engine
  /// reads them as black boxes before the sources. They are not sources: no
  /// language router sees them.
  final Map<String, List<String>> libertyGroups;

  /// Cell list files (one name or `*`/`?` glob per line, `#` comments) whose
  /// cells the `gatelevel` engine reports as `dont_use`, as absolute paths
  /// (`LintProject.dontUseCellLists` with any `--dont-use-list` on top).
  final List<String> dontUseCellLists;

  /// Cell names and globs the `gatelevel` engine treats as tie cells besides
  /// the ones whose Liberty function is a constant (`LintProject.tieCells`
  /// with any `--tie-cell` on top).
  final List<String> tieCells;

  /// Net names and globs the `gatelevel` engine treats as supply nets
  /// besides the Liberty `pg_pin` names (`LintProject.supplyNets` with any
  /// `--supply-net` on top).
  final List<String> supplyNets;

  /// Every Liberty file of every group, in group order, each once.
  List<String> get libertyFiles {
    final seen = <String>{};
    return <String>[
      for (final files in libertyGroups.values)
        for (final file in files)
          if (seen.add(file)) file,
    ];
  }

  /// Test pins held at a constant, port name to 0 or 1
  /// (`LintProject.testModePins` with any `--test-mode` on top). The cdc
  /// and checkrtl engines read them, with any SDC `set_case_analysis` on a
  /// port beneath them, through `heldTestPinsFor`.
  final Map<String, int> testModePins;

  /// The binary setting of the engine a plugin engine loads into
  /// (`EngineCapabilities.pluginOf`): for `checkrtl`, the Yosys binary
  /// setting, while [binary] names the plugin file. `null` for every other
  /// engine.
  final EngineBinaryConfig? hostBinary;

  /// Pin-constraint files (`.pcf`, `.lpf`, `.cst`) the project lists, as
  /// absolute paths.
  ///
  /// Only the `constraints` engine reads them. They are not sources: no
  /// language router and no other engine sees them.
  final List<String> constraintFiles;

  /// Source files passed to the engine.
  final List<String> sourceFiles;

  /// The language the project resolved for each file in [sourceFiles],
  /// keyed by path: the file's declared language, else the one its
  /// extension implies.
  ///
  /// [language] is the request-level answer and is what a per-file linter
  /// needs. An engine that reads files under more than one dialect in one
  /// run (Yosys needs `read_verilog -sv` for a SystemVerilog file and not
  /// for a Verilog one) asks [languageOf] instead. Empty when the caller
  /// built the request by hand, in which case [languageOf] answers
  /// [language] for every file.
  final Map<String, HdlLanguage> sourceLanguages;

  /// Source files the language router excluded for THIS engine, because
  /// the engine does not support their language.
  ///
  /// Carried so an engine can refuse rather than analyse a design it has
  /// only part of. An engine whose analysis is per-file (a linter) can
  /// ignore this; an engine that elaborates a whole design cannot — the
  /// survivors reference modules that were dropped, and the tool reports
  /// a confusing elaboration error instead of the real cause.
  final List<String> droppedSources;

  /// `+incdir+`-style include paths.
  final List<String> includePaths;

  /// `+define+`-style preprocessor defines.
  final Map<String, String> defines;

  /// Top-level parameter overrides, name to value (`LintProject.parameters`
  /// with any `--param` from the command line on top). An engine that
  /// elaborates the design applies them to its top module; one that reads
  /// files without elaborating (Verible, Svlint) has nothing to apply them
  /// to.
  final Map<String, String> parameters;

  /// Optional top module / entity for engines that benefit from
  /// elaboration ordering.
  final String? topModule;

  /// Primary source language. Engines that don't support [language]
  /// should not be invoked at all — the engine-routing layer is
  /// responsible.
  final HdlLanguage language;

  /// Where the engine binary comes from (bundled / system / custom).
  final EngineBinaryConfig binary;

  /// Engine-specific options bag. Keys are engine-defined and
  /// documented per engine; the bag is untyped so the request shape
  /// stays stable as new options land.
  final Map<String, Object?> options;

  /// Absolute root of the project being linted (`LintProject.rootPath`),
  /// or empty when the caller has no project. Engines with a project-level
  /// configuration file (Verible's `.rules.verible_lint`, Svlint's
  /// `.svlint.toml`) look for it here.
  final String projectRoot;

  /// The language to read [path] under: its entry in [sourceLanguages],
  /// else [language].
  HdlLanguage languageOf(String path) => sourceLanguages[path] ?? language;

  /// Returns a copy with overridden fields. Used by the incremental
  /// re-run path to swap [sourceFiles] for the changed subset without
  /// rebuilding the request from scratch.
  LintRunRequest copyWith({
    List<String>? sourceFiles,
    List<String>? droppedSources,
    Map<String, HdlLanguage>? sourceLanguages,
    List<String>? includePaths,
    Map<String, String>? defines,
    Map<String, String>? parameters,
    String? topModule,
    HdlLanguage? language,
    EngineBinaryConfig? binary,
    Map<String, Object?>? options,
    String? projectRoot,
    List<String>? constraintFiles,
    EngineBinaryConfig? hostBinary,
    Map<String, int>? testModePins,
    Map<String, List<String>>? libertyGroups,
    List<String>? dontUseCellLists,
    List<String>? tieCells,
    List<String>? supplyNets,
  }) {
    return LintRunRequest(
      libertyGroups: libertyGroups ?? this.libertyGroups,
      dontUseCellLists: dontUseCellLists ?? this.dontUseCellLists,
      tieCells: tieCells ?? this.tieCells,
      supplyNets: supplyNets ?? this.supplyNets,
      hostBinary: hostBinary ?? this.hostBinary,
      testModePins: testModePins ?? this.testModePins,
      constraintFiles: constraintFiles ?? this.constraintFiles,
      sourceFiles: sourceFiles ?? this.sourceFiles,
      // Must be carried: the incremental re-run path calls
      // `copyWith(sourceFiles: changed)`, and losing the dropped set here
      // would let a whole-design engine analyse a partial design on every
      // re-run while the first run correctly refused.
      droppedSources: droppedSources ?? this.droppedSources,
      // Carried for the same reason: a re-run over the changed subset must
      // still read each file under its own language.
      sourceLanguages: sourceLanguages ?? this.sourceLanguages,
      includePaths: includePaths ?? this.includePaths,
      defines: defines ?? this.defines,
      parameters: parameters ?? this.parameters,
      topModule: topModule ?? this.topModule,
      language: language ?? this.language,
      binary: binary ?? this.binary,
      options: options ?? this.options,
      projectRoot: projectRoot ?? this.projectRoot,
    );
  }
}

/// Thrown by a [LintEngine] when its required binary cannot be found or
/// cannot be invoked.
///
/// Engines surface this as a stream error from [LintEngine.run] (or as a
/// `null` from [LintEngine.detectVersion]) so the orchestration layer can
/// keep the rest of the run going. The exception is not a crash — it is a
/// graceful "this engine is unavailable on this machine" signal whose UI
/// translation is a discoverable diagnostics-panel entry, not a dialog.
///
/// Missing-binary cases come from (a) the configured executable not being
/// on `PATH`, (b) the resolved path being non-executable, or (c) the
/// engine refusing to run `--version` (or its equivalent) with a non-zero
/// exit. Once per-platform bundled binaries ship, a binary missing from
/// the LintCrux distribution becomes a fourth case.
class EngineNotAvailableException implements Exception {
  /// Creates an [EngineNotAvailableException].
  const EngineNotAvailableException({
    required this.engineId,
    required this.reason,
    this.resolvedPath,
    this.cause,
  });

  /// The [LintEngine.id] of the engine that could not be invoked.
  final String engineId;

  /// Human-readable explanation, suitable for the diagnostics panel.
  /// English-only; localization wraps this at the display layer.
  final String reason;

  /// The path the engine resolver tried (if known). Useful for
  /// diagnostics when a custom path is misconfigured.
  final String? resolvedPath;

  /// The underlying error (typically a `ProcessException` from
  /// `Process.run` / `Process.start`), preserved for diagnostics.
  final Object? cause;

  @override
  String toString() {
    final pathStr = resolvedPath != null ? ' (path: $resolvedPath)' : '';
    final causeStr = cause != null ? ': $cause' : '';
    return 'EngineNotAvailableException[$engineId]: $reason$pathStr$causeStr';
  }
}

/// Thrown when a [LintEngine] run exceeds its wall-clock budget and is
/// killed by the [EngineWatchdog].
///
/// A hung or pathologically slow engine (an infinite-loop in the engine
/// on adversarial input, a binary waiting on stdin, a runaway elaboration)
/// must never hang the whole app. The watchdog arms a timer per spawned
/// process; on expiry it cancels the engine — which kills the subprocess —
/// and surfaces this exception as a stream error so the orchestration
/// layer marks the engine failed while the *other* engines keep running.
///
/// This is distinct from [EngineNotAvailableException]: the binary was
/// found and started, it just didn't finish in time. The UI affordance is
/// "this engine timed out; raise the timeout or check the input", not
/// "install this engine".
class EngineTimedOutException implements Exception {
  /// Creates an [EngineTimedOutException].
  const EngineTimedOutException({
    required this.engineId,
    required this.timeout,
  });

  /// The [LintEngine.id] of the engine that exceeded its budget.
  final String engineId;

  /// The wall-clock budget that was exceeded.
  final Duration timeout;

  @override
  String toString() =>
      'EngineTimedOutException[$engineId]: exceeded '
      '${timeout.inMilliseconds}ms wall-clock budget';
}

/// Thrown when a [LintEngine]'s binary ran to completion but the
/// invocation itself failed — the process exited non-zero without
/// producing a single parseable violation.
///
/// This exists to close the **silent false-clean** class: most lint
/// binaries exit non-zero precisely *because* they found violations, so a
/// non-zero exit alone means nothing. But a non-zero exit that yields zero
/// violations means the run never linted anything (a rejected command-line
/// flag, an unreadable source file, a malformed rules spec) — and
/// reporting that as "Completed, 0 violations" can green-light a dirty
/// design. Engines raise this instead; `ParallelEngineRunner` turns it
/// into an `EngineRunPhase.failed` with the [outputExcerpt] visible in the
/// diagnostics panel.
///
/// Distinct from [EngineNotAvailableException] (the binary could not be
/// started at all) and [EngineTimedOutException] (it never finished).
class EngineRunFailedException implements Exception {
  /// Creates an [EngineRunFailedException].
  const EngineRunFailedException({
    required this.engineId,
    required this.exitCode,
    required this.reason,
    this.outputExcerpt = const <String>[],
    this.resolvedPath,
  });

  /// The [LintEngine.id] of the engine whose invocation failed.
  final String engineId;

  /// The process exit code.
  final int exitCode;

  /// Human-readable explanation, suitable for the diagnostics panel.
  /// English-only; localization wraps this at the display layer.
  final String reason;

  /// First lines of the combined stdout/stderr transcript, so the user
  /// sees *why* (e.g. `ERROR: unknown command line flag 'lint_output'`).
  final List<String> outputExcerpt;

  /// The executable that was invoked, when known.
  final String? resolvedPath;

  @override
  String toString() {
    final pathStr = resolvedPath != null ? ' (path: $resolvedPath)' : '';
    final outStr = outputExcerpt.isEmpty ? '' : '\n${outputExcerpt.join('\n')}';
    return 'EngineRunFailedException[$engineId]: $reason$pathStr$outStr';
  }
}

/// Static declaration of what a [LintEngine] supports.
@immutable
class EngineCapabilities {
  /// Creates an [EngineCapabilities].
  const EngineCapabilities({
    required this.supportedLanguages,
    this.supportsIncrementalPerFile = false,
    this.emitsStructuredOutput = false,
    this.supportsAutoFix = false,
    this.supportsConfigFile = false,
    this.cacheable = true,
    this.elaboratesWithYosys = false,
    this.pluginOf,
    this.runsOnlyWithEnabledRules = false,
    this.readsLibertyFiles = false,
    this.needsLibertyFiles = false,
  });

  /// Whether the engine checks the sources against the run's Liberty files
  /// and has nothing to do without them (the `gatelevel` engine).
  ///
  /// `EngineRunPlanner` selects such an engine as it does one that
  /// [readsLibertyFiles]: it joins the selection when the project or the
  /// command line names Liberty files, whether or not `enabledEngineIds`
  /// names it, and is left out of the plan when none is named (and reported
  /// in `EngineRunPlan.enginesWithoutLibertyFiles` when it was named
  /// explicitly). Unlike that engine it receives the sources the language
  /// router gives it, as every other engine does, beside the Liberty groups.
  final bool needsLibertyFiles;

  /// Whether the engine checks the run's Liberty files
  /// ([LintRunRequest.libertyGroups]) and reads no source file (the
  /// `liberty` engine).
  ///
  /// `EngineRunPlanner` gives such an engine no sources and no language
  /// routing: it runs when the project or the command line names Liberty
  /// files, whatever the sources and whether or not the project's
  /// `enabledEngineIds` names it (naming the files is the request), and is
  /// left out of the plan entirely when none is named, so a run without
  /// Liberty files has no status row for it. Only `--engine`, which replaces
  /// the selection for one run, can leave it out while files are named.
  final bool readsLibertyFiles;

  /// The engine whose binary this engine loads into, when the engine is a
  /// plugin rather than a program (`checkrtl` is a Yosys plugin: `yosys`).
  ///
  /// Such an engine's own binary setting names the plugin file, and
  /// [LintRunRequest.hostBinary] carries the host's binary setting. Nothing
  /// ships the plugin, so the engine is off until a plugin is configured:
  /// `EngineRunPlanner` leaves it out of the default selection (every
  /// registered engine) while its binary setting names no file, and runs it
  /// only when a project, `--engine` or a policy names it.
  final String? pluginOf;

  /// The per-engine option that lists the rules a project turned on, for an
  /// engine whose rules are all off by default ([runsOnlyWithEnabledRules]).
  static const String enabledRulesOption = 'rules';

  /// Whether every rule of the engine is off until the project lists it in
  /// `perEngineOptions.<engine>.rules` (the `netlist` engine).
  ///
  /// `EngineRunPlanner` runs such an engine only when that option holds
  /// anything but an empty list, and then whether or not the project's
  /// `enabledEngineIds` names it, so turning a rule on is one line in the
  /// project file. A value that is not a list runs it too, so the engine
  /// can say the value is wrong. With the option absent or an empty list the
  /// engine is left out of the plan entirely: no run, no status row, no
  /// "unavailable" on a machine without its binary. Named
  /// explicitly (`--engine`, an `enabledEngineIds` entry, a mandate) it
  /// runs anyway and says that no rule is enabled.
  final bool runsOnlyWithEnabledRules;

  /// Whether the engine elaborates the whole design with Yosys before it
  /// reports anything (the `yosys`, `cdc`, `constraints` and `netlist`
  /// engines).
  ///
  /// Such an engine streams nothing while Yosys reads a large design, so the
  /// fixed inactivity watchdog every engine gets would stop a healthy run.
  /// `ParallelEngineRunner` gives it a budget that grows with the size of
  /// its sources instead, under the Yosys time limit in Settings, Engines
  /// (see `YosysEngineBudget`).
  final bool elaboratesWithYosys;

  /// Set of [HdlLanguage]s the engine accepts. The engine-routing
  /// layer rejects requests whose `language` is absent here.
  final Set<HdlLanguage> supportedLanguages;

  /// Whether this engine's results may be served from the lint cache.
  ///
  /// The cache key is `(source fingerprints, request config, engine version)`,
  /// which is complete for an engine whose behaviour is fully determined by a
  /// versioned external binary and the files it is handed. It is **not**
  /// complete for an engine with any other input.
  ///
  /// Set this false when either holds:
  ///
  /// * the engine reads a file that is not in `sourceFiles` — a cache key
  ///   blind to that file replays a stale result forever, so the user edits
  ///   the file and nothing happens;
  /// * the analysis lives in Dart rather than in the binary whose version the
  ///   key records, so shipping an improved analysis cannot invalidate
  ///   anything and the improvement is invisible on any warm cache.
  ///
  /// Both are silent failures — the run reports Completed and the numbers are
  /// simply wrong — which is why this is opt-out rather than something a
  /// caller is trusted to reason about per engine.
  final bool cacheable;

  /// Whether the engine supports per-file incremental re-runs (Phase
  /// 2). When `false`, the orchestration layer falls back to
  /// whole-project re-runs.
  final bool supportsIncrementalPerFile;

  /// Whether the engine emits structured output (SARIF or JSON-line)
  /// natively. When `true`, the plugin's parser is the structured-
  /// output parser; when `false`, the plugin parses human-readable
  /// text.
  final bool emitsStructuredOutput;

  /// Whether the engine knows how to produce auto-fixes for the
  /// violations it reports. Today only Verible. Pro tier is
  /// the consumer.
  final bool supportsAutoFix;

  /// Whether the engine has its own configuration file format (e.g.
  /// Verible's `.rules.verible_lint`, Svlint's `.svlint.toml`). When
  /// `true`, the plugin scans the project root for the config file
  /// and surfaces its presence in the engine-config UI.
  final bool supportsConfigFile;
}
