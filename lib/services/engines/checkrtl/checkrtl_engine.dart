// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io'
    show Directory, File, FileSystemException, Platform, ProcessException;

import 'package:crux_yosys/crux_yosys.dart';
import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/checkrtl_run_extension.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/bundled_binary_resolver.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_report.dart';
import 'package:lintcrux/services/engines/test_mode_pins.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/engines/yosys/yosys_engine_support.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Extra `checkrtl` arguments for one run, placed before `-json`.
///
/// The hook for the options a later engine change feeds from the project:
/// `-sdc <file>` from the project's SDC constraints, `-testmode <port>[=0|1]`
/// from its test-mode pins. Each entry is one argument; one with white space,
/// a double quote, `;` or a newline fails the run before Yosys starts.
typedef CheckrtlArgumentHook = List<String> Function(LintRunRequest request);

/// checkrtl, the structural RTL checker of chipsalliance/uhdm2rtlil
/// (Apache-2.0), as a LintCrux engine: clock-domain crossings, reset
/// crossings, reset synchronizers, glitchy resets, reconvergence, clock
/// gating.
///
/// checkrtl is a Yosys plugin, not a program, and nothing ships it: the user
/// builds it for their Yosys (0.71 or later, the plugin's README) and names
/// the file in Settings > Engines > checkrtl or with `--checkrtl-plugin`.
/// [LintRunRequest.binary] is that plugin setting and
/// [LintRunRequest.hostBinary] the Yosys binary setting. With no plugin
/// configured the engine is off (`EngineRunPlanner` leaves it out); named
/// explicitly without one, or with a plugin file that does not exist, it is
/// unavailable.
///
/// One run is one Yosys process:
///
/// ```text
/// yosys -q -m <plugin> -l <log> -p "<reader>; hierarchy -check -top <top>;
///   checkrtl_models; checkrtl -rule clocks [-rule <r>]... -all
///   -max-violations 0 [<hook arguments>] -json <report>"
/// ```
///
/// - The reader is the CDC engine's: `read_slang` with its options when the
///   design has SystemVerilog and the Yosys has yosys-slang, else
///   `read_verilog`, with the project's include paths, defines and
///   parameters. checkrtl reads the design before synthesis; it is never run
///   on a mapped netlist, where it finds no clock domains.
/// - `checkrtl_models` replaces the vendor black boxes it has models for
///   (BUFGMUX, ODDR, ...), so a clock through a clock multiplexer is still a
///   clock.
/// - `-rule clocks` is the default rule set; `perEngineOptions.checkrtl.rules`
///   adds groups (`structure`, `dft`) or single rules (`xctrl`).
/// - `-all` also reports what checkrtl leaves out by default, the
///   `qualified` crossings among them (reported as warnings).
/// - An edition's [runExtension] adds arguments and files to the hook
///   arguments, such as `-waivers <file.json>` written into the run's scratch
///   directory, and notes the run reports first. Open core binds none.
///
/// A run is complete only when Yosys exits 0, its log holds the
/// end-of-report marker and the JSON report is there and readable. Anything
/// else is a failed run, never a clean one: a reader error in the design is
/// one `checkrtl/elaboration-failed` analysis failure, a plugin built for
/// another Yosys (exit 1, its version guard prints both version lines) or a
/// crash (exit 139) is an engine failure that shows the plugin's own text.
class CheckrtlEngine implements LintEngine {
  /// Creates the engine.
  ///
  /// [processRunner] and [tempDirectory] are the subprocess and scratch-file
  /// seams; [argumentHook] adds `checkrtl` arguments per run (see
  /// [CheckrtlArgumentHook]), by default [defaultArguments]; [runExtension] is
  /// what an edition adds to each run (see [CheckrtlRunExtension]).
  CheckrtlEngine({
    this.processRunner = const DefaultProcessRunner(),
    this.tempDirectory,
    this.bundledBinaryResolver = const BundledBinaryResolver(),
    this.argumentHook = defaultArguments,
    this.runExtension,
  });

  /// The default [argumentHook]: the project's SDC files
  /// ([projectSdcArguments]) and then its held test pins
  /// ([testModeArguments]).
  static List<String> defaultArguments(LintRunRequest request) => <String>[
    ...projectSdcArguments(request),
    ...testModeArguments(request),
  ];

  /// The run's held test pins ([heldTestPinsFor]) as checkrtl arguments,
  /// `-testmode <port>=<0|1>` each, by port name: the default
  /// [argumentHook].
  ///
  /// checkrtl propagates a held pin as a constant, as the cdc engine does,
  /// so a reset synchronizer with a test bypass (`rst_n_sync | test_mode`)
  /// stops being reported by either once the pin is held. The run names its
  /// rules with `-rule`, so `-testmode` adds no scan rule to them; a held pin
  /// the top module does not have is a warning on checkrtl's log, and the
  /// cdc engine says it in a `cdc/analysis-note`.
  static List<String> testModeArguments(LintRunRequest request) {
    final held = heldTestPinsFor(request);
    final names = held.keys.toList()..sort();
    return <String>[
      for (final name in names) ...<String>['-testmode', '$name=${held[name]}'],
    ];
  }

