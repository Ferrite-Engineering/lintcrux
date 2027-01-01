// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show Directory, File, FileSystemException;

import 'package:crux_netlist/crux_netlist.dart';
import 'package:crux_yosys/crux_yosys.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/bundled_binary_resolver.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/cdc/sv_package_use.dart';
import 'package:lintcrux/services/engines/netlist/enable_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/enable_rules.dart';
import 'package:lintcrux/services/engines/netlist/flat_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';
import 'package:lintcrux/services/engines/netlist/iob_flop_rule.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:lintcrux/services/engines/netlist/sync_in_srl_rule.dart';
import 'package:lintcrux/services/engines/netlist/unreset_control_rule.dart';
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
/// function over the document: `netlist/initial-value` (lintcrux#71), and
/// `netlist/strobe-from-logic` and `netlist/enable-from-logic` (lintcrux#72).
/// Every rule is off until the project turns it on
/// (`perEngineOptions.netlist.rules`, see [NetlistRules]), and with none on
/// the engine is not run at all ([EngineCapabilities.runsOnlyWithEnabledRules]).
///
/// One Yosys run serves every enabled rule. The design is read the way the
/// CDC engine reads it (yosys-slang when the Yosys has it, else
/// `read_verilog -sv`), elaborated, and written at each [NetlistStage] an
/// enabled rule needs: straight after `proc`, and after
/// `flatten; opt_expr; opt_clean; opt_dff; opt_clean` ([flattenedPasses]).
/// Findings are ordinary [Violation]s with the declaration as their
/// location, so waivers, baselines, SARIF and cross-probe need nothing
/// specific to this engine.
class NetlistEngine implements LintEngine, SynthesizingEngine {
  /// Creates the engine. Like CDC it starts no binary of its own: it runs the
  /// Yosys [LintRunRequest.binary] names (see `binaryEngineIdFor`).
  NetlistEngine({
    this.processRunner = const DefaultProcessRunner(),
    this.tempDirectory,
    this.bundledBinaryResolver = const BundledBinaryResolver(),
    this.initialValueReader = const InitialValueReader(),
    this.flatNetlistReader = const FlatNetlistReader(),
    this.enableNetlistReader = const EnableNetlistReader(),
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

  /// Reads the flattened netlist for `netlist/unreset-control`.
  final FlatNetlistReader flatNetlistReader;

  /// Reads the flattened netlist for `netlist/strobe-from-logic` and
  /// `netlist/enable-from-logic`.
  final EnableNetlistReader enableNetlistReader;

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
  /// into a Yosys command: a double quote or a semicolon (the path is
  /// double-quoted there, so white space is fine; a newline cannot be
  /// quoted either).
  static final RegExp unsafeIntermediatePath = RegExp(r'["\n\r;]');

  /// The Yosys-shipped Xilinx primitive library read as black boxes under
  /// yosys-slang while `iob-flop` or `sync-in-srl` is on: DDR registers,
  /// differential buffers, serializers, delays, clock generators,
  /// `STARTUPE2`. `+/` is Yosys's share directory. It lacks the fabric flops
  /// (`FDRE` and kin) and `IBUF`, `IBUFG`, `OBUF`, `OBUFT`, `IOBUF`, `BUFG`,
  /// `BUFGCTRL` and `BUFHCE` (`cells_sim.v` has those, as whiteboxes
  /// `write_json` refuses); the run declares them from
  /// [xilinxPrimitiveBlackBoxes].
  static const String slangBlackboxLibrary = '+/xilinx/cells_xtra.v';

  /// The `read_slang` option that lets an instance of a black box from
  /// [slangBlackboxLibrary] or [xilinxPrimitiveBlackBoxes] override a
  /// parameter.
  static const String slangBlackboxParamOverride =
      '-Wno-undefined-param-override';

  /// A top module name [yosysPlan] may pass to the synthesis command.
  static final RegExp _plainIdentifier = RegExp(r'^[A-Za-z_][A-Za-z0-9_$]*$');

  /// The commands after `proc` for the [stages] the enabled rules read, and
  /// which file each stage is written to.
  ///
  /// The last stage is the runner's own `write_json`; an earlier one is a
  /// `write_json` of its own, inserted before the passes that change the
  /// netlist: the `proc` netlist to [intermediatePath], the flattened one to
  /// [flattenedPath] when the mapped one follows it. [intermediate] is
  /// [NetlistStage.proc] when the proc netlist is such a snapshot, and
  /// [snapshots] names every snapshot's file. Measured on cv32e40p (28
  /// files, the OSS CAD Suite's Yosys 0.69 with yosys-slang): the whole run
  /// to `proc` and one `write_json` took 0.66 s, the same run with a second
  /// snapshot after `flatten; opt_dff` 0.43 s, within the noise of one
  /// process start. A second Yosys run would read and elaborate the design
  /// again, the dominant cost on a large design, so one run writes them all.
  ///
  /// The flattened stage ends with `opt_clean`, so a multiplexer `opt_dff`
  /// folded into a flop's enable no longer hangs off the input it read.
  /// The mapped stage runs [family]'s synthesis with `-flatten`, and with
  /// `-top` when [topModule] is a plain identifier.
  ///
  /// A snapshot is `write_json "<path>"` ([YosysScriptCommands.writeJson]):
  /// the path is quoted, so a temporary directory with white space in its
  /// path (a Windows user name with a space) is carried.
  ///
  /// Throws [ArgumentError] when a snapshot is needed and its path matches
  /// [unsafeIntermediatePath], or when the flattened snapshot is needed and
  /// [flattenedPath] is `null`.
  @visibleForTesting
  static ({
    List<String> extraCommands,
    NetlistStage? intermediate,
    Map<NetlistStage, String> snapshots,
  })
  yosysPlan(
    List<NetlistStage> stages, {
    required String intermediatePath,
    String? flattenedPath,
    String? topModule,
    NetlistTargetFamily family = NetlistTargetFamily.xilinx,
  }) {
    final wantsProc = stages.contains(NetlistStage.proc);
    final wantsFlat = stages.contains(NetlistStage.flattened);
    final wantsMapped = stages.contains(NetlistStage.mapped);
    if (!wantsFlat && !wantsMapped) {
      return (
        extraCommands: const <String>[],
        intermediate: null,
        snapshots: const <NetlistStage, String>{},
      );
    }
    // `crux_yosys` refuses a quote, a semicolon or a newline in a path it
    // writes into a command. Refused here with the same set; [run] checks the
    // same pattern first and reports it as a finding.
    String checked(String? path, String name) {
      if (path == null) {
        throw ArgumentError.notNull(name);
      }
      if (unsafeIntermediatePath.hasMatch(path)) {
        throw ArgumentError.value(
          path,
          name,
          'must not contain quotes, semicolons or newlines',
        );
      }
      return path;
    }

    final snapshots = <NetlistStage, String>{
      if (wantsProc)
        NetlistStage.proc: checked(intermediatePath, 'intermediatePath'),
      if (wantsFlat && wantsMapped)
        NetlistStage.flattened: checked(flattenedPath, 'flattenedPath'),
    };
    final top = topModule != null && _plainIdentifier.hasMatch(topModule)
        ? ' -top $topModule'
        : '';
    return (
      extraCommands: <String>[
        if (snapshots[NetlistStage.proc] case final String path)
          YosysScriptCommands.writeJson(path),
        ...flattenedPasses,
        if (wantsMapped) ...<String>[
          if (snapshots[NetlistStage.flattened] case final String path)
            YosysScriptCommands.writeJson(path),
          '${family.synthCommand} -flatten$top',
        ],
      ],
      intermediate: wantsProc ? NetlistStage.proc : null,
      snapshots: Map<NetlistStage, String>.unmodifiable(snapshots),
    );
  }

  /// The passes after `proc` that give [NetlistStage.flattened]: the flow
  /// lintcrux#58 asked for, and the one lintcrux#72 needs. `opt_expr` and
  /// `opt_clean` simplify the logic and drop what nothing reads, so
  /// `opt_dff` can turn a hold (a flop fed back through a multiplexer) into
  /// an enable on the flop's EN pin and a clear into a synchronous reset.
  /// The `opt_clean` after it removes the multiplexers `opt_dff` made dead,
  /// which would otherwise read the enable a second time. No `opt_merge`:
  /// two equal expressions stay two nets, as written.
  static const List<String> flattenedPasses = <String>[
    'flatten',
    'opt_expr',
    'opt_clean',
    'opt_dff',
    'opt_clean',
  ];

  /// Whether this run synthesizes: `sync-in-srl` is on and the project
  /// names a target family the rule knows. Without one the rule is dropped
  /// (`netlist/needs-target-family`) and the run only elaborates, so it
  /// keeps the elaboration budget.
  @override
  bool synthesizes(LintRunRequest request) {
    final raw = request.options[NetlistRules.rulesOption];
    if (raw != null && raw is! List) return false;
    if (!NetlistRules.selectionFrom(
      request.options,
    ).enabled.contains(NetlistRules.syncInSrl)) {
      return false;
    }
    return NetlistRules.targetFamilyFrom(request.options).$1 != null;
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
    var selection = NetlistRules.selectionFrom(request.options);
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
    // A setting the enabled rules read, given in a shape they cannot use, is
    // said before Yosys starts, never read as "nothing to check".
    final problems = <String>[
      if (selection.enabled.contains(NetlistRules.strobeFromLogic))
        ?EnableRuleSettings.strobeNames(request.options).problem,
      if (selection.enabled.contains(NetlistRules.enableFromLogic))
        ?EnableRuleSettings.enableFanOut(request.options).problem,
    ];
    if (problems.isNotEmpty) {
      yield didNotRun(
        'invalid-option',
        'Netlist rules did not run: ${problems.join(' ')}',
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

    // `sync-in-srl` maps the design to a family's cells, so it needs to know
    // which family. Without one it is said and left out; the other rules
    // still run.
    var family = NetlistTargetFamily.xilinx;
    if (selection.enabled.contains(NetlistRules.syncInSrl)) {
      final (named, raw) = NetlistRules.targetFamilyFrom(request.options);
      if (named != null) {
        family = named;
      } else {
        final families = NetlistTargetFamily.values
            .map((f) => '"${f.id}"')
            .join(', ');
        yield didNotRun(
          'needs-target-family',
          'netlist/sync-in-srl did not run: it synthesizes the design for '
              'its target family, and '
              '${raw == null ? 'the project names none' : 'the project names "$raw", which is not one it knows'}. '
              'Set "perEngineOptions": {"netlist": {"targetFamily": '
              '"xilinx"}} in the project file, or pick the family in '
              'Settings > Engines. Families: $families.',
          fallback,
        );
        selection = selection.without(NetlistRules.syncInSrl);
        if (selection.enabled.isEmpty) return;
      }
    }

    final hasSystemVerilog = yosysSourcesFor(
      request,
    ).any((s) => s.language == YosysSourceLanguage.systemVerilog);
    final slang = hasSystemVerilog && await _hasSlang(request);

    final temp = tempDirectory ?? Directory.systemTemp;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final intermediate = File(
      p.join(temp.path, 'lintcrux-netlist-$stamp.json'),
    );
    final flattenedSnapshot = File(
      p.join(temp.path, 'lintcrux-netlist-$stamp-flat.json'),
    );
    // The path [yosysPlan] would refuse, checked here so the refusal is a
    // finding, never a stream error. Only a run reading more than one stage
    // writes an intermediate snapshot, and only a temp directory with a
    // quote, a semicolon or a newline in its path is refused: white space is
    // carried by the quoted `write_json`.
    if (selection.stages.length > 1 &&
        unsafeIntermediatePath.hasMatch(intermediate.path)) {
      yield didNotRun(
        'elaboration-failed',
        'Netlist rules did not run: the enabled rules need a second netlist '
            'snapshot, written to the temporary directory '
            '${temp.path}, and that path contains a quote, a semicolon or a '
            'newline, which a Yosys command cannot carry. Point TMPDIR '
            '(TEMP on Windows) at a directory whose path has none of them.',
        fallback,
      );
      return;
    }
    // The black boxes a yosys-slang read needs for the flops a design
    // instantiates by hand; removed with the other temporary files.
    final flopStubs = File(
      p.join(temp.path, 'lintcrux-netlist-$stamp-prims.v'),
    );
    final plan = yosysPlan(
      selection.stages,
      intermediatePath: intermediate.path,
      flattenedPath: flattenedSnapshot.path,
      topModule: request.topModule,
      family: family,
    );
    // The rules over the flattened and mapped design read vendor primitives
    // as black boxes of their own type: a design that instantiates `ODDR`
    // without defining it still elaborates.
    final blackBoxes =
        selection.enabled.contains(NetlistRules.iobFlop) ||
        selection.enabled.contains(NetlistRules.syncInSrl);
    final slangBlackBoxes = slang && blackBoxes;
    final DesignElaboration elaborated;
    try {
      if (slangBlackBoxes) {
        flopStubs.writeAsStringSync(xilinxPrimitiveBlackBoxes());
      }
      elaborated = await elaborateDesign(
        request,
        engineId: id,
        processRunner: processRunner,
        tempDirectory: tempDirectory,
        bundledBinaryResolver: bundledBinaryResolver,
        extraCommands: plan.extraCommands,
        frontend: slang ? YosysFrontend.slang : YosysFrontend.verilog,
        slangOptions: !slang
            ? const <String>[]
            : <String>[
                ...slangOptions,
                // A black box read with `read_verilog -lib` has parameters
                // slang cannot see, and an instance that sets one
                // (`IBUF #(.IOSTANDARD("LVCMOS33"))`) is not an error.
                if (slangBlackBoxes) slangBlackboxParamOverride,
              ],
        keepNetlist: true,
        allowUndefinedModules: blackBoxes,
        // yosys-slang refuses an instance of a module no source defines, so a
        // vendor primitive has to be defined where it reads: as the black
        // boxes Yosys ships for Xilinx plus the buffers and flops declared here.
        blackboxVerilogFiles: slangBlackBoxes
            ? <String>[slangBlackboxLibrary, flopStubs.path]
            : const <String>[],
      );
    } on FileSystemException catch (e) {
      yield didNotRun(
        'elaboration-failed',
        'Netlist rules did not run: the temporary directory ${temp.path} '
            'could not be written (${e.message}).',
        fallback,
      );
      return;
    } finally {
      _remove(flopStubs);
    }

    final File? last;
    switch (elaborated) {
      case DesignElaborated(:final netlistFile):
        last = netlistFile;
      case DesignElaborationFailed(:final stderr):
        _remove(intermediate);
        _remove(flattenedSnapshot);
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
        stage: switch (plan.snapshots[stage]) {
          final String path => File(path),
          null => last,
        },
    };
    try {
      if (_cancelRequested) return;
      final paths = YosysSpanPathResolver(request);
      // The flattened netlist is read once for both rules that use it.
      EnableNetlistScan? enableScan;
      final netlists = _NetlistCache(request.topModule);
      for (final rule in selection.enabled) {
        if (rule.reads.any((stage) => files[stage] == null)) continue;
        final List<Violation> found;
        try {
          found = _runRule(
            rule,
            files,
            netlists,
            request,
            paths,
            fallback,
            family,
            () => enableScan ??= enableNetlistReader.readFile(
              files[NetlistStage.flattened]!,
              topModule: request.topModule,
            ),
          );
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
      _remove(flattenedSnapshot);
      if (last != null) _remove(last);
    }
  }

  List<Violation> _runRule(
    NetlistRule rule,
    Map<NetlistStage, File?> files,
    _NetlistCache netlists,
    LintRunRequest request,
    YosysSpanPathResolver paths,
    SourceLocation fallback,
    NetlistTargetFamily family,
    EnableNetlistScan Function() enableScan,
  ) {
    if (rule == NetlistRules.initialValue) {
      final scan = initialValueReader.readFile(
        files[NetlistStage.proc]!,
        topModule: request.topModule,
      );
      return <Violation>[
        for (final f in InitialValueRule.findings(scan))
          initialValueViolation(f, paths, fallback),
      ];
    }
    if (rule == NetlistRules.unresetControl) {
      final model = flatNetlistReader.readFile(
        files[NetlistStage.flattened]!,
        topModule: request.topModule,
      );
      return <Violation>[
        for (final f in UnresetControlRule.findings(model))
          unresetControlViolation(f, paths, fallback),
      ];
    }
    if (rule == NetlistRules.strobeFromLogic) {
      // Checked before Yosys ran: a problem never reaches here.
      final patterns = EnableRuleSettings.strobeNames(request.options).patterns;
      if (patterns == null) return const <Violation>[];
      return <Violation>[
        for (final f in StrobeFromLogicRule.findings(enableScan(), patterns))
          enableViolation(f, paths, fallback),
      ];
    }
    if (rule == NetlistRules.enableFromLogic) {
      final threshold = EnableRuleSettings.enableFanOut(
        request.options,
      ).threshold;
      if (threshold == null) return const <Violation>[];
      return <Violation>[
        for (final f in EnableFromLogicRule.findings(enableScan(), threshold))
          enableViolation(f, paths, fallback, threshold: threshold),
      ];
    }
    if (rule == NetlistRules.iobFlop) {
      final module = netlists.module(files[NetlistStage.flattened]!);
      return <Violation>[
        for (final f in IobFlopRule.findings(module))
          iobFlopViolation(f, paths, fallback),
      ];
    }
    if (rule == NetlistRules.syncInSrl) {
      final premapFile = files[NetlistStage.flattened]!;
      final premap = netlists.module(premapFile);
      final synchronizers = const CdcDomainAnalysis()
          .analyze(netlists.netlist(premapFile), topModuleName: premap.name)
          .synchronizerFlops;
      final mapped = netlists.module(files[NetlistStage.mapped]!);
      return <Violation>[
        for (final f in SyncInSrlRule.findings(
          premap: premap,
          mapped: mapped,
          synchronizers: synchronizers,
          family: family,
        ))
          syncInSrlViolation(f, family, paths, fallback),
      ];
    }
    return const <Violation>[];
  }

  /// The [Violation] for one `netlist/unreset-control` finding, at the block
  /// that writes the register (its flop's `src`), else its declaration.
  @visibleForTesting
  Violation unresetControlViolation(
    UnresetControlFinding finding,
    YosysSpanPathResolver paths,
    SourceLocation fallback,
  ) {
    SourceLocation? locate(String? src) {
      final span = CdcSourceSpan.parse(src);
      return span == null
          ? null
          : SourceLocation(
              file: paths.resolve(span.file),
              line: span.line,
              column: span.column,
            );
    }

    String? at(String? src) {
      final span = CdcSourceSpan.parse(src);
      return span == null ? null : '${p.basename(span.file)}:${span.line}';
    }

    final hit = finding.control;
    final location =
        locate(finding.flop.src) ?? locate(finding.registerSrc) ?? fallback;
    final controlAt = at(hit.cell.src);
    final control = describeControl(hit, finding.register);
    final others = finding.otherControls;
    final related = <SourceLocation>[
      for (final src in <String?>[hit.cell.src, finding.registerSrc])
        if (locate(src) case final SourceLocation l when l != location) l,
    ];
    return Violation(
      engineId: id,
      ruleId: NetlistRules.unresetControl.id,
      severity: Severity.warning,
      message:
          '`${finding.register}` in module `${finding.module}` has no reset, '
          '${hit.path.isEmpty ? 'and it drives $control directly' : 'and '
                    'its value reaches $control through combinational '
                    'logic'}'
          '${controlAt == null ? '' : ' ($controlAt)'}. Out of reset it '
          'holds X, so that control input is X too: a 4-state simulation '
          'can lock up, and a 2-state one hides it. '
          '${others == 0 ? '' : 'It reaches $others other control '
                    'input${others == 1 ? '' : 's'} as well. '}'
          'Give it a reset, or mask the control input with a flop that has '
          'a reset and holds its reset value out of reset.',
      location: location,
      relatedLocations: List<SourceLocation>.unmodifiable(
        related.toSet().toList(),
      ),
      raw: <String, dynamic>{
        'module': finding.module,
        'register': finding.register,
        'control': control,
        'control_cell': hit.cell.name,
        'control_type': hit.cell.type,
        'control_port': hit.port,
        'path': <String>[
          finding.register,
          for (final cell in hit.path)
            switch (at(cell.src)) {
              final String where => '${cell.type} ($where)',
              null => cell.type,
            },
          if (controlAt == null)
            '${hit.port} of ${hit.cell.type}'
          else
            '${hit.port} of ${hit.cell.type} ($controlAt)',
        ],
        'other_controls': others,
        'masked_controls': finding.maskedControls,
        if (finding.mergeKey case final String key) MergeKey.rawKey: key,
      },
    );
  }

  SourceLocation _at(
    CdcSourceSpan? span,
    YosysSpanPathResolver paths,
    SourceLocation fallback,
  ) => span == null
      ? fallback
      : SourceLocation(
          file: paths.resolve(span.file),
          line: span.line,
          column: span.column,
        );

  /// The [Violation] for one `netlist/iob-flop` finding, at the port's
  /// declaration.
  @visibleForTesting
  Violation iobFlopViolation(
    IobFlopFinding finding,
    YosysSpanPathResolver paths,
    SourceLocation fallback,
  ) {
    final subject = finding.subject;
    final flop = finding.flop;
    final others = finding.alsoDrives.map((n) => '`$n`').join(', ');
    final what = switch (finding.reason) {
      IobFlopReason.inputThroughEnable =>
        'The input `$subject` reaches its flop${flop == null ? '' : ' `$flop`'} '
            "through a multiplexer (the flop's enable or synchronous "
            'reset), so there is logic between the pin and the flop',
      IobFlopReason.inputThroughLogic =>
        'The input `$subject` passes through logic before it reaches any '
            'flop',
      IobFlopReason.outputFromLogic =>
        'The output `$subject` is driven by logic, not straight from a '
            'flop',
      IobFlopReason.outputFromInput =>
        'The output `$subject` is driven straight from the input $others, '
            'with no flop in between',
      IobFlopReason.outputFlopShared =>
        'The output `$subject` comes from the flop'
            '${flop == null ? '' : ' `$flop`'}, which also drives $others',
    };
    final fix = switch (finding.reason) {
      IobFlopReason.inputThroughEnable || IobFlopReason.inputThroughLogic =>
        'Register the pin first, in a flop that takes it directly, and '
            "use that flop's output instead.",
      IobFlopReason.outputFromLogic ||
      IobFlopReason.outputFromInput => 'Drive the pin from a flop of its own.',
      IobFlopReason.outputFlopShared =>
        'Give the output a flop of its own, and drive the other logic '
            'from a copy.',
    };
    return Violation(
      engineId: id,
      ruleId: NetlistRules.iobFlop.id,
      severity: Severity.warning,
      message:
          '$what. No flop can sit in the I/O tile for this pin (an IOB '
          'flop), so its timing depends on place and route. $fix',
      location: _at(finding.span, paths, fallback),
      raw: <String, dynamic>{
        'port': finding.port,
        'direction': finding.direction,
        'reason': finding.reason.name,
        'bits': finding.bits,
        'flop': ?flop,
        if (finding.alsoDrives.isNotEmpty) 'alsoDrives': finding.alsoDrives,
      },
    );
  }

  /// The [Violation] for one `netlist/strobe-from-logic` or
  /// `netlist/enable-from-logic` finding, at the cell that drives the
  /// signal: where the fix goes. [threshold] is the structural rule's.
  @visibleForTesting
  Violation enableViolation(
    EnableFinding finding,
    YosysSpanPathResolver paths,
    SourceLocation fallback, {
    int? threshold,
  }) {
    SourceLocation at(CdcSourceSpan? span) => span == null
        ? fallback
        : SourceLocation(
            file: paths.resolve(span.file),
            line: span.line,
            column: span.column,
          );
    final driver =
        '${EnableDrivers.describe(finding.driverType)} '
        '(`${finding.driverType}`)';
    final signal = finding.signal;
    final net = finding.net;
    final named = signal == null
        ? null
        : '`$signal`${net != null && net != signal && finding.instances == 1 ? ' (`$net`)' : ''}';
    final instances = finding.instances > 1
        ? ' in ${finding.instances} instances'
        : '';
    final enables = finding.registers == 0
        ? ''
        : ', among them the enable of ${_count(finding.registers, 'register')} '
              '(${_count(finding.flipFlops, 'flip-flop')})';
    final fanOut =
        'Its fan-out is ${_count(finding.fanOut, 'cell input')}$enables.';
    final String message;
    if (finding.rule == NetlistRules.enableFromLogic) {
      final subject = named == null
          ? 'A net the design does not name, driven by $driver,'
          : '$named, driven by $driver,';
      const shared =
          'A shared enable from logic puts that logic in the path of every '
          'flip-flop it enables; a flop does not (compute it one cycle '
          'early).';
      final enablesWhat =
          '$subject is the enable of '
          '${_count(finding.registers, 'register')} '
          '(${_count(finding.flipFlops, 'flip-flop')})$instances';
      message = finding.counterTick
          ? '$enablesWhat, and its logic compares a counter with a constant: '
                'a counter tick, reported from '
                '${_count(EnableFromLogicRule.counterTickThreshold, 'register')} '
                'whatever the fan-out threshold. $shared $fanOut'
          : '$enablesWhat, at or above the fan-out threshold of $threshold. '
                '$shared $fanOut If this enable is logic by design, such as a '
                'stall or a handshake, raise '
                'perEngineOptions.netlist.${NetlistRules.enableFanOutOption}.';
    } else {
      message =
          '$named is driven by $driver$instances, not a flop. A tick, strobe '
          "or clock enable should be a flop's Q, a constant or an input: "
          'logic in its place sits in the path of everything it drives, and '
          'can glitch. Register it instead, computed one cycle early. '
          '$fanOut';
    }
    return Violation(
      engineId: id,
      ruleId: finding.rule.id,
      severity: Severity.warning,
      message: message,
      location: at(finding.span),
      relatedLocations: <SourceLocation>[
        if (finding.declaration != null && finding.declaration != finding.span)
          at(finding.declaration),
      ],
      raw: <String, dynamic>{
        'module': finding.module,
        'signal': ?signal,
        'net': ?net,
        'driver': finding.driverType,
        'fan_out': finding.fanOut,
        'enable_registers': finding.registers,
        'enable_flip_flops': finding.flipFlops,
        'instances': finding.instances,
        'threshold': ?threshold,
        if (finding.rule == NetlistRules.enableFromLogic)
          'counter_tick': finding.counterTick,
      },
    );
  }

  /// The [Violation] for one `netlist/sync-in-srl` finding, at the first
  /// synchronizer stage's declaration.
  @visibleForTesting
  Violation syncInSrlViolation(
    SyncInSrlFinding finding,
    NetlistTargetFamily family,
    YosysSpanPathResolver paths,
    SourceLocation fallback,
  ) {
    final stages = finding.stages.map((n) => '`$n`').join(', ');
    final plural = finding.stages.length == 1
        ? 'the synchronizer flop $stages'
        : 'the synchronizer flops $stages';
    final what = finding.tieBack == SrlTieBack.none
        ? 'Synthesis (`${family.synthCommand}`) made the shift-register LUT '
              '`${finding.cell}` (`${finding.cellType}`) and kept no name '
              'tying it to the flops it holds. After synthesis $plural '
              '${finding.stages.length == 1 ? 'is' : 'are'} no longer a '
              'flop, and no other shift-register LUT accounts for '
              '${finding.stages.length == 1 ? 'it' : 'them'}, so this one '
              'is taken to hold ${finding.stages.length == 1 ? 'it' : 'them'}'
        : 'Synthesis (`${family.synthCommand}`) packed $plural into one '
              'shift-register LUT (`${finding.cellType}`)';
    return Violation(
      engineId: id,
      ruleId: NetlistRules.syncInSrl.id,
      severity: Severity.error,
      message:
          '$what. A shift-register LUT '
          "has none of a flop's metastability settling time, so the "
          'synchronizer no longer protects its crossing, `ASYNC_REG` or '
          'not (YosysHQ/yosys#6567). Keep the stages flops: give them a '
          'reset, which Yosys does not pack into a shift register, or '
          'synthesize with `${family.synthCommand} -nosrl`.',
      location: _at(finding.span, paths, fallback),
      raw: <String, dynamic>{
        'cell': finding.cell,
        'cellType': finding.cellType,
        'stages': finding.stages,
        'chain': finding.chain,
        'tieBack': finding.tieBack.name,
        if (finding.depth case final int depth) 'depth': depth,
        'family': family.id,
      },
    );
  }

  /// The control input [hit] names, as a phrase: "its own enable", "the
  /// enable of `cnt`", "the select of a multiplexer (`$mux`)", "the write
  /// enable of memory `mem`". [register] is the unreset register.
  @visibleForTesting
  static String describeControl(UnresetControlHit hit, String register) {
    final target = hit.targetRegister;
    if (target != null) {
      final pin = switch (hit.port) {
        'EN' => 'enable',
        'SRST' => 'synchronous reset',
        'ARST' => 'asynchronous reset',
        'SET' => 'asynchronous set',
        'CLR' => 'asynchronous clear',
        final other => '$other input',
      };
      return target == register ? 'its own $pin' : 'the $pin of `$target`';
    }
    if (UnresetControlRule.muxCells.contains(hit.cell.type)) {
      return 'the select of a multiplexer (`${hit.cell.type}`)';
    }
    final memory = (hit.cell.parameters['MEMID'] ?? '').replaceFirst(
      RegExp(r'^\\'),
      '',
    );
    final write = hit.port == 'WR_EN' || hit.cell.type.startsWith(r'$memwr');
    final kind = write ? 'write enable' : 'read enable';
    return memory.isEmpty ? 'a memory $kind' : 'the $kind of memory `$memory`';
  }

  static String _count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';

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

/// Each netlist file of one run, read once however many rules read it.
class _NetlistCache {
  _NetlistCache(this.topModule);

  final String? topModule;
  final Map<String, NetlistModel> _read = <String, NetlistModel>{};

  NetlistModel netlist(File file) => _read.putIfAbsent(
    file.path,
    () => const CdcNetlistReader(
      keepNetSource: true,
    ).readFile(file, topModule: topModule),
  );

  /// The top module of [file]. Throws [FormatException] when it has none,
  /// which the engine reports as a netlist it could not read.
  Module module(File file) {
    final model = netlist(file);
    final module = topModule != null
        ? model.modules[topModule]
        : model.topModule;
    if (module == null) {
      throw FormatException(
        'the netlist has no top module${topModule == null ? '' : ' `$topModule`'}',
      );
    }
    return module;
  }
}
