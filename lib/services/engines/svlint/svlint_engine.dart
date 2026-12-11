// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';

import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/bundled_binary_resolver.dart';
import 'package:lintcrux/services/engines/engine_run_context.dart';
import 'package:lintcrux/services/engines/process_runner.dart';
import 'package:lintcrux/services/engines/svlint/svlint_default_ruleset.dart';
import 'package:lintcrux/services/engines/svlint/svlint_exclude_paths.dart';
import 'package:lintcrux/services/engines/svlint/svlint_parser.dart';
import 'package:path/path.dart' as p;

/// LintCrux [LintEngine] wrapper around `svlint`.
///
/// Svlint is the lightweight SystemVerilog linter from the dalance/svlint
/// project — focused on the synthesizable subset, configured via a
/// project-root `.svlint.toml` file. It has no structured output mode, so
/// the engine runs it with its default report and parses the rustc-style
/// block svlint prints per finding (see [SvlintParser]). No output flag is
/// passed: `--oneline` and `--github-actions` both drop the rule name, and
/// an option svlint does not know makes it exit 2 without linting anything.
///
/// `.svlint.toml` detection: when the project root
/// ([LintRunRequest.projectRoot]) contains a `.svlint.toml`, the engine
/// adds `--config <path>` so svlint applies the project's rule selection
/// even to sources that live outside the root. Overridden when the caller
/// sets `configPath` in [LintRunRequest.options].
///
/// No `.svlint.toml`: svlint would enable every rule it has, contradictory
/// ones included, so the engine hands it [kSvlintDefaultRuleset] (svlint's
/// own `simsynth` functional set) as `--config`. Anything the user supplied
/// wins unchanged: the project's file, one in a parent directory (which
/// svlint finds by searching upward), `configPath`, a `--config` in the
/// extra arguments, or `SVLINT_CONFIG`.
///
/// svlint skips a file that its configuration's `exclude_paths` names, but
/// LintCrux hands it every source by name, so the engine honors that list
/// itself: a source the list names is left out of the run
/// ([lintedSources]). When it names every source, svlint would lint
/// nothing, and the engine reports an [EngineRunFailedException] instead of
/// a clean run.
///
/// Svlint exits 0 on a clean run, 1 when a rule failed, and 2 when the
/// invocation itself failed (an unknown option, a source it could not
/// open). A non-zero exit that produced no parsed finding is therefore a
/// run that linted nothing, and the engine reports it as an
/// [EngineRunFailedException] rather than as a clean result.
///
/// Binary resolution follows the standard
/// custom → bundled → PATH chain. Missing-binary cases surface as
/// [EngineNotAvailableException].
class SvlintEngine implements LintEngine {
  /// Creates a [SvlintEngine].
  SvlintEngine({
    this.runner = const SystemProcessRunner(),
    this.projectRoot = '',
    this.bundledBinaryResolver = const BundledBinaryResolver(),
  });

  /// The process runner. Tests inject a fake; production uses
  /// [SystemProcessRunner].
  final ProcessRunner runner;

  /// Fallback project root, used to resolve relative paths in engine
  /// output and to discover `.svlint.toml` when a request carries no
  /// [LintRunRequest.projectRoot].
  final String projectRoot;

  /// Bundled-binary resolver consulted when [EngineBinaryConfig.source]
  /// is [EngineBinarySource.bundled].
  final BundledBinaryResolver bundledBinaryResolver;

  /// How many non-blank output lines an [EngineRunFailedException] quotes.
  static const int _kOutputExcerptLines = 10;

  LintProcess? _process;

  @override
  String get id => 'svlint';