  /// Spawns Yosys.
  final ProcessRunner processRunner;

  /// Where each run's scratch directory is made; `null` is the system temp
  /// directory. Its path must hold no white space: the report path is a bare
  /// argument in the Yosys script.
  final Directory? tempDirectory;

  /// Bundled-binary resolver for the Yosys binary setting.
  final BundledBinaryResolver bundledBinaryResolver;

  /// Extra `checkrtl` arguments per run.
  final CheckrtlArgumentHook? argumentHook;

  /// The SDC part of the default argument hook: `-sdc <file>`
  /// for each SDC file among the project's constraint files, in the
  /// project's order (checkrtl reads every `-sdc` it is given, the clocks of
  /// all of them together).
  ///
  /// XDC files are not passed. An XDC is Tcl that Vivado evaluates, and
  /// checkrtl's reader is an SDC reader, so no translation of an XDC into
  /// SDC is exact for every file; the constraints engine checks XDC clocks
  /// itself. A path with white space is named relative to the directory
  /// Yosys runs in when that form has none, as the report path is
  /// ([scriptPath]); when neither form is bare, the path is passed as it is
  /// and the run fails before Yosys starts, never runs without the file.
  static List<String> projectSdcArguments(LintRunRequest request) {
    final workingDirectory = yosysWorkingDirectoryFor(request);
    final out = <String>[];
    for (final path in request.constraintFiles) {
      if (ConstraintFormat.fromPath(path) != ConstraintFormat.sdc) continue;
      String argument;
      try {
        argument = scriptPath(
          path,
          workingDirectory: workingDirectory,
          what: 'The SDC file path',
        );
        // The engine refuses the bare path below with its own reason.
        // ignore: avoid_catching_errors
      } on ArgumentError {
        argument = path;
      }
      out
        ..add('-sdc')
        ..add(argument);
    }
    return out;
  }

  /// What an edition adds to each run: arguments, generated files and notes.
  /// Open core leaves it unset.
  final CheckrtlRunExtension? runExtension;

  /// The per-engine option (`perEngineOptions.checkrtl.rules`) listing rule
  /// groups or single rules to run beside `clocks`: `structure`, `dft`,
  /// `all`, or a rule id such as `xctrl`.
  static const String rulesOption = 'rules';

  /// The rule groups `-rule` takes beside the rule ids.
  static const Set<String> ruleGroups = <String>{
    'clocks',
    'structure',
    'dft',
    'all',
  };

  /// The rule ids `checkrtl` knows, from the plugin's `docs/rules.md`.
  static const Set<String> knownRules = <String>{
    'undriven', 'initonly', 'unused', 'combloop', 'multidriven', 'cdc', //
    'rdc', 'rstsync', 'latch', 'clkdata', 'rstclk', 'rstglitch', 'rstmix',
    'rststyle', 'clkedge', 'dftclk', 'dftrst', 'dftx', 'dftlatch', 'dfttri',
    'dftpulse', 'dftnoreset', 'dftscan', 'dftscore', 'testability', 'xctrl',
    'rstenable', 'clkgate', 'looppath', 'reconv', 'cdcbus', 'cdcdup',
    'oneclock', 'cdcpulse', 'xsource', 'stuck', 'portwidth', 'tristate',
    'depth', 'fsm', 'dead', 'casepragma', 'connspec', 'power', 'sdc',
  };

  /// The line that closes checkrtl's report in the Yosys log.
  static const String endOfReportMarker = '==== end of checkrtl report ====';

  /// The phrase of the plugin's version guard: built for another Yosys, it
  /// prints both version lines and Yosys exits 1.
  static const String versionGuardPhrase = 'was built for another yosys';

  @override
  String get id => CheckrtlFindingMapper.engineId;

