// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show Directory, File, FileSystemException;

import 'package:crux_yosys/crux_yosys.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/bundled_binary_resolver.dart';
import 'package:lintcrux/services/engines/cdc/sv_package_use.dart';
import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/engines/yosys/yosys_engine_support.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// LintCrux's own rules over the netlist Yosys elaborates: the `netlist`
/// engine.
///
/// The CDC and constraints engines each answer one question about a Yosys
/// netlist; this engine is where single-netlist rules live, each a small
/// function over the document (`netlist/initial-value` first, lintcrux#71).
/// Every rule is off until the project turns it on
/// (`perEngineOptions.netlist.rules`, see [NetlistRules]), and with none on
/// the engine is not run at all ([EngineCapabilities.runsOnlyWithEnabledRules]).
///
/// One Yosys run serves every enabled rule. The design is read the way the
/// CDC engine reads it (yosys-slang when the Yosys has it, else
/// `read_verilog -sv`), elaborated, and written at each [NetlistStage] an
/// enabled rule needs: straight after `proc`, and after `flatten; opt_dff`.
/// Findings are ordinary [Violation]s with the declaration as their
/// location, so waivers, baselines, SARIF and cross-probe need nothing
/// specific to this engine.
class NetlistEngine implements LintEngine {
  /// Creates the engine. Like CDC it starts no binary of its own: it runs the
  /// Yosys [LintRunRequest.binary] names (see `binaryEngineIdFor`).
  NetlistEngine({
    this.processRunner = const DefaultProcessRunner(),
    this.tempDirectory,
    this.bundledBinaryResolver = const BundledBinaryResolver(),
    this.initialValueReader = const InitialValueReader(),
  });

  /// Spawns Yosys and its probes.
  final ProcessRunner processRunner;

  /// Where Yosys writes its netlists; `null` is the system temp directory.
  final Directory? tempDirectory;

  /// Bundled-binary resolver, consulted when [EngineBinaryConfig.source] is
  /// [EngineBinarySource.bundled].
  final BundledBinaryResolver bundledBinaryResolver;

  /// Reads the `proc` netlist for `netlist/initial-value`.
  final InitialValueReader initialValueReader;

  @override
  String get id => NetlistRules.engineId;

