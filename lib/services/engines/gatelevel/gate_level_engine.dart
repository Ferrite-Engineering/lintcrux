// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show Directory, File, FileSystemException;

import 'package:crux_liberty/crux_liberty.dart';
import 'package:crux_yosys/crux_yosys.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/bundled_binary_resolver.dart';
import 'package:lintcrux/services/engines/cdc/cdc_offload.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_checks.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart'
    show LibertyRead, readLibertyFile;
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/engines/yosys/yosys_engine_support.dart';
import 'package:path/path.dart' as p;

/// Checks a gate-level netlist against its Liberty cells: instances of
/// `dont_use` cells, cell inputs tied straight to a constant or a supply net
/// instead of through a tie cell, and cell inputs left floating.
///
/// The netlist is read through Yosys: every Liberty file of the run with
/// `read_liberty -lib` (each cell a black box with its signal pins), then
/// the sources the way the other Yosys engines read them (SystemVerilog
/// with yosys-slang when this Yosys has it, VHDL lowered with
/// `ghdl --synth`), `hierarchy -check`, `flatten` and `write_json`, the JSON
/// left on disk and streamed twice (see [checkGateLevelNetlist]). No `opt`:
/// it would rewrite the connections the checks read. Instances are named by
/// their flattened hierarchical path and cited at their own `src` line.
///
/// Yosys drops `pg_pin`s, so a netlist that connects them fails
/// `hierarchy -check`; that is one `gatelevel/powered-netlist` finding
/// carrying [Violation.analysisFailedKey], never a pass. Supply nets are
/// recognised by name: any `pg_pin` name of the run's cells, and the
/// project's `supplyNets`.
///
/// It runs only when the run names Liberty files and sources
/// ([EngineCapabilities.needsLibertyFiles]) and checks only instances whose
/// type is a Liberty cell, so RTL that Yosys elaborates gives no finding.
/// RTL that Yosys cannot elaborate gives one `gatelevel/elaboration-failed`:
/// the engine cannot tell it from a netlist it failed to read.
///
/// Multiply driven nets and inputs on a declared but undriven wire stay the
/// `yosys` engine's (`yosys/multiple-drivers`, `yosys/undriven-wire`), which
/// reads the same Liberty files: the floating-input rule covers only the pin
/// cases Yosys's `check` does not see, so no case is reported twice. Those
/// two cases need the `yosys` engine in the run.
class GateLevelEngine implements LintEngine {
  /// Creates the engine. [processRunner], [tempDirectory] and
  /// [bundledBinaryResolver] are the Yosys seams; [options] exists for the
  /// mutation proof only.
  GateLevelEngine({
    this.processRunner = const DefaultProcessRunner(),
    this.tempDirectory,
    this.bundledBinaryResolver = const BundledBinaryResolver(),
    this.options = const GateLevelCheckOptions(),
  });

  /// Spawns Yosys and its version probe.
  final ProcessRunner processRunner;

  /// Where Yosys writes its netlist; `null` is the system temp directory.
  final Directory? tempDirectory;

  /// Answers the Bundled binary source.
  final BundledBinaryResolver bundledBinaryResolver;

  /// The decisions the checks make; all on outside the mutation proof.
  final GateLevelCheckOptions options;

  OffloadTask<Object>? _task;
  bool _cancelled = false;

  /// The engine id.
  static const String engineId = 'gatelevel';

  @override
  String get id => engineId;

  @override
  String get displayName => 'Gate-level';