  @override
  String get displayName => 'checkrtl';

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.verilog, HdlLanguage.systemVerilog},
    emitsStructuredOutput: true,
    // The plugin file is not a source and its build is not in the key: a
    // rebuilt plugin must not replay the old plugin's answer.
    cacheable: false,
    elaboratesWithYosys: true,
    pluginOf: 'yosys',
  );

  /// The Yosys binary setting of the last run, for [detectVersion], which is
  /// handed only the plugin setting.
  EngineBinaryConfig? _lastHostBinary;

  /// Completed by [cancel] to stop the running Yosys.
  Completer<void>? _cancel;

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  /// The checkrtl version: the Yosys it runs in, measured by a real run of
  /// the plugin on a two-flop design (see [probe]); `null` when no plugin is
  /// configured or the probe fails.
  ///
  /// The Yosys is the one the last run used, else the one on `PATH`; a
  /// caller that knows the Yosys binary setting asks [probeConfigured].
  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async {
    final result = await probeConfigured(
      plugin: config,
      yosysBinary: _lastHostBinary ?? const EngineBinaryConfig.system(),
    );
    final version = result.yosysVersion;
    return result.ok && version != null ? 'checkrtl in $version' : null;
  }

  /// [probe] for the plugin setting [plugin] in the Yosys [yosysBinary]
  /// selects: what Settings > Engines shows for the checkrtl row. A setting
  /// that names no file, or a file that does not exist, fails without
  /// starting Yosys.
  Future<CheckrtlProbeResult> probeConfigured({
    required EngineBinaryConfig plugin,
    required EngineBinaryConfig yosysBinary,
  }) async {
    final path = _pluginPath(plugin);
    if (path == null) {
      return const CheckrtlProbeResult(
        ok: false,
        failure: 'no checkrtl plugin is configured',
      );
    }
    if (!File(path).existsSync()) {
      return CheckrtlProbeResult(
        ok: false,
        failure: 'the checkrtl plugin file does not exist: $path',
      );
    }
    return await probe(plugin: path, yosysBinary: yosysBinary);
  }

  @override
  void cancel() {
    final cancel = _cancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  /// A failure that says nothing about the design (no plugin, no Yosys, a
  /// plugin that cannot run) is the stream's error, so the run reports the
  /// engine unavailable or failed, never clean.
  @override
  Stream<Violation> run(LintRunRequest request) async* {
    final hostBinary = request.hostBinary ?? const EngineBinaryConfig.system();
    _lastHostBinary = hostBinary;
    final plugin = _pluginPath(request.binary);
    if (plugin == null) {
      throw EngineNotAvailableException(
        engineId: id,
        reason:
            'no checkrtl plugin is configured. Build the plugin for your '
            'Yosys and select it in Settings > Engines > checkrtl, or pass '
            '--checkrtl-plugin',
      );
    }
    if (!File(plugin).existsSync()) {
      throw EngineNotAvailableException(
        engineId: id,
        reason: 'the checkrtl plugin file does not exist',
        resolvedPath: plugin,
      );
    }

    // checkrtl elaborates the whole design, like CDC: a run over the part of
    // it this engine's languages cover would report a missing module, or
    // nothing, instead of the real cause.
    if (request.droppedSources.isNotEmpty) {
      final dropped = request.droppedSources;
      yield Violation(
        engineId: id,
        ruleId: 'checkrtl/unsupported-sources',
        severity: Severity.error,
        message:
            'checkrtl did not run: ${dropped.length} source file(s) were '
            'excluded because this engine supports Verilog and SystemVerilog '
            'only (${dropped.take(3).join(', ')}'
            '${dropped.length > 3 ? ' and ${dropped.length - 3} more' : ''}).',
        location: SourceLocation(file: dropped.first, line: 1, column: 1),
        raw: const <String, dynamic>{Violation.analysisFailedKey: true},
      );
      return;
    }

    final rules = _extraRules(request);
    if (rules.error != null) {
      yield _analysisFailure(request, 'checkrtl/bad-option', rules.error!);
      return;
    }
    final extension = runExtension?.prepare(request) ?? CheckrtlRunInputs.none;
    final hookArguments = <String>[
      ...?argumentHook?.call(request),
      ...extension.arguments,
    ];
    for (final argument in <String>[
      ...hookArguments,
      for (final file in extension.files) file.option,
    ]) {
      if (!_isBareArgument(argument)) {
        throw EngineRunFailedException(
          engineId: id,
          exitCode: YosysRunner.launchFailureExitCode,
          reason:
              'checkrtl was not started: the argument "$argument" cannot be '
              'passed in a Yosys script',
        );
      }
    }
    for (final file in extension.files) {
      if (!_isBareArgument(file.name) || p.basename(file.name) != file.name) {
        throw EngineRunFailedException(
          engineId: id,
          exitCode: YosysRunner.launchFailureExitCode,
          reason:
              'checkrtl was not started: the generated file name '
              '"${file.name}" is not a bare file name',
        );
      }
    }
    // Said whatever the run then finds: intent that did not reach checkrtl
    // must not depend on checkrtl finishing to be heard.
    yield* Stream<Violation>.fromIterable(extension.notes);

    final executable =
        yosysExecutableFor(hostBinary, resolver: bundledBinaryResolver) ??
        (Platform.isWindows ? 'yosys.exe' : 'yosys');
    final sources = yosysSourcesFor(request);
    final hasSystemVerilog = sources.any(
      (s) => s.language == YosysSourceLanguage.systemVerilog,
    );
    final slang =
        hasSystemVerilog &&
        await YosysAvailabilityService(
          runner: EngineYosysProcessRunner(processRunner),
          executableNameOverride: executable,
        ).probeSlang();

    final workingDirectory = yosysWorkingDirectoryFor(request);
    final work = _nameable(_workDirectory(), workingDirectory);
    try {
      final reportFile = File(p.join(work.path, 'report.json'));
      final logFile = File(p.join(work.path, 'yosys.log'));
      final String script;
      try {
        // The edition's files go into this run's scratch directory and are
        // named the way the report is (see [scriptPath]).
        final generated = <String>[];
        for (final file in extension.files) {
          final path = p.join(work.path, file.name);
          File(path).writeAsStringSync(file.contents);
          generated
            ..add(file.option)
            ..add(
              scriptPath(
                path,
                workingDirectory: workingDirectory,
                what: 'The checkrtl ${file.option} file path',
              ),
            );
        }
        script = buildScript(
          request,
          slangCommandFile: slang ? p.join(work.path, 'sources.f') : null,
          extraRules: rules.rules,
          hookArguments: <String>[...hookArguments, ...generated],
          reportPath: reportFile.path,
          workingDirectory: workingDirectory,
        );
        // Ordinary input validation: the paths come from the user's project.
        // ignore: avoid_catching_errors
      } on ArgumentError catch (e) {
        throw EngineRunFailedException(
          engineId: id,
          exitCode: YosysRunner.launchFailureExitCode,
          reason:
              'checkrtl was not started: the request could not be turned '
              'into a Yosys script (${e.message})',
          resolvedPath: executable,
        );
      }

      final result = await _runYosys(
        executable: executable,
        plugin: plugin,
        logPath: logFile.path,
        script: script,
        workingDirectory: workingDirectory,
      );
      switch (result.termination) {
        case ProcessTermination.timedOut:
          throw EngineTimedOutException(engineId: id, timeout: Duration.zero);
        case ProcessTermination.cancelled:
          return;
        case ProcessTermination.exited:
          break;
      }

      final outcome = classify(
        exitCode: result.exitCode,
        stderr: result.stderr,
        log: _readOrEmpty(logFile),
        reportJson: _readOrEmpty(reportFile),
      );
      switch (outcome) {
        case CheckrtlCompleted(:final report):
          yield* _violations(report, request, slang: slang);
        case CheckrtlDesignError(:final stderr):
          yield _analysisFailure(
            request,
            'checkrtl/elaboration-failed',
            'checkrtl could not read the design'
                '${slang ? ' (SystemVerilog read with yosys-slang)' : ''}: '
                '${stderr.trim()}',
          );
        case CheckrtlOptionError(:final message):
          // The arguments LintCrux built (a rule this plugin is too old to
          // know, a hook's option), never the user's RTL.
          yield _analysisFailure(
            request,
            'checkrtl/bad-option',
            'checkrtl refused its arguments: $message',
          );
        case CheckrtlToolFailure(:final reason, :final crashed):
          var why = reason;
          if (crashed) {
            // A crash on the user's design, or a plugin that cannot run in
            // this Yosys at all: the two-flop probe tells them apart.
            final check = await probe(
              plugin: plugin,
              yosysBinary: hostBinary,
            );
            why = check.ok
                ? '$reason The plugin runs on a two-flop design in this '
                      'Yosys, so the crash is on this design.'
                : '$reason The plugin does not run on a two-flop design in '
                      'this Yosys either: rebuild it with the yosys-config of '
                      'the Yosys that loads it.';
          }
          throw EngineRunFailedException(
            engineId: id,
            exitCode: result.exitCode,
            reason: why,
            outputExcerpt: _excerpt(result.stderr),
            resolvedPath: plugin,
          );
      }
    } finally {
      _removeDirectory(work);
    }
  }

  /// The script one run passes to `yosys -p`.
  ///
  /// [slangCommandFile], when set, is where the `read_slang -f` command file
  /// is written (the file is written here) and the design is read with
  /// yosys-slang; otherwise with `read_verilog`. Throws [ArgumentError] for a
  /// path, define, top or parameter Yosys cannot take, as `crux_yosys`'s
  /// script builders do.
  ///
  /// [workingDirectory] is the directory Yosys runs in: the report and the
  /// command file are named relative to it when their absolute paths have
  /// white space (see [scriptPath]).
  @visibleForTesting
  static String buildScript(
    LintRunRequest request, {
    required String reportPath,
    String? slangCommandFile,
    List<String> extraRules = const <String>[],
    List<String> hookArguments = const <String>[],
    String? workingDirectory,
  }) {
    final sources = yosysSourcesFor(request);
    final defines = yosysDefinesFor(request);
    final statements = <String>[];
    if (slangCommandFile != null) {
      File(slangCommandFile).writeAsStringSync(
        YosysScriptCommands.slangCommandFile(
          <String>[
            for (final s in sources)
              if (s.language != YosysSourceLanguage.vhdl) s.path,
          ],
          top: request.topModule,
          includePaths: request.includePaths,
          defines: defines,
          options: CdcEngine.slangOptionsFor(request),
          parameters: request.parameters,
        ),
      );
      statements.add(
        YosysScriptCommands.readSlangCommandFile(
          scriptPath(
            slangCommandFile,
            workingDirectory: workingDirectory,
            what: 'The read_slang command file',
          ),
        ),
      );
    } else {
      final verilog = <String>[
        for (final s in sources)
          if (s.language == YosysSourceLanguage.verilog) s.path,
      ];
      final systemVerilog = <String>[
        for (final s in sources)
          if (s.language == YosysSourceLanguage.systemVerilog) s.path,
      ];
      if (verilog.isNotEmpty) {
        statements.add(
          YosysScriptCommands.readVerilog(
            verilog,
            includePaths: request.includePaths,
            defines: defines,
          ),
        );
      }
      if (systemVerilog.isNotEmpty) {
        statements.add(
          YosysScriptCommands.readVerilog(
            systemVerilog,
            systemVerilog: true,
            includePaths: request.includePaths,
            defines: defines,
          ),
        );
      }
    }

    final top = request.topModule;
    final hierarchy = StringBuffer();
    if (top != null && top.isNotEmpty) {
      hierarchy.write(YosysScriptCommands.hierarchy(top));
      // yosys-slang applied the overrides from its command file.
      if (slangCommandFile == null) {
        for (final entry in request.parameters.entries) {
          if (!_identifier.hasMatch(entry.key)) {
            throw ArgumentError.value(
              entry.key,
              'parameters',
              'A parameter name must be a bare identifier',
            );
          }
          hierarchy.write(
            ' -chparam ${entry.key} '
            '${YosysScriptCommands.parameterValue(entry.value)}',
          );
        }
      }
    } else {
      if (request.parameters.isNotEmpty && slangCommandFile == null) {
        throw ArgumentError.value(
          request.parameters.keys.toList(),
          'parameters',
          'Parameter overrides need a top module',
        );
      }
      hierarchy.write('hierarchy -check -auto-top');
    }
    statements
      ..add(hierarchy.toString())
      ..add('checkrtl_models');

    final check = StringBuffer('checkrtl -rule clocks');
    for (final rule in extraRules) {
      check.write(' -rule $rule');
    }
    check.write(' -all -max-violations 0');
    for (final argument in hookArguments) {
      check.write(' ${_bare(argument, 'A checkrtl argument')}');
    }
    final report = scriptPath(
      reportPath,
      workingDirectory: workingDirectory,
      what: 'The checkrtl report path',
    );
    check.write(' -json $report');
    statements.add(check.toString());
    return statements.join('; ');
  }

  /// [path] as a Yosys script can hand it to checkrtl or `read_slang`.
  ///
  /// Both keep the quotes of a quoted argument (checkrtl opened
  /// `"<dir>/space dir/r.json"`, quotes included, when tried with the plugin
  /// at 8c22b051), so the path goes in bare and must have no white space.
  /// The scratch directory sits under the system temp directory, which on
  /// Windows is under the user profile (`C:\Users\First Last\...`). When the
  /// absolute path has white space, the path relative to [workingDirectory]
  /// (where Yosys runs, so where checkrtl resolves it) is used instead: a
  /// project under the same profile shares the part with the space. Throws
  /// [ArgumentError] when neither form is bare. A run then makes its scratch
  /// directory outside the profile instead
  /// (`YosysScriptCommands.createBareDirectory`), and is not started, never
  /// reported clean, when that cannot be done either.
  @visibleForTesting
  static String scriptPath(
    String path, {
    required String? workingDirectory,
    required String what,
  }) {
    if (_isBareArgument(path)) return path;
    if (workingDirectory != null && workingDirectory.isNotEmpty) {
      final relative = p.relative(path, from: workingDirectory);
      if (p.isRelative(relative) && _isBareArgument(relative)) return relative;
    }
    throw ArgumentError.value(
      path,
      'value',
      '$what has white space, a double quote or a semicolon, which a Yosys '
          'script cannot pass to checkrtl. '
          'Point the temporary directory (TMP on Windows, TMPDIR elsewhere) at '
          'a directory whose path has none',
    );
  }

  /// How one Yosys run of the plugin ended. The engine's completion rule:
  ///
  /// - exit 0, the log holds [endOfReportMarker] and [reportJson] is a
  ///   readable report: [CheckrtlCompleted];
  /// - exit 0 without the marker or without a readable report: a tool
  ///   failure, never a clean run;
  /// - exit 1 with the plugin's version guard ([versionGuardPhrase]) or a
  ///   plugin Yosys could not load: a tool failure whose reason is the
  ///   plugin's or Yosys's own text;
  /// - exit 1 where checkrtl refused its own arguments (an unknown rule, as
  ///   an older plugin answers a newer one; an option or option value it does
  ///   not take): [CheckrtlOptionError] with the plugin's or Yosys's line;
  ///   when it could not write its report, a tool failure;
  /// - any other exit 1: Yosys stopped on the design (a reader or
  ///   `hierarchy` error), [CheckrtlDesignError];
  /// - any other exit status (139, or a negative signal number): a crash.
  ///
  /// [marker], [guardPhrase] and [refusal] exist for the mutation proof
  /// (`test/services/engines/checkrtl/checkrtl_mapping_mutation_test.dart`);
  /// every caller leaves them at [endOfReportMarker], [versionGuardPhrase]
  /// and the reading of checkrtl's own error line.
  @visibleForTesting
  static CheckrtlRunOutcome classify({
    required int exitCode,
    required String stderr,
    required String log,
    required String reportJson,
    @visibleForTesting String marker = endOfReportMarker,
    @visibleForTesting String guardPhrase = versionGuardPhrase,
    @visibleForTesting
    String? Function(String stderr) refusal = _checkrtlRefusal,
  }) {
    if (exitCode == 0) {
      if (!log.contains(marker)) {
        return const CheckrtlToolFailure(
          'Yosys exited 0 but checkrtl did not finish its report (no '
          'end-of-report line in the log).',
        );
      }
      if (reportJson.trim().isEmpty) {
        return const CheckrtlToolFailure(
          'Yosys exited 0 but checkrtl wrote no JSON report.',
        );
      }
      try {
        return CheckrtlCompleted(CheckrtlReport.parse(reportJson));
      } on FormatException catch (e) {
        return CheckrtlToolFailure(
          'checkrtl wrote a JSON report that could not be read: ${e.message}.',
        );
      }
    }
    if (exitCode == 1) {
      final guard = _errorBlock(stderr, guardPhrase);
      if (guard != null) return CheckrtlToolFailure(guard);
      final load = _errorBlock(stderr, "Can't load module");
      if (load != null) {
        return CheckrtlToolFailure('Yosys could not load the plugin: $load');
      }
      if (stderr.contains('No such command') && stderr.contains('checkrtl')) {
        return const CheckrtlToolFailure(
          'the plugin file does not provide the checkrtl command.',
        );
      }
      final refused = refusal(stderr);
      if (refused != null) {
        // checkrtl could not write its report: nothing to do with the design
        // or the arguments.
        if (refused.contains('cannot write')) {
          return CheckrtlToolFailure(refused);
        }
        return CheckrtlOptionError(refused);
      }
      return CheckrtlDesignError(stderr);
    }
    return CheckrtlToolFailure(
      'checkrtl crashed (exit $exitCode) before it finished its report.',
      crashed: true,
    );
  }

  /// The error the checkrtl pass itself stopped with, in its own words:
  /// a line `ERROR: checkrtl: ...` or `ERROR: checkrtl -<option> ...` (the
  /// plugin's messages for an unknown rule or a bad option value), or Yosys's
  /// `Command syntax error` when the command it quotes is `checkrtl` (an
  /// option the plugin does not take). `null` when the error is another
  /// command's, such as the reader's or `hierarchy`'s.
  static String? _checkrtlRefusal(String stderr) {
    final lines = stderr.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      final own = _checkrtlErrorLine.firstMatch(line);
      if (own != null) return own.group(1)!.trim();
      if (line.startsWith('ERROR: Command syntax error') &&
          i + 1 < lines.length &&
          _checkrtlCommandLine.hasMatch(lines[i + 1])) {
        final command = lines[i + 1].replaceFirst(RegExp(r'^>\s*'), '');
        return '${line.substring('ERROR: '.length).trim()} '
            '(in: ${command.trim()})';
      }
    }
    return null;
  }

  static final RegExp _checkrtlErrorLine = RegExp(
    r'^ERROR:\s*(checkrtl(?::| -).*)$',
  );

  static final RegExp _checkrtlCommandLine = RegExp(r'^>\s*checkrtl\s');

  /// The text of [stderr] from the `ERROR:` line holding [phrase] to the
  /// end, trimmed; `null` when no such line exists.
  static String? _errorBlock(String stderr, String phrase) {
    final lines = stderr.split('\n');
    final start = lines.indexWhere((l) => l.contains(phrase));
    if (start < 0) return null;
    return lines
        .sublist(start)
        .join('\n')
        .replaceFirst(RegExp(r'^\s*ERROR:\s*'), '')
        .trim();
  }

  Stream<Violation> _violations(
    CheckrtlReport report,
    LintRunRequest request, {
    required bool slang,
  }) async* {
    final paths = YosysSpanPathResolver(request);
    // A finding with no source position (a constraint on an object the
    // design lacks) has no place in the design; the empty file reads as "no
    // location" everywhere.
    const fallback = SourceLocation(file: '', line: 1, column: 1);
    var waived = 0;
    for (final finding in report.findings) {
      if (finding.waived) waived++;
      yield CheckrtlFindingMapper.toViolation(
        finding,
        paths: paths,
        fallback: fallback,
        topModule: request.topModule,
      );
    }
    final firstSource = request.sourceFiles.isEmpty
        ? fallback
        : SourceLocation(file: request.sourceFiles.first, line: 1, column: 1);
    yield Violation(
      engineId: id,
      ruleId: 'checkrtl/summary',
      severity: Severity.note,
      message:
          'checkrtl ran ${report.rules.length} rule(s) '
          '(${report.rules.join(', ')}) over ${report.clockCount} clock '
          'domain(s) and ${report.flipFlopBits} flip-flop bit(s), and found '
          '${report.findings.length - waived} finding(s)'
          '${waived > 0 ? ' and $waived waived finding(s)' : ''}.'
          '${slang ? ' SystemVerilog was read with yosys-slang.' : ''}',
      location: firstSource,
      raw: <String, dynamic>{
        'rules': report.rules,
        'clocks': report.clockCount,
        'findings': report.findings.length,
        'waived': waived,
      },
    );
  }

  /// Runs the plugin on a two-flop design with one unsynchronized crossing,
  /// the way a run does, and says whether it works in the Yosys
  /// [yosysBinary] selects.
  ///
  /// Never `help checkrtl`: a plugin built for another Yosys answers `help`
  /// and then crashes when the pass runs. The probe passes only when the run
  /// is complete (see [classify]) and reports the design's one `cdc`
  /// finding.
  Future<CheckrtlProbeResult> probe({
    required String plugin,
    required EngineBinaryConfig yosysBinary,
  }) async {
    final executable =
        yosysExecutableFor(yosysBinary, resolver: bundledBinaryResolver) ??
        (Platform.isWindows ? 'yosys.exe' : 'yosys');
    final work = _workDirectory();
    try {
      final design = File(p.join(work.path, 'probe.v'))
        ..writeAsStringSync(probeDesign);
      final report = File(p.join(work.path, 'probe.json'));
      final log = File(p.join(work.path, 'probe.log'));
      // Yosys runs in the scratch directory, so the report is named relative
      // to it: a bare name whatever the scratch directory's path holds.
      final script =
          '${YosysScriptCommands.readVerilog(<String>[design.path])}; '
          '${YosysScriptCommands.hierarchy(probeTop)}; '
          'checkrtl -rule cdc -max-violations 0 '
          '-json ${p.basename(report.path)}';
      final ProcessRunResult result;
      try {
        result = await _runYosys(
          executable: executable,
          plugin: plugin,
          logPath: log.path,
          script: script,
          workingDirectory: work.path,
        );
      } on EngineNotAvailableException catch (e) {
        return CheckrtlProbeResult(ok: false, failure: e.reason);
      }
      final logText = _readOrEmpty(log);
      final outcome = classify(
        exitCode: result.exitCode,
        stderr: result.stderr,
        log: logText,
        reportJson: _readOrEmpty(report),
      );
      final version = _yosysVersionLine(logText);
      return switch (outcome) {
        CheckrtlCompleted(:final report)
            when report.findings.any((f) => f.rule == 'cdc') =>
          CheckrtlProbeResult(ok: true, yosysVersion: version),
        CheckrtlCompleted() => CheckrtlProbeResult(
          ok: false,
          yosysVersion: version,
          failure: 'checkrtl did not report the crossing of the probe design',
        ),
        CheckrtlToolFailure(:final reason) => CheckrtlProbeResult(
          ok: false,
          yosysVersion: version,
          failure: reason,
        ),
        CheckrtlOptionError(:final message) => CheckrtlProbeResult(
          ok: false,
          yosysVersion: version,
          failure: message,
        ),
        CheckrtlDesignError(:final stderr) => CheckrtlProbeResult(
          ok: false,
          yosysVersion: version,
          failure: stderr.trim(),
        ),
      };
      // The probe's own paths have been checked; a bad temp directory path
      // is reported as a failed probe.
      // ignore: avoid_catching_errors
    } on ArgumentError catch (e) {
      return CheckrtlProbeResult(ok: false, failure: '${e.message}');
    } finally {
      _removeDirectory(work);
    }
  }

  /// The probe's top module.
  @visibleForTesting
  static const String probeTop = 'lintcrux_checkrtl_probe';

  /// The probe design: `a_q` crosses from clk_a into clk_b through one flop.
  @visibleForTesting
  static const String probeDesign =
      '''
module $probeTop (input wire clk_a, input wire clk_b, input wire d, output reg q);
  reg a_q;
  always @(posedge clk_a) a_q <= d;
  always @(posedge clk_b) q <= a_q;
endmodule
''';

  Future<ProcessRunResult> _runYosys({
    required String executable,
    required String plugin,
    required String logPath,
    required String script,
    required String? workingDirectory,
  }) async {
    final cancel = _cancel = Completer<void>();
    try {
      return await EngineYosysProcessRunner(
        processRunner,
        workingDirectory: workingDirectory,
      ).run(
        executable,
        <String>['-q', '-m', plugin, '-l', logPath, '-p', script],
        cancelSignal: cancel.future,
      );
    } on ProcessException catch (e) {
      throw EngineNotAvailableException(
        engineId: id,
        reason: 'Yosys could not be started: ${e.message}',
        resolvedPath: executable,
      );
    } finally {
      if (identical(_cancel, cancel)) _cancel = null;
    }
  }

  /// The rules [CheckrtlEngine.rulesOption] adds, or why the option is
  /// unusable.
  ({List<String> rules, String? error}) _extraRules(LintRunRequest request) {
    final value = request.options[rulesOption];
    if (value == null) return (rules: const <String>[], error: null);
    if (value is! List) {
      return (
        rules: const <String>[],
        error:
            'perEngineOptions.checkrtl.$rulesOption must be a list of rule '
            'groups or rule ids.',
      );
    }
    final rules = <String>[];
    for (final entry in value) {
      if (entry is! String ||
          !(ruleGroups.contains(entry) || knownRules.contains(entry))) {
        return (
          rules: const <String>[],
          error:
              'perEngineOptions.checkrtl.$rulesOption has "$entry", which is '
              'neither a rule group (${ruleGroups.join(', ')}) nor a checkrtl '
              'rule.',
        );
      }
      if (entry != 'clocks' && !rules.contains(entry)) rules.add(entry);
    }
    return (rules: rules, error: null);
  }

  Violation _analysisFailure(
    LintRunRequest request,
    String ruleId,
    String message,
  ) => Violation(
    engineId: id,
    ruleId: ruleId,
    severity: Severity.error,
    message: message,
    location: SourceLocation(
      file: request.sourceFiles.isEmpty ? '' : request.sourceFiles.first,
      line: 1,
      column: 1,
    ),
    raw: const <String, dynamic>{Violation.analysisFailedKey: true},
  );

  Directory _workDirectory() {
    final base = tempDirectory ?? Directory.systemTemp;
    return base.createTempSync('lintcrux_checkrtl_');
  }

  /// [work], or a directory in its place whose files a Yosys script can name:
  /// one whose own path has no white space, when [work]'s has and is not
  /// reached without it from [workingDirectory] either (a project on another
  /// drive than the temp directory). Returns [work] when no such directory
  /// can be made, and [scriptPath] then stops the run.
  static Directory _nameable(Directory work, String? workingDirectory) {
    try {
      // Stands for every file the script names in the directory: each is a
      // fixed name without white space.
      scriptPath(
        p.join(work.path, 'report.json'),
        workingDirectory: workingDirectory,
        what: 'The checkrtl scratch directory',
      );
      return work;
      // The directory's path cannot be named: make one whose path can.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      final bare = YosysScriptCommands.createBareDirectory(
        'lintcrux_checkrtl_',
      );
      if (bare == null) return work;
      _removeDirectory(work);
      return bare;
    }
  }

  static void _removeDirectory(Directory dir) {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } on FileSystemException {
      // A scratch directory left behind is not worth failing the run over.
    }
  }

  static String _readOrEmpty(File file) {
    try {
      return file.existsSync() ? file.readAsStringSync() : '';
    } on FileSystemException {
      return '';
    }
  }

  static String? _pluginPath(EngineBinaryConfig config) {
    final path = config.path;
    if (config.source != EngineBinarySource.custom ||
        path == null ||
        path.isEmpty) {
      return null;
    }
    return path;
  }

  static String? _yosysVersionLine(String log) {
    for (final line in log.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.startsWith('Yosys ')) return trimmed;
    }
    return null;
  }

  static List<String> _excerpt(String stderr) => <String>[
    for (final line in stderr.split('\n'))
      if (line.trim().isNotEmpty) line,
  ].take(10).toList(growable: false);

  static final RegExp _identifier = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$');

  static bool _isBareArgument(String value) =>
      value.isNotEmpty && !RegExp(r'[\s";]').hasMatch(value);

  static String _bare(String value, String what) {
    if (!_isBareArgument(value)) {
      throw ArgumentError.value(
        value,
        'value',
        '$what must not contain white space, double quotes or semicolons',
      );
    }
    return value;
  }
}