  @override
  String get displayName => 'Svlint';

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {
      HdlLanguage.systemVerilog,
      HdlLanguage.verilog,
    },
    supportsConfigFile: true,
    // Svlint is per-file and could in principle support
    // incremental re-runs (it has no project-wide analysis), but
    // we hold its capability flag at the default `false` until
    // its per-rule output handling has been confirmed to behave
    // correctly under partial-file invocation. Revisit when the
    // incremental flow has accumulated production usage.
  );

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async {
    final exe = _resolveExecutable(config);
    try {
      final proc = await runner.start(exe, const ['--version']);
      final output = await collectProcessOutput(
        proc,
        engineId: id,
        executable: exe,
      );
      if (output.exitCode != 0) return null;
      final candidate = <String>[
        ...output.stdout,
        ...output.stderr,
      ].firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
      return candidate.isEmpty ? null : candidate.trim();
    } on ProcessException {
      return null;
    } on EngineNotAvailableException {
      return null;
    } on EngineRunFailedException {
      return null;
    }
  }

  @override
  Stream<Violation> run(LintRunRequest request) async* {
    final exe = _resolveExecutable(request.binary);
    final root = engineRootPath(request, configuredRoot: projectRoot);
    final configPath = _configPathFor(request);
    final sources = lintedSources(request, configPath: configPath, root: root);
    if (sources.isEmpty && request.sourceFiles.isNotEmpty) {
      // Every source matched exclude_paths. Reporting "Completed, 0
      // violations" would claim svlint checked files it never saw.
      throw EngineRunFailedException(
        engineId: id,
        exitCode: -1,
        reason:
            'every source file matches exclude_paths in $configPath, so '
            'svlint linted nothing',
        resolvedPath: exe,
      );
    }
    // Written for this run only; a default set is never left behind to be
    // mistaken for a project file.
    final defaultDir = configPath == null && !_userSuppliesConfig(request, root)
        ? _writeDefaultRuleset()
        : null;
    final args = _buildArgs(
      request,
      defaultDir == null ? configPath : p.join(defaultDir.path, _kDefaultFile),
      sources,
    );
    try {
      yield* _runWith(exe, root, request, args);
    } finally {
      if (defaultDir != null) {
        try {
          defaultDir.deleteSync(recursive: true);
        } on FileSystemException {
          // Best effort: it is in the system temp directory.
        }
      }
    }
  }

  static const String _kDefaultFile = 'svlint-default.toml';

  Directory _writeDefaultRuleset() {
    final dir = Directory.systemTemp.createTempSync('lintcrux-svlint-');
    File(p.join(dir.path, _kDefaultFile)).writeAsStringSync(
      kSvlintDefaultRuleset,
    );
    return dir;
  }

  /// Whether svlint will find a configuration without being handed one:
  /// `SVLINT_CONFIG`, a `--config` or `-c` among the extra arguments, or a
  /// `.svlint.toml` in a directory above [root], which svlint searches
  /// upward for.
  bool _userSuppliesConfig(LintRunRequest request, String root) {
    final env = Platform.environment['SVLINT_CONFIG'];
    if (env != null && env.isNotEmpty) return true;
    final extra = <String>[
      ...request.binary.extraArgs,
      ...engineStringListOption(request, kExtraOptionsKey),
    ];
    for (final a in extra) {
      if (a == '-c' || a == '--config' || a.startsWith('--config=')) {
        return true;
      }
    }
    if (root.isEmpty) return false;
    var dir = p.dirname(p.absolute(root));
    while (true) {
      if (File(p.join(dir, '.svlint.toml')).existsSync()) return true;
      final parent = p.dirname(dir);
      if (parent == dir) return false;
      dir = parent;
    }
  }

  Stream<Violation> _runWith(
    String exe,
    String root,
    LintRunRequest request,
    List<String> args,
  ) async* {
    final parser = SvlintParser(rootPath: root);

    final LintProcess proc;
    try {
      proc = await runner.start(exe, args, workingDirectory: root);
    } on ProcessException catch (e) {
      throw EngineNotAvailableException(
        engineId: id,
        reason: 'could not start "$exe": ${e.message}',
        resolvedPath: exe,
        cause: e,
      );
    }
    _process = proc;

    // Svlint prints its report on stdout and its own errors on stderr.
    // Drain both so the pipe doesn't stall, and read both to end-of-file,
    // not to the exit: findings that land after it would otherwise parse as
    // a clean run.
    final CapturedProcessOutput output;
    try {
      output = await collectProcessOutput(
        proc,
        engineId: id,
        executable: exe,
      );
    } finally {
      _process = null;
    }
    final lines = <String>[...output.stdout, ...output.stderr];
    final violations = parser.parse(lines);

    // False-clean guard, the same contract as the Verilator and Verible
    // engines. Exit 1 always comes with at least one `Fail:` block, so a
    // non-zero exit with nothing parsed means svlint rejected the
    // invocation or a source file and linted nothing. Reporting that as
    // "Completed, 0 violations" is the defect this guard exists to stop.
    if (output.exitCode != 0 && violations.isEmpty) {
      final nonBlank = lines
          .where((l) => l.trim().isNotEmpty)
          .toList(growable: false);
      // svlint's own errors start `Error:`; its argument parser's start
      // `error:`.
      final error = nonBlank.firstWhere(
        (l) => l.trimLeft().toLowerCase().startsWith('error'),
        orElse: () => '',
      );
      throw EngineRunFailedException(
        engineId: id,
        exitCode: output.exitCode,
        reason: error.isNotEmpty
            ? error.trim()
            : nonBlank.isEmpty
            ? 'exited ${output.exitCode} with no output'
            : 'exited ${output.exitCode} without reporting a finding',
        outputExcerpt: nonBlank.take(_kOutputExcerptLines).toList(),
        resolvedPath: exe,
      );
    }

    for (final v in violations) {
      yield v;
    }
  }

  @override
  void cancel() {
    final p = _process;
    if (p != null) {
      p.kill();
    }
  }

  /// Whether [root] (the request's project root, else the constructor's
  /// [projectRoot]) contains a `.svlint.toml` config file. Public for
  /// tests; production callers shouldn't need this.
  bool projectHasConfigFile([String? root]) => resolveConfigPath(root) != null;

  /// Returns the absolute `.svlint.toml` path in [root] (the request's
  /// project root, else the constructor's [projectRoot]), or `null` if not
  /// present. Used by [_buildArgs] to populate the `--config` flag and
  /// exposed for tests / diagnostics.
  String? resolveConfigPath([String? root]) {
    final dir = (root != null && root.isNotEmpty) ? root : projectRoot;
    if (dir.isEmpty) return null;
    final path = dir.endsWith('/') ? '$dir.svlint.toml' : '$dir/.svlint.toml';
    return File(path).existsSync() ? path : null;
  }

  String _resolveExecutable(EngineBinaryConfig config) {
    switch (config.source) {
      case EngineBinarySource.custom:
        return config.path ?? 'svlint';
      case EngineBinarySource.bundled:
        return bundledBinaryResolver.resolve(id) ?? 'svlint';
      case EngineBinarySource.system:
        return 'svlint';
    }
  }

  /// The configuration svlint is given: the `configPath` option when set,
  /// else the project root's `.svlint.toml`, else none.
  String? _configPathFor(LintRunRequest request) {
    final explicitConfig = request.options['configPath'];
    return explicitConfig is String && explicitConfig.isNotEmpty
        ? explicitConfig
        : resolveConfigPath(request.projectRoot);
  }

  /// The sources svlint is handed: [LintRunRequest.sourceFiles] without the
  /// ones the configuration's `exclude_paths` names ([SvlintExcludePaths]).
  ///
  /// svlint matches each pattern against a path as it was given, and it runs
  /// in [root], so a source is matched by its path relative to [root],
  /// `/`-separated on every host. A configuration that cannot be read, or
  /// whose `exclude_paths` cannot be, excludes nothing. Public for tests.
  List<String> lintedSources(
    LintRunRequest request, {
    required String? configPath,
    required String root,
    p.Context? context,
  }) {
    if (configPath == null) return request.sourceFiles;
    final String text;
    try {
      text = File(configPath).readAsStringSync();
    } on FileSystemException {
      return request.sourceFiles;
    } on FormatException {
      return request.sourceFiles;
    }
    final exclude = SvlintExcludePaths.parse(text);
    if (exclude == null || exclude.patterns.isEmpty) {
      return request.sourceFiles;
    }
    final ctx = context ?? p.context;
    return <String>[
      for (final source in request.sourceFiles)
        if (!exclude.excludes(_matchedPath(source, root, ctx))) source,
    ];
  }

  static String _matchedPath(String source, String root, p.Context ctx) {
    final relative = root.isNotEmpty && ctx.isAbsolute(source)
        ? ctx.relative(source, from: root)
        : source;
    return ctx.split(relative).join('/');
  }

  List<String> _buildArgs(
    LintRunRequest request,
    String? configPath,
    List<String> sources,
  ) {
    final args = <String>[];
    if (configPath != null) {
      args
        ..add('--config')
        ..add(configPath);
    }
    args
      ..addAll(request.binary.extraArgs)
      ..addAll(engineStringListOption(request, kExtraOptionsKey))
      ..addAll(sources);
    return args;
  }
}