  /// The `read_slang` options the engine reads SystemVerilog with: the
  /// checks read cell connections, never an assertion.
  static const List<String> slangOptions = <String>['--ignore-assertions'];

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    // VHDL is lowered to Verilog with `ghdl --synth` before Yosys reads it
    // (`elaborateDesign`), so a VHDL file is part of the design rather than
    // a dropped source that stops the run.
    supportedLanguages: <HdlLanguage>{
      HdlLanguage.verilog,
      HdlLanguage.systemVerilog,
      HdlLanguage.vhdl,
    },
    emitsStructuredOutput: true,
    // NOT CACHEABLE: the Liberty files and cell lists are not in the cache
    // key, and the checks are Dart rather than a versioned binary.
    cacheable: false,
    elaboratesWithYosys: true,
    needsLibertyFiles: true,
  );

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

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  Stream<Violation> run(LintRunRequest request) async* {
    _cancelled = false;
    final libertyGroups = <String, List<String>>{
      for (final entry in request.libertyGroups.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value,
    };
    if (libertyGroups.isEmpty || request.sourceFiles.isEmpty) return;
    final firstSource = request.sourceFiles.first;

    // A netlist missing some of its files is not a smaller netlist: the
    // instances it cannot see would pass unchecked.
    if (request.droppedSources.isNotEmpty) {
      yield _failure(
        GateLevelRules.elaborationFailed,
        'Gate-level checks did not run: ${request.droppedSources.length} '
        'source file(s) were left out because this engine reads Verilog, '
        'SystemVerilog and VHDL only '
        '(${request.droppedSources.take(3).join(', ')}).',
        file: request.droppedSources.first,
      );
      return;
    }

    // The cells and the cell lists, read off the UI isolate.
    final prepared = await _offload<_Prepared>(
      _prepareJob(groups: libertyGroups, lists: request.dontUseCellLists),
    );
    if (prepared == null) return;
    if (prepared.failure case final GateLevelFinding failure) {
      yield _violationFor(failure, request, firstSource);
      return;
    }
    final library = prepared.library!;
    final inputs = GateLevelInputs(
      dontUseLists: prepared.lists,
      tieCells: request.tieCells,
      supplyNets: request.supplyNets,
    );

    // SystemVerilog goes through yosys-slang when this Yosys has it, as it
    // does for the yosys, cdc and netlist engines: the built-in
    // `read_verilog -sv` stops on packages and the other constructs ordinary
    // SystemVerilog RTL uses. A Verilog-only netlist keeps the built-in
    // reader and never probes.
    final hasSystemVerilog = yosysSourcesFor(
      request,
    ).any((s) => s.language == YosysSourceLanguage.systemVerilog);
    final slang = hasSystemVerilog && await _hasSlang(request);
    if (_cancelled) return;

    final elaborated = await elaborateDesign(
      request,
      engineId: id,
      processRunner: processRunner,
      tempDirectory: tempDirectory,
      bundledBinaryResolver: bundledBinaryResolver,
      libertyFiles: request.libertyFiles,
      frontend: slang ? YosysFrontend.slang : YosysFrontend.verilog,
      slangOptions: slang ? slangOptions : const <String>[],
      // `flatten` puts every instance in the top module under its
      // hierarchical name, with the constants its parents pass down already
      // on its pins. `opt` stays out: it folds constants and removes
      // undriven logic, which is exactly what the checks look for.
      extraCommands: this.options.flatten
          ? const <String>['flatten']
          : const <String>[],
      keepNetlist: true,
    );
    switch (elaborated) {
      case DesignElaborationFailed(:final stderr):
        yield _elaborationFailure(
          stderr,
          library,
          firstSource,
          builtInSystemVerilog: hasSystemVerilog && !slang,
        );
        return;
      case DesignElaborated():
        break;
    }

    final file = elaborated.netlistFile;
    final rawJson = elaborated.rawJson;
    final topModule = request.topModule;
    final options = this.options;
    final Object? outcome;
    try {
      if (_cancelled) return;
      outcome = await _offload<Object>(() {
        try {
          return checkGateLevelNetlist(
            read: file != null
                ? readJsonFile(file.path)
                : readJsonString(rawJson),
            library: library,
            inputs: inputs,
            topModule: topModule,
            options: options,
          );
        } on Object catch (e) {
          return 'The netlist Yosys wrote could not be read: $e';
        }
      });
    } finally {
      if (file != null) _remove(file);
    }
    if (outcome == null) return;
    if (outcome is String) {
      yield _failure(
        GateLevelRules.elaborationFailed,
        outcome,
        file: firstSource,
      );
      return;
    }
    final paths = YosysSpanPathResolver(request);
    for (final finding in outcome as List<GateLevelFinding>) {
      yield _violationFor(finding, request, firstSource, paths: paths);
    }
  }

  /// Runs [job] on another isolate; `null` when the run was cancelled.
  Future<T?> _offload<T extends Object>(T Function() job) async {
    final task = runOffloaded<Object>(job);
    _task = task;
    try {
      return await task.result as T;
    } on OffloadCancelled {
      return null;
    } finally {
      if (identical(_task, task)) _task = null;
    }
  }

  /// The job that reads every Liberty file of [groups] and every cell list
  /// of [lists], built in a static context so it captures only them.
  static _Prepared Function() _prepareJob({
    required Map<String, List<String>> groups,
    required List<String> lists,
  }) => () {
    final reads = <String, LibertyRead>{};
    final libraries = <String, List<LibertyLibrary>>{};
    for (final entry in groups.entries) {
      for (final path in entry.value) {
        final read = reads.putIfAbsent(path, () => readLibertyFile(path));
        final error = read.error;
        if (error != null) {
          return _Prepared.failed(
            GateLevelFinding(
              ruleId: GateLevelRules.elaborationFailed,
              severity: Severity.error,
              message:
                  'Gate-level checks did not run: ${p.basename(path)} cannot '
                  'be read as Liberty (${error.message}).',
              file: path,
              line: error.line ?? 1,
              analysisFailed: true,
            ),
          );
        }
        (libraries[entry.key] ??= <LibertyLibrary>[]).add(read.library!);
      }
    }
    final cellLists = <GateLevelCellList>[];
    for (final path in lists) {
      try {
        cellLists.add(
          GateLevelCellList(path, parseCellList(File(path).readAsStringSync())),
        );
      } on FileSystemException catch (e) {
        return _Prepared.failed(
          GateLevelFinding(
            ruleId: GateLevelRules.elaborationFailed,
            severity: Severity.error,
            message:
                'Gate-level checks did not run: the cell list '
                '${p.basename(path)} cannot be read (${e.message}).',
            file: path,
            line: 1,
            analysisFailed: true,
          ),
        );
      }
    }
    return _Prepared(buildGateLevelLibrary(libraries), cellLists);
  };

  /// Appended to an elaboration failure of a run that read SystemVerilog
  /// with the built-in reader.
  static const String _noSlangNote =
      '\nThis Yosys has no yosys-slang frontend, so SystemVerilog was read '
      'with the built-in reader, which stops on packages and other '
      'SystemVerilog constructs. A Yosys with yosys-slang (the OSS CAD '
      'Suite) reads them.';

  /// Whether the Yosys this run starts has the yosys-slang frontend (cached
  /// per executable by `crux_yosys`).
  Future<bool> _hasSlang(LintRunRequest request) => YosysAvailabilityService(
    runner: EngineYosysProcessRunner(processRunner),
    executableNameOverride: yosysExecutableFor(
      request.binary,
      resolver: bundledBinaryResolver,
    ),
  ).probeSlang();

  /// The finding for a Yosys run that ended on the design.
  /// [builtInSystemVerilog] says the run read SystemVerilog with Yosys's
  /// built-in reader because this Yosys has no yosys-slang.
  Violation _elaborationFailure(
    String stderr,
    GateLevelLibrary library,
    String firstSource, {
    bool builtInSystemVerilog = false,
  }) {
    final powered = poweredConnectionsIn(stderr, library);
    if (powered.isNotEmpty) {
      final first = powered.first;
      final pins = <String>{for (final c in powered) c.pin}.toList()..sort();
      return _failure(
        GateLevelRules.poweredNetlist,
        'Gate-level checks did not run: the netlist connects power and ground '
        'pins (${pins.join(', ')}; first on `${first.instance}`, a '
        '`${first.cell}`), which Yosys does not read from Liberty. Give the '
        'netlist without power connections (flows such as LibreLane write '
        'both).',
        file: firstSource,
        raw: <String, dynamic>{'instance': first.instance, 'cell': first.cell},
      );
    }
    return _failure(
      GateLevelRules.elaborationFailed,
      'Gate-level checks did not run: Yosys could not elaborate the design: '
      '${stderr.trim()}${builtInSystemVerilog ? _noSlangNote : ''}',
      file: firstSource,
    );
  }

  Violation _failure(
    String ruleId,
    String message, {
    required String file,
    Map<String, dynamic> raw = const <String, dynamic>{},
  }) => Violation(
    engineId: id,
    ruleId: '$engineId/$ruleId',
    severity: Severity.error,
    message: message,
    location: SourceLocation(file: file, line: 1, column: 1),
    raw: <String, dynamic>{...raw, Violation.analysisFailedKey: true},
  );

  Violation _violationFor(
    GateLevelFinding finding,
    LintRunRequest request,
    String firstSource, {
    YosysSpanPathResolver? paths,
  }) {
    final span = CdcSourceSpan.parse(finding.src);
    final SourceLocation location;
    if (span != null) {
      location = SourceLocation(
        file: paths?.resolve(span.file) ?? span.file,
        line: span.line,
        column: span.column,
      );
    } else {
      location = SourceLocation(
        file: finding.file ?? firstSource,
        line: finding.line ?? 1,
        column: 1,
      );
    }
    return Violation(
      engineId: id,
      ruleId: '$engineId/${finding.ruleId}',
      severity: finding.severity,
      message: finding.message,
      location: location,
      raw: <String, dynamic>{
        if (finding.instance != null) 'instance': finding.instance,
        if (finding.cell != null) 'cell': finding.cell,
        if (finding.pin != null) 'pin': finding.pin,
        if (finding.net != null) 'net': finding.net,
        if (finding.analysisFailed) Violation.analysisFailedKey: true,
      },
    );
  }

  static void _remove(File file) {
    try {
      file.deleteSync();
    } on FileSystemException {
      // A temp file left behind is not worth failing the run over.
    }
  }

  @override
  void cancel() {
    _cancelled = true;
    _task?.cancel();
    _task = null;
  }
}

/// What reading the Liberty files and cell lists gave.
class _Prepared {
  _Prepared(GateLevelLibrary this.library, this.lists) : failure = null;

  _Prepared.failed(GateLevelFinding this.failure)
    : library = null,
      lists = const <GateLevelCellList>[];

  final GateLevelLibrary? library;
  final List<GateLevelCellList> lists;
  final GateLevelFinding? failure;
}