/// How one Yosys run of the plugin ended (see [CheckrtlEngine.classify]).
sealed class CheckrtlRunOutcome {
  const CheckrtlRunOutcome();
}

/// The run finished its report.
final class CheckrtlCompleted extends CheckrtlRunOutcome {
  /// Creates the outcome.
  const CheckrtlCompleted(this.report);

  /// The report.
  final CheckrtlReport report;
}

/// Yosys stopped on the design before checkrtl ran.
final class CheckrtlDesignError extends CheckrtlRunOutcome {
  /// Creates the outcome.
  const CheckrtlDesignError(this.stderr);

  /// Yosys's diagnostic text.
  final String stderr;
}

/// checkrtl refused its arguments before it checked anything: no answer
/// about the design, and nothing wrong with it either.
final class CheckrtlOptionError extends CheckrtlRunOutcome {
  /// Creates the outcome.
  const CheckrtlOptionError(this.message);

  /// The plugin's or Yosys's own line, without its `ERROR:` prefix.
  final String message;
}

/// The plugin or Yosys failed: no answer about the design.
final class CheckrtlToolFailure extends CheckrtlRunOutcome {
  /// Creates the outcome.
  const CheckrtlToolFailure(this.reason, {this.crashed = false});

  /// What went wrong, in the plugin's or Yosys's words where it gave any.
  final String reason;

  /// Whether the process died rather than exiting with a status of its own.
  final bool crashed;
}

/// What [CheckrtlEngine.probe] found.
@immutable
class CheckrtlProbeResult {
  /// Creates a result.
  const CheckrtlProbeResult({
    required this.ok,
    this.yosysVersion,
    this.failure,
  });

  /// Whether the plugin ran the probe design to a complete report with its
  /// crossing.
  final bool ok;

  /// The Yosys version line from the run's log, when it got that far.
  final String? yosysVersion;

  /// Why the probe failed; `null` when [ok].
  final String? failure;
}