  @override
  String get displayName => 'Netlist';

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.verilog, HdlLanguage.systemVerilog},
    emitsStructuredOutput: true,
    // NOT CACHEABLE: the rules are Dart in this repository, and the cache key
    // records only the Yosys version, so an improved rule would never reach
    // a warm cache (the CDC engine's reason, see `CdcEngine.capabilities`).
    cacheable: false,
    elaboratesWithYosys: true,
    runsOnlyWithEnabledRules: true,
  );

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async {
    final probe = await YosysAvailabilityService(
      runner: EngineYosysProcessRunner(processRunner),
      executableNameOverride: yosysExecutableFor(
        config,
        resolver: bundledBinaryResolver,
      ),
    ).probe();
    return probe.isAvailable ? probe.versionString : null;
  }

  /// The `read_slang` options the engine reads with. Unlike CDC it cannot
  /// pass `--ignore-initial`: initial values are what its first rule reads.
  static const List<String> slangOptions = <String>['--ignore-assertions'];

  /// What an intermediate snapshot's path must not contain to be written
  /// into a Yosys command: white space, a double quote or a semicolon.
  static final RegExp unsafeIntermediatePath = RegExp(r'[\s";]');

  /// The commands after `proc` for the [stages] the enabled rules read, and
  /// which file each stage is written to.
  ///
  /// The last stage is the runner's own `write_json`; an earlier one is a
  /// `write_json` of its own to [intermediatePath], inserted before the
  /// passes that change the netlist. Measured on cv32e40p (28 files, the OSS
  /// CAD Suite's Yosys 0.69 with yosys-slang): the whole run to `proc` and
  /// one `write_json` took 0.66 s, the same run with a second snapshot after
  /// `flatten; opt_dff` 0.43 s, within the noise of one process start. A
  /// second Yosys run would read and elaborate the design again, the
  /// dominant cost on a large design, so one run writes both.
  ///
  /// Throws [ArgumentError] when an intermediate snapshot is needed and
  /// [intermediatePath] matches [unsafeIntermediatePath].
  @visibleForTesting
  static ({List<String> extraCommands, NetlistStage? intermediate}) yosysPlan(
    List<NetlistStage> stages, {
    required String intermediatePath,
  }) {
    final wantsProc = stages.contains(NetlistStage.proc);
    final wantsFlat = stages.contains(NetlistStage.flattened);
    if (!wantsFlat) {
      return (extraCommands: const <String>[], intermediate: null);
    }
    // An extra command reaches Yosys bare: `crux_yosys` refuses a quote, a
    // semicolon or a newline in one, so the quoted-filename form is not
    // available, and Yosys would split a path at white space. Refused here
    // rather than split; [run] checks the same pattern first and reports it
    // as a finding.
    if (wantsProc && unsafeIntermediatePath.hasMatch(intermediatePath)) {
      throw ArgumentError.value(
        intermediatePath,
        'intermediatePath',
        'must not contain white space, quotes or semicolons',
      );
    }
    return (
      extraCommands: <String>[
        if (wantsProc) 'write_json $intermediatePath',
        'flatten',
        'opt_dff',
      ],
      intermediate: wantsProc ? NetlistStage.proc : null,
    );
  }

  bool _cancelRequested = false;

  @override
  Stream<Violation> run(LintRunRequest request) async* {
    _cancelRequested = false;
    final fallback = SourceLocation(
      file: request.sourceFiles.isEmpty ? '' : request.sourceFiles.first,
      line: 1,
      column: 1,
    );
    Violation didNotRun(String rule, String message, SourceLocation at) =>
        Violation(
          engineId: id,
          ruleId: '$id/$rule',
          severity: Severity.error,
          message: message,
          location: at,
          // A finding about the run, not the design: the headless binary
          // fails the run on it rather than counting it as one error.
          raw: const <String, dynamic>{Violation.analysisFailedKey: true},
        );

    final rawRules = request.options[NetlistRules.rulesOption];
    if (rawRules != null && rawRules is! List) {
      // The planner runs the engine for any value but an empty list, so a
      // hand-written `"rules": "initial-value"` is said here, not dropped.
      final shown = rawRules is String ? '"$rawRules"' : '$rawRules';
      yield didNotRun(
        'unknown-rule',
        'Netlist rules did not run: perEngineOptions.netlist.rules must be '
            'a list of rule names, such as '
            '["${NetlistRules.initialValue.name}"], but it is $shown. '
            'The netlist rules are '
            '${NetlistRules.all.map((r) => '`${r.name}`').join(', ')}.',
        fallback,
      );
      return;
    }
    final selection = NetlistRules.selectionFrom(request.options);
    if (selection.unknown.isNotEmpty) {
      yield didNotRun(
        'unknown-rule',
        'Netlist rules did not run: perEngineOptions.netlist.rules names '
            '${selection.unknown.map((n) => '`$n`').join(', ')}, which '
            '${selection.unknown.length == 1 ? 'is not a rule' : 'are not rules'}. '
            'The netlist rules are '
            '${NetlistRules.all.map((r) => '`${r.name}`').join(', ')}.',
        fallback,
      );
      return;
    }
    if (selection.enabled.isEmpty) {
      yield didNotRun(
        'no-rules-enabled',
        'Netlist rules did not run: the engine was selected, but no netlist '
            'rule is turned on for this project. Turn one on with '
            '"perEngineOptions": {"netlist": {"rules": '
            '["${NetlistRules.initialValue.name}"]}} in the project file, or '
            'in Settings > Engines.',
        fallback,
      );
      return;
    }

    // A rule over a design with its VHDL removed is a rule over a different
    // design: the survivors reference modules that are no longer there.
    if (request.droppedSources.isNotEmpty) {
      final dropped = request.droppedSources;
      final shown = dropped.take(3).join(', ');
      final more = dropped.length > 3 ? ' and ${dropped.length - 3} more' : '';
      yield didNotRun(
        'unsupported-sources',
        'Netlist rules did not run: ${dropped.length} source file(s) were '
            'excluded because this engine supports Verilog and SystemVerilog '
            'only ($shown$more). The rules read the elaborated design, so a '
            'result from the remaining files could miss a finding in the '
            'excluded ones.',
        SourceLocation(file: dropped.first, line: 1, column: 1),
      );
      return;
    }

    final hasSystemVerilog = yosysSourcesFor(
      request,
    ).any((s) => s.language == YosysSourceLanguage.systemVerilog);
    final slang = hasSystemVerilog && await _hasSlang(request);

    final temp = tempDirectory ?? Directory.systemTemp;
    final intermediate = File(
      p.join(
        temp.path,
        'lintcrux-netlist-${DateTime.now().microsecondsSinceEpoch}.json',
      ),
    );
    // The path [yosysPlan] would refuse, checked here so the refusal is a
    // finding, never a stream error. Only a run reading both stages writes
    // an intermediate snapshot, and only a temp directory with white space
    // in its path (a Windows user name with a space) is refused.
    if (selection.stages.contains(NetlistStage.proc) &&
        selection.stages.contains(NetlistStage.flattened) &&
        unsafeIntermediatePath.hasMatch(intermediate.path)) {
      yield didNotRun(
        'elaboration-failed',
        'Netlist rules did not run: the enabled rules need a second netlist '
            'snapshot, written to the temporary directory '
            '${temp.path}, and that path contains white space, a quote or '
            'a semicolon, which a Yosys command cannot carry. Point TMPDIR '
            '(TEMP on Windows) at a directory whose path has none of them.',
        fallback,
      );
      return;
    }
    final plan = yosysPlan(
      selection.stages,
      intermediatePath: intermediate.path,
    );
    final elaborated = await elaborateDesign(
      request,
      engineId: id,
      processRunner: processRunner,
      tempDirectory: tempDirectory,
      bundledBinaryResolver: bundledBinaryResolver,
      extraCommands: plan.extraCommands,
      frontend: slang ? YosysFrontend.slang : YosysFrontend.verilog,
      slangOptions: slang ? slangOptions : const <String>[],
      keepNetlist: true,
    );

    final File? last;
    switch (elaborated) {
      case DesignElaborated(:final netlistFile):
        last = netlistFile;
      case DesignElaborationFailed(:final stderr):
        _remove(intermediate);
        if (hasSystemVerilog && !slang) {
          final use = await findSvPackageUse(<String>[
            for (final s in yosysSourcesFor(request))
              if (s.language == YosysSourceLanguage.systemVerilog) s.path,
          ]);
          if (use != null) {
            yield _needsSlangFor(use, stderr);
            return;
          }
        }
        yield didNotRun(
          'elaboration-failed',
          'Netlist rules could not elaborate the design'
              '${slang ? ' (SystemVerilog read with yosys-slang)' : ''}: '
              '${stderr.trim()}',
          fallback,
        );
        return;
    }

    // Which file holds which stage.
    final files = <NetlistStage, File?>{
      for (final stage in selection.stages)
        stage: stage == plan.intermediate ? intermediate : last,
    };
    try {
      if (_cancelRequested) return;
      final paths = YosysSpanPathResolver(request);
      for (final rule in selection.enabled) {
        final file = files[rule.stage];
        if (file == null) continue;
        final List<Violation> found;
        try {
          found = _runRule(rule, file, request, paths, fallback);
        } on FormatException catch (e) {
          yield didNotRun(
            'elaboration-failed',
            'Netlist rules could not read the elaborated netlist: '
                '${e.message}',
            fallback,
          );
          return;
        }
        for (final v in found) {
          if (_cancelRequested) return;
          yield v;
        }
      }
    } finally {
      _remove(intermediate);
      if (last != null) _remove(last);
    }
  }

  List<Violation> _runRule(
    NetlistRule rule,
    File netlist,
    LintRunRequest request,
    YosysSpanPathResolver paths,
    SourceLocation fallback,
  ) {
    if (rule == NetlistRules.initialValue) {
      final scan = initialValueReader.readFile(
        netlist,
        topModule: request.topModule,
      );
      return <Violation>[
        for (final f in InitialValueRule.findings(scan))
          initialValueViolation(f, paths, fallback),
      ];
    }
    return const <Violation>[];
  }

  /// The [Violation] for one `netlist/initial-value` finding, at the
  /// signal's declaration.
  @visibleForTesting
  Violation initialValueViolation(
    InitialValueFinding finding,
    YosysSpanPathResolver paths,
    SourceLocation fallback,
  ) {
    final span = finding.span;
    final location = span == null
        ? fallback
        : SourceLocation(
            file: paths.resolve(span.file),
            line: span.line,
            column: span.column,
          );
    final subject = switch (finding.portDirection) {
      final String dir => 'The $dir port `${finding.signal}`',
      null => '`${finding.signal}`',
    };
    return Violation(
      engineId: id,
      ruleId: NetlistRules.initialValue.id,
      severity: Severity.warning,
      message:
          '$subject of module `${finding.module}` has an initial value, '
          '${finding.init}. Simulation starts from it, but some FPGA '
          'synthesis drops it (Gowin warning EX2478), so the chip can start '
          'from another value. Give it its start value from a reset.',
      location: location,
      raw: <String, dynamic>{
        'module': finding.module,
        'signal': finding.signal,
        'init': finding.init,
        if (finding.portDirection case final String dir) 'port': dir,
        if (finding.mergeKey case final String key) MergeKey.rawKey: key,
      },
    );
  }

  /// Whether the Yosys this run starts has the yosys-slang frontend (cached
  /// per executable by `crux_yosys`).
  Future<bool> _hasSlang(LintRunRequest request) => YosysAvailabilityService(
    runner: EngineYosysProcessRunner(processRunner),
    executableNameOverride: yosysExecutableFor(
      request.binary,
      resolver: bundledBinaryResolver,
    ),
  ).probeSlang();

  /// The finding for a package-based design the built-in reader refused
  /// because this Yosys has no yosys-slang: the CDC engine's
  /// `needs-slang-frontend`, under this engine's name.
  Violation _needsSlangFor(SvPackageUse use, String stderr) {
    final lines = stderr
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
    final error = lines.firstWhere(
      (l) => l.contains('ERROR'),
      orElse: () => lines.isEmpty ? '' : lines.first,
    );
    return Violation(
      engineId: id,
      ruleId: '$id/needs-slang-frontend',
      severity: Severity.error,
      message:
          'Netlist rules did not run: this design uses SystemVerilog packages '
          '(`${use.construct}` in ${p.basename(use.file)}, line ${use.line}), '
          'and the Yosys in use has no yosys-slang frontend, so its built-in '
          'reader stopped${error.isEmpty ? '' : ' ($error)'}. The netlist '
          'rules read SystemVerilog with yosys-slang when the Yosys they run '
          'has it. Install a Yosys that includes yosys-slang, such as the OSS '
          'CAD Suite (github.com/YosysHQ/oss-cad-suite-build), and select it '
          'in Settings > Engines > Yosys check, or pass --yosys-path.',
      location: SourceLocation(file: use.file, line: use.line, column: 1),
      raw: const <String, dynamic>{Violation.analysisFailedKey: true},
    );
  }

  static void _remove(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // A temp file left behind is not worth failing the run over.
    }
  }

  @override
  void cancel() {
    // Yosys is one subprocess with no mid-run cancel; a cancel that lands
    // while it runs skips the rules that would follow.
    _cancelRequested = true;
  }
}
