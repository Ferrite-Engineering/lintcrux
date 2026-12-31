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
import 'package:lintcrux/services/engines/cdc/cdc_input_declarations.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:lintcrux/services/engines/cdc/cdc_offload.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/cdc/sv_package_use.dart';
import 'package:lintcrux/services/engines/test_mode_pins.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/engines/yosys/yosys_engine_support.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Clock-domain-crossing analysis as a LintCrux engine.
///
/// **One more engine in the existing pipeline, not a new product.** Findings
/// are ordinary [Violation]s, so they flow through the existing violation
/// store, waivers, trends, SARIF export and CXP cross-probe with no
/// CDC-specific code in any of those paths: this file is a translator from
/// crossings to violations and nothing more.
///
/// **Scope, stated plainly because over-claiming here is the real risk.** This
/// is *structural CDC lint*, not sign-off CDC. It has no clock-relationship
/// model — every pair of distinct clock nets is treated as asynchronous — and
/// it does not do reset-domain analysis. Its reconvergence check follows a
/// synchronized signal through combinational logic to the next flop only, and
/// names the flops that combine two of them. A tool that flags
/// five thousand crossings on a chip, of which nearly all are fine, teaches
/// engineers to ignore it and takes the rest of the suite's credibility with
/// it. The bounded honest version ships first on purpose.
class CdcEngine implements LintEngine {
  /// Creates the engine.
  ///
  /// CDC starts no binary of its own: it runs Yosys, resolved from
  /// [LintRunRequest.binary] per run (see [yosysExecutableFor]). The planner
  /// hands it the Yosys binary configuration (see `binaryEngineIdFor`).
  /// [processRunner] and [tempDirectory] are the seams handed to the
  /// `YosysRunner` built for each run.
  CdcEngine({
    this.processRunner = const DefaultProcessRunner(),
    this.tempDirectory,
    this.analysis = const CdcDomainAnalysis(),
    this.netlistReader = const CdcNetlistReader(),
    this.bundledBinaryResolver = const BundledBinaryResolver(),
  });

  /// Spawns Yosys and its version probe.
  final ProcessRunner processRunner;

  /// Where Yosys writes its `write_json` output; `null` is the system temp
  /// directory.
  final Directory? tempDirectory;

  /// Bundled-binary resolver, consulted when [EngineBinaryConfig.source]
  /// is [EngineBinarySource.bundled].
  final BundledBinaryResolver bundledBinaryResolver;

  /// The domain analysis. Injectable so the engine can be tested without
  /// re-deriving crossings.
  final CdcDomainAnalysis analysis;

  /// The analysis to use for one run.
  ///
  /// A hook rather than a plain field read because the Pro overlay's analysis
  /// depends on the *request*: it loads `cdc.yaml` from the directory holding
  /// the sources, so it cannot be fixed at construction time. Open core has no
  /// per-run input and returns [analysis] unchanged.
  ///
  /// Resolving constraints from the source directory rather than from a
  /// provider is deliberate — it is the one approach that works identically in
  /// the GUI and in `lintcrux --ci`, and CI is where a CDC gate actually
  /// belongs.
  @protected
  @visibleForOverriding
  CdcDomainAnalysis analysisFor(LintRunRequest request) => analysis;

  /// What [request] declares about the design's top-level inputs: the
  /// asynchronous ones its `asyncInputs` option names
  /// ([kCdcAsyncInputsOption], which `--cdc-async-input` adds to), and the
  /// synchronous ones its SDC and XDC files give a `set_input_delay -clock`.
  ///
  /// Not a hook: a tier's own declarations (Pro's `cdc.yaml`
  /// `async_inputs:`) arrive on the analysis [analysisFor] returns, its
  /// `inputDeclarations`, so the tier is decided once per run.
  Future<CdcInputDeclarations> _inputDeclarationsFor(
    LintRunRequest request,
  ) async => asyncInputsFromOptions(
    request.options,
  ).merge(await synchronousInputsFromConstraints(request.constraintFiles));

  /// Reads the elaborated netlist, keeping only what the analysis uses.
  final CdcNetlistReader netlistReader;

  @override
  String get id => 'cdc';

  @override
  String get displayName => 'CDC';

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.verilog, HdlLanguage.systemVerilog},
    emitsStructuredOutput: true,
    // NOT CACHEABLE, and both reasons are load-bearing.
    //
    // The lint cache keys on (source fingerprints, request config, engine
    // version). For CDC the "engine version" is the *yosys* version, because
    // that is the only binary involved -- but the analysis itself is Dart in
    // this repo. So shipping an improved CDC analysis changes nothing about
    // the key, and every user with a warm cache keeps getting the old answer
    // from the new build. That is not a stale-data annoyance; it means a fix
    // cannot be delivered.
    //
    // Worse, the Pro layer reads `cdc.yaml` from beside the sources. It is not
    // in `sourceFiles`, so the key is blind to it: a user edits their
    // constraints, re-runs, and the findings do not move. The feature would
    // appear broken while working perfectly.
    //
    // The cost of opting out is one yosys invocation per run, which is what
    // the yosys check engine already pays.
    cacheable: false,
    elaboratesWithYosys: true,
    // CDC is whole-design analysis by nature: a crossing is a relationship
    // between two modules, so re-analysing one changed file in isolation would
    // answer a different question. Incremental is not merely unimplemented
    // here, it is not meaningful.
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

  @override
  Stream<Violation> run(LintRunRequest request) async* {
    _cancelRequested = false;
    // Refuse rather than analyse a design we only have part of.
    //
    // CDC elaborates the WHOLE design -- it needs `flatten` for a crossing
    // between two instances to be visible at all. If the language router
    // dropped sources for this engine (VHDL, today: the CDC engine declares
    // only Verilog and SystemVerilog), the survivors reference modules that
    // are no longer present, Yosys fails `hierarchy -check` with a
    // missing-module error, and the user is told CDC "could not elaborate
    // the design" with a Yosys diagnostic that names a module rather than
    // the real cause.
    //
    // A per-file linter can legitimately skip what it does not understand.
    // An analysis over a whole design cannot: a CDC report from a partial
    // netlist is not a smaller report, it is a wrong one -- the crossings it
    // cannot see are exactly the ones spanning the excluded language.
    if (request.droppedSources.isNotEmpty) {
      final dropped = request.droppedSources;
      final shown = dropped.take(3).join(', ');
      final more = dropped.length > 3 ? ' and ${dropped.length - 3} more' : '';
      yield Violation(
        engineId: id,
        ruleId: 'cdc/unsupported-sources',
        severity: Severity.error,
        message:
            'CDC analysis did not run: ${dropped.length} source file(s) were '
            'excluded because this engine supports Verilog and SystemVerilog '
            'only ($shown$more). CDC elaborates the whole design, so a result '
            'from the remaining files would miss any crossing that involves '
            'the excluded ones.',
        location: SourceLocation(file: dropped.first, line: 1, column: 1),
        raw: const <String, dynamic>{Violation.analysisFailedKey: true},
      );
      return;
    }

    // SystemVerilog goes through yosys-slang when this Yosys has it. The
    // built-in `read_verilog -sv` stops on package scoping, `void` functions
    // and other constructs every package-based design uses; slang reads the
    // language. Verilog-only designs keep the built-in reader.
    final hasSystemVerilog = yosysSourcesFor(
      request,
    ).any((s) => s.language == YosysSourceLanguage.systemVerilog);
    final inputs = await _inputDeclarationsFor(request);
    final slang = hasSystemVerilog && await _hasSlang(request);

    // The netlist stays on disk and is read as a stream: a flattened SoC
    // writes hundreds of megabytes of JSON (OpenTitan earlgrey: 864 MB), and
    // holding that as a string and decoding it whole needed more memory than
    // the analysis itself. [_readNetlist] removes the file once it is read.
    //
    // A Yosys that could not be started, timed out, could not be handed
    // the request, or ended without its JSON output is a tool failure, not
    // a property of the design: the helper throws for those. Reporting one
    // as a finding would let a machine without `yosys` produce a run that
    // "completed" — one that a gate passes and a baseline can freeze,
    // turning CDC off for good. Only a genuine non-zero Yosys exit on real
    // RTL is a finding about the design.
    final elaborated = await elaborateDesign(
      request,
      engineId: id,
      processRunner: processRunner,
      tempDirectory: tempDirectory,
      bundledBinaryResolver: bundledBinaryResolver,
      // `flatten` is required rather than cosmetic: without it every module
      // is its own scope and a crossing *between* two instances is
      // invisible, which is most of the crossings that matter.
      //
      // `opt` is deliberately absent. It folds and rewrites exactly the
      // structure this analysis reads — a two-flop synchronizer can be
      // retimed or merged, at which point a correct design starts reporting
      // as unsafe. A CDC-safe pass list is a real constraint, not a
      // preference.
      extraCommands: const <String>['flatten'],
      frontend: slang ? YosysFrontend.slang : YosysFrontend.verilog,
      slangOptions: slang ? slangOptionsFor(request) : const <String>[],
      keepNetlist: true,
    );
    // Read the netlist and run the analysis off the UI isolate. Both are CPU
    // bound -- tens of seconds on a flattened SoC -- and on the UI isolate
    // they stop frames, tooltips and Cancel for that long.
    final read = switch (elaborated) {
      DesignElaborated() => await _readAndAnalyze(elaborated, request, inputs),
      DesignElaborationFailed() => null,
    };
    if (read != null && read.cancelled) return;

    switch (elaborated) {
      case DesignElaborated():
        break;
      case DesignElaborationFailed(:final stderr):
        // The built-in reader refused a design built on packages: say what
        // would read it instead of handing over a parser error that reads
        // like a bug in the user's RTL.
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
        // No netlist exists, so no top module to cite: the failure is about
        // the sources as a set, and the first one is where the run began.
        yield Violation(
          engineId: id,
          ruleId: 'cdc/elaboration-failed',
          severity: Severity.error,
          message:
              'CDC analysis could not elaborate the design'
              '${slang ? ' (SystemVerilog read with yosys-slang)' : ''}: '
              '${stderr.trim()}',
          location: SourceLocation(
            file: request.sourceFiles.isEmpty ? '' : request.sourceFiles.first,
            line: 1,
            column: 1,
          ),
          // A finding about the run, not the design: the headless binary
          // fails the run on it rather than counting it as one error.
          raw: const <String, dynamic>{Violation.analysisFailedKey: true},
        );
        return;
    }

    final cdc = read?.analysis;
    if (cdc == null) {
      yield Violation(
        engineId: id,
        ruleId: 'cdc/elaboration-failed',
        severity: Severity.error,
        message:
            'CDC analysis could not read the elaborated netlist: '
            '${read?.readError}',
        location: SourceLocation(
          file: request.sourceFiles.isEmpty ? '' : request.sourceFiles.first,
          line: 1,
          column: 1,
        ),
        raw: const <String, dynamic>{Violation.analysisFailedKey: true},
      );
      return;
    }
    // Every span goes through this before it becomes a location: yosys-slang
    // names files relative to the directory Yosys ran in.
    final paths = YosysSpanPathResolver(request);
    // Where a finding about the design as a whole lives (the summary, the
    // analysis notes, a crossing Yosys gave no span): the declaration of the
    // module that was analysed. `sourceFiles.first` is not that: with the
    // sources `aaa.sv` (module `other`) and `top2.sv` (the top), it is a file
    // outside the elaborated design. With no declaration to cite the file is
    // empty, which every renderer shows as "no location", rather than a file
    // that is not the design's.
    final fallback =
        _toLocation(CdcSourceSpan.parse(read?.designSrc), paths) ??
        const SourceLocation(file: '', line: 1, column: 1);

    final strict = isStrict(request);
    final module = _KeyNames(
      cdc.moduleName,
      read?.instanceModules ?? const <String, String>{},
    );
    var unsafe = 0;
    var reviewed = 0;
    final byRule = <String, int>{};
    Violation counted(Violation v) {
      byRule[v.ruleId] = (byRule[v.ruleId] ?? 0) + 1;
      return v;
    }

    // Mixed-domain logic is one finding per flop, however many foreign
    // registers feed the logic: the fix is one change in front of one flop.
    final mixedByDest = <String, List<CdcCrossing>>{};
    for (final crossing in cdc.crossings) {
      if (crossing.syncKind == CdcSyncKind.mixedDomainLogic) {
        (mixedByDest[crossing.destRegisterPath] ??= <CdcCrossing>[]).add(
          crossing,
        );
      }
    }
    for (final crossing in cdc.crossings) {
      // A reviewed crossing is one the classifier left unprotected and the
      // user accepted with a reason. It is reported as a note rather than
      // dropped: a waived hazard that vanishes from the table is
      // indistinguishable from one the analysis never saw.
      if (crossing.syncKind == CdcSyncKind.reviewed) {
        reviewed++;
        yield counted(_reviewedNoteFor(crossing, fallback, paths));
        continue;
      }
      if (!crossing.isUnsafe) {
        // Strict mode: a synchronizer must say it is one. Asked only of a
        // chain that is otherwise silent, so a crossing gets one finding.
        if (strict &&
            crossing.isSynchronized &&
            crossing.unmarkedStages.isNotEmpty &&
            !crossing.intentDeclared) {
          yield counted(_missingAsyncRegFor(crossing, fallback, paths, module));
        }
        continue;
      }
      unsafe++;
      if (crossing.syncKind == CdcSyncKind.mixedDomainLogic) {
        final group = mixedByDest.remove(crossing.destRegisterPath);
        if (group != null) {
          yield counted(_mixedDomainFor(group, fallback, paths, module));
        }
        continue;
      }
      yield counted(
        _violationFor(crossing, fallback, paths, module, strict: strict),
      );
    }
    for (final reconvergence in cdc.reconvergences) {
      yield counted(_reconvergenceFor(reconvergence, fallback, paths, module));
    }
    for (final control in cdc.asyncControls) {
      yield counted(
        asyncResetFromLogicFor(
          control,
          fallback,
          paths,
          module.module,
          instanceModules: module.instances,
        ),
      );
    }

    // ── Say what was analysed, even when nothing was wrong ────────────────
    //
    // Without this the engine is silent on a clean design, and silence is
    // indistinguishable from "the engine did not run", "no top module was
    // resolved", or "the whole design collapsed to one clock domain". A user
    // cannot act on that ambiguity, and the natural reading of it — that CDC
    // is broken — is the wrong one.
    //
    // `CdcAnalysisResult.diagnostics` existed for exactly this from the start
    // and was being discarded here, which made the field's own promise false.
    for (final note in cdc.diagnostics) {
      yield Violation(
        engineId: id,
        ruleId: 'cdc/analysis-note',
        severity: Severity.note,
        message: note,
        location: fallback,
      );
    }
    // The findings by rule. Said in the sentence only when the run is strict
    // or reports a rule added in 2.1: a baseline frozen earlier holds this
    // note in its earlier words, and a design whose findings did not change
    // must not report it as new.
    final held = <String>[
      for (final e in cdc.heldPins.entries) '${e.key}=${e.value}',
    ].join(', ');
    final breakdown = strict || byRule.keys.any(rulesAddedIn21.contains)
        ? ' Findings by rule: '
              '${<String>[for (final e in byRule.entries) '${e.value} ${e.key}'].join(', ')}'
              '${byRule.isEmpty ? 'none' : ''}.'
              '${strict ? ' Strict mode was on.' : ''}'
        : '';
    // How top-level inputs were treated. Said in the sentence only when an
    // input is asynchronous or the run declares one asynchronous: a design
    // whose inputs were all treated as synchronous, as every input was
    // before 2.1, keeps its earlier words for the same baseline reason. A
    // `set_input_delay` alone does not add it: it only keeps an input
    // synchronous, which changes no 2.0 answer, and every project with
    // timing constraints carries one. `raw` always carries the decisions.
    final asyncInputs = <CdcInputPort>[
      for (final input in cdc.inputs)
        if (input.handling.isAsynchronous) input,
    ];
    final inputStatement =
        asyncInputs.isNotEmpty || read!.declarations.asynchronous.isNotEmpty
        ? ' ${inputSummarySentence(cdc.inputs)}'
        : '';
    yield Violation(
      engineId: id,
      ruleId: 'cdc/summary',
      severity: Severity.note,
      message:
          'CDC analyzed ${cdc.domains.length} clock domain(s) '
          '(${cdcDomainListLabel(cdc.domains)}) '
          'and found '
          '${cdc.crossings.length} crossing(s), $unsafe unsafe'
          '${reviewed > 0 ? ', $reviewed reviewed' : ''}.'
          '$breakdown'
          '${held.isEmpty ? '' : ' Test pins held: $held.'}'
          '$inputStatement'
          '${slang ? ' SystemVerilog was read with yosys-slang.' : ''}',
      location: fallback,
      raw: <String, dynamic>{
        'domains': cdc.domains.length,
        'crossings': cdc.crossings.length,
        'unsafe': unsafe,
        'reviewed': reviewed,
        'reconvergences': cdc.reconvergences.length,
        'by_rule': byRule,
        'strict': strict,
        if (cdc.heldPins.isNotEmpty) 'held_pins': cdc.heldPins,
        'inputs': <String, String>{
          for (final input in cdc.inputs) input.name: input.handling.name,
        },
      },
    );
  }

  /// The rule id of [asyncResetFromLogicFor].
  static const String asyncResetFromLogicRule = 'cdc/async-reset-from-logic';

  /// The finding for a flop whose asynchronous set, reset or clear is driven
  /// by logic that can glitch ([CdcAsyncControlFromLogic]).
  ///
  /// A warning: the logic glitches only when two of its inputs change
  /// together, which a design can rule out by construction, and the fix is
  /// often a held test pin rather than a change to the RTL. Located at the
  /// flop; `merge_key` `reset/reg:<module>.<flop>`, the key the checkrtl
  /// engine puts on its `rstglitch` finding for the same flop, so the two
  /// are one row.
  @visibleForTesting
  Violation asyncResetFromLogicFor(
    CdcAsyncControlFromLogic control,
    SourceLocation fallback,
    YosysSpanPathResolver paths,
    String? module, {
    Map<String, String> instanceModules = const <String, String>{},
  }) {
    final flop = control.destName == null
        ? 'a flop'
        : 'the flop `${control.destName}`';
    final (what, verb) = switch (control.role) {
      CdcAsyncPinRole.reset => ('reset', 'resets'),
      CdcAsyncPinRole.set => ('set', 'sets'),
      CdcAsyncPinRole.setOrReset => ('set or reset', 'sets or resets'),
    };
    final net = control.netName == null
        ? 'an unnamed net'
        : '`${control.netName}`';
    final sources = <String>[
      for (final s in control.sources)
        if (s == null) 'an unnamed signal' else '`$s`',
    ];
    final from = sources.isEmpty
        ? ''
        : ', computed from ${_list(sources)}'
              '${control.sourcesTruncated ? ' and more' : ''}';
    final raw = <String, dynamic>{
      'dst_register': control.registerPath,
      'pin': control.pin,
      'role': control.role.name,
      if (control.netName case final String n) ...<String, dynamic>{
        'net': n,
        // The field the NetCrux cross-probe reads.
        'path': n,
      },
      'sources': <String?>[...control.sources],
      if (registerMergeKey(
            'reset',
            module,
            control.destName,
            instanceModules: instanceModules,
          )
          case final String key)
        MergeKey.rawKey: key,
    };
    return Violation(
      engineId: id,
      ruleId: asyncResetFromLogicRule,
      severity: Severity.warning,
      message:
          'The asynchronous $what of $flop is driven through logic by '
          '$net$from. When two of its inputs change together the logic can '
          'glitch, and the glitch $verb the '
          'flop at a time no clock edge decides. Drive the pin straight from '
          'a flop or a port, through at most an inverter or a buffer; a test '
          'pin held in test mode can be declared with testModePins or '
          '--test-mode.',
      location: _toLocation(control.span, paths) ?? fallback,
      raw: raw,
    );
  }

  /// The sentence saying how the sampled top-level [inputs] were treated:
  /// how many were asynchronous and why, how many were treated as
  /// synchronous, and how to declare one asynchronous.
  @visibleForTesting
  static String inputSummarySentence(List<CdcInputPort> inputs) {
    String names(Iterable<CdcInputPort> group) {
      final all = <String>[for (final i in group) '`${i.name}`'];
      const shown = 10;
      return all.length <= shown
          ? _list(all)
          : '${all.take(shown).join(', ')} and ${all.length - shown} more';
    }

    final declared = inputs.where(
      (i) => i.handling == CdcInputHandling.declared,
    );
    final inferred = inputs.where(
      (i) => i.handling == CdcInputHandling.inferred,
    );
    final synchronous = inputs.where((i) => !i.handling.isAsynchronous);
    final byConstraint = synchronous
        .where((i) => i.handling == CdcInputHandling.constraint)
        .length;
    final asyncCount = declared.length + inferred.length;
    final why = <String>[
      if (declared.isNotEmpty) '${names(declared)}, declared',
      if (inferred.isNotEmpty)
        '${names(inferred)}, inferred from a synchronizer',
    ];
    final syncCount = synchronous.length;
    return 'Top-level inputs: $asyncCount asynchronous'
        '${why.isEmpty ? '' : ' (${why.join('; ')})'}, '
        '$syncCount treated as synchronous to the flops that sample '
        '${syncCount == 1 ? 'it' : 'them'}'
        '${byConstraint > 0 ? ' ($byConstraint by set_input_delay)' : ''}. '
        'Declare an asynchronous input with the cdc $kCdcAsyncInputsOption '
        'option or --cdc-async-input.';
  }

  /// The per-engine option (`perEngineOptions.cdc.strict`) that turns on
  /// strict mode: every synchronizer stage must carry `ASYNC_REG`, and any
  /// logic before a synchronizer, a lone inverter included, is an error.
  /// Off unless set to `true`. `--cdc-strict` sets it for one run.
  static const String strictOption = 'strict';

  /// Whether [request] runs in strict mode ([strictOption]).
  static bool isStrict(LintRunRequest request) =>
      request.options[strictOption] == true;

  /// The rules LintCrux 2.1 added. A run that reports one of them, or runs
  /// strict, says its findings by rule in the summary sentence.
  static const Set<String> rulesAddedIn21 = <String>{
    'cdc/mixed-domain-logic',
    'cdc/logic-before-sync',
    'cdc/missing-async-reg',
    'cdc/reconvergence',
    asyncResetFromLogicRule,
  };

  /// The finding for a flop whose input logic mixes clock domains: one per
  /// flop, from every crossing into it the analysis marked
  /// [CdcSyncKind.mixedDomainLogic].
  ///
  /// The anchor and the `raw` keys of the first crossing are kept, so a
  /// waiver or a cross-probe written against an earlier finding on this flop
  /// still finds it; the others are listed in `src_registers`.
  Violation _mixedDomainFor(
    List<CdcCrossing> group,
    SourceLocation fallback,
    YosysSpanPathResolver paths,
    _KeyNames module,
  ) {
    final first = group.first;
    final location = _toLocation(first.destSpan, paths) ?? fallback;
    final related = <SourceLocation>[
      for (final c in group)
        if (_toLocation(c.sourceSpan, paths) case final SourceLocation s) s,
    ];
    final clocks = <String>{for (final c in group) ...c.mixedClocks}.toList()
      ..sort();
    String sourceOf(CdcCrossing c) =>
        '${c.netName == null ? 'an unnamed signal' : '`${c.netName}`'} from '
        '${humanCdcClockName(c.sourceClock)}';
    final sources = <String>[for (final c in group) sourceOf(c)];
    final flop = first.destName == null
        ? 'a flop'
        : 'the flop `${first.destName}`';
    return Violation(
      engineId: id,
      ruleId: 'cdc/mixed-domain-logic',
      severity: Severity.error,
      message:
          'Combinational logic mixes clock domains '
          '${_list(<String>[for (final c in clocks) humanCdcClockName(c)])} '
          'before $flop in ${humanCdcClockName(first.destClock)}: '
          '${_list(sources)}. Inputs that change on unrelated clocks can '
          'glitch, and the flop can capture a value no domain drove. '
          'Synchronize each signal into one domain before combining them.',
      location: location,
      relatedLocations: related,
      raw: <String, dynamic>{
        ..._rawFor(first, module),
        'mixed_domains': clocks,
        'src_registers': <String>[for (final c in group) c.sourceRegisterPath],
        'src_domains': <String>[for (final c in group) c.sourceClock],
      },
    );
  }

  /// The strict-mode finding for a synchronizer whose stages do not all
  /// carry `ASYNC_REG`.
  Violation _missingAsyncRegFor(
    CdcCrossing crossing,
    SourceLocation fallback,
    YosysSpanPathResolver paths,
    _KeyNames module,
  ) {
    final location = _toLocation(crossing.destSpan, paths) ?? fallback;
    final related = <SourceLocation>[
      if (_toLocation(crossing.sourceSpan, paths) case final SourceLocation s)
        s,
    ];
    final stages = <String>[
      for (final s in crossing.unmarkedStages) '`$s`',
    ];
    final raw = <String, dynamic>{
      ..._rawFor(crossing, module),
      'unmarked_stages': crossing.unmarkedStages,
    };
    final key = module.key('async-reg', crossing.destName);
    if (key != null) {
      raw[MergeKey.rawKey] = key;
    } else {
      raw.remove(MergeKey.rawKey);
    }
    return Violation(
      engineId: id,
      ruleId: 'cdc/missing-async-reg',
      severity: Severity.warning,
      message:
          '${_subjectFor(crossing)} crosses '
          '${humanCdcClockName(crossing.sourceClock)} → '
          '${humanCdcClockName(crossing.destClock)} through a synchronizer '
          'whose ${stages.length == 1 ? 'stage' : 'stages'} '
          '${_list(stages)} ${stages.length == 1 ? 'does' : 'do'} not carry '
          'ASYNC_REG. Strict mode asks for the attribute on every stage, so '
          'synthesis and timing treat the chain as a synchronizer.',
      location: location,
      relatedLocations: related,
      raw: raw,
    );
  }

  /// The finding for separately synchronized signals that are combined.
  Violation _reconvergenceFor(
    CdcReconvergence reconvergence,
    SourceLocation fallback,
    YosysSpanPathResolver paths,
    _KeyNames module,
  ) {
    final location = _toLocation(reconvergence.destSpan, paths) ?? fallback;
    final related = <SourceLocation>[
      for (final span in reconvergence.relatedSpans)
        if (_toLocation(span, paths) case final SourceLocation s) s,
    ];
    final src = humanCdcClockName(reconvergence.sourceClock);
    final dst = humanCdcClockName(reconvergence.destClock);
    final flop = reconvergence.destName == null
        ? 'a flop'
        : 'the flop `${reconvergence.destName}`';
    final others = reconvergence.otherRegisterPaths.length;
    return Violation(
      engineId: id,
      ruleId: 'cdc/reconvergence',
      severity: Severity.warning,
      message:
          '${reconvergence.signals.length == 1 ? 'Bits of ' : ''}'
          '${_list(<String>[for (final s in reconvergence.signals) '`$s`'])} '
          'are synchronized separately from $src into $dst and combined '
          'before $flop${others > 0 ? ' and $others other flop(s)' : ''}. '
          'Each synchronizer settles on its own, so signals that changed '
          'together can arrive in different cycles and the combination can '
          'take a value $src never had. Synchronize them together, or '
          'qualify one with the other.',
      location: location,
      relatedLocations: related,
      raw: <String, dynamic>{
        'src_domain': reconvergence.sourceClock,
        'dst_domain': reconvergence.destClock,
        'dst_register': reconvergence.destRegisterPath,
        'signals': reconvergence.signals,
        if (reconvergence.otherRegisterPaths.isNotEmpty)
          'other_registers': reconvergence.otherRegisterPaths,
        if (module.key('reconvergence', reconvergence.destName)
            case final String key)
          MergeKey.rawKey: key,
      },
    );
  }

  /// `a`, `a and b`, `a, b and c`.
  static String _list(List<String> items) => switch (items.length) {
    0 => '',
    1 => items.single,
    _ => '${items.sublist(0, items.length - 1).join(', ')} and ${items.last}',
  };

  /// The cross-engine merge key for a finding about the flop named
  /// [destName] in the analysed top [module], under [topic], or `null` when
  /// either name is missing or the key would break the grammar (a name with
  /// a space).
  ///
  /// The register is named by the module that declares it, as the checkrtl
  /// engine names it: `<module>.<register>`. A flop of the top module is
  /// `<top>.<destName>`. A flop inside an instance is known after `flatten`
  /// by its instance path (`u_go1.s1`); the deepest prefix of [destName]
  /// that [instanceModules] (from [instanceModulesOf]) maps to a module is
  /// cut off and that module named instead (`sync2.s1`), so every instance
  /// of one module keys its register the same way, as checkrtl reports it
  /// once per module register.
  ///
  /// A module is named only when the name is one checkrtl is known to write
  /// the same way ([isKeyableModule]): a plain identifier, or a
  /// `$paramod\<module>\<parameters>` copy by its exact Yosys name (checkrtl's
  /// JSON writes the RTLIL name; `checkrtl_live_test.dart` proves the match).
  /// Any other module (the hashed `$paramod$<sha>\<module>` form, an escaped
  /// name) keeps no key: the two findings stay two rows, never one merged
  /// into the wrong register. A path no instance explains (a generate block
  /// of the top module, or a netlist without `$scopeinfo` cells) keeps
  /// `<top>.<destName>`, which matches no module-local name.
  ///
  /// [keyable] exists for the mutation proof; every caller leaves it at
  /// [isKeyableModule].
  static String? registerMergeKey(
    String topic,
    String? module,
    String? destName, {
    Map<String, String> instanceModules = const <String, String>{},
    @visibleForTesting bool Function(String module) keyable = isKeyableModule,
  }) {
    if (module == null || destName == null) return null;
    var owner = module;
    var local = destName;
    if (instanceModules.isNotEmpty) {
      for (
        var dot = destName.lastIndexOf('.');
        dot > 0;
        dot = destName.lastIndexOf('.', dot - 1)
      ) {
        final instance = instanceModules[destName.substring(0, dot)];
        if (instance == null) continue;
        if (!keyable(instance)) return null;
        owner = instance;
        local = destName.substring(dot + 1);
        break;
      }
    }
    final key = '$topic/reg:$owner.$local';
    return MergeKey.isValid(key) ? key : null;
  }

  /// Whether a merge key may name the module [name] (see
  /// [registerMergeKey]): a plain identifier, or a
  /// `$paramod\<identifier>\...` copy, the forms checkrtl's JSON was tested
  /// to write as Yosys does.
  static bool isKeyableModule(String name) =>
      _plainModule.hasMatch(name) || _paramodModule.hasMatch(name);

  static final RegExp _plainModule = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
  static final RegExp _paramodModule = RegExp(
    r'^\$paramod\\[A-Za-z_][A-Za-z0-9_]*\\\S+$',
  );

  /// Instance path → the module it is an instance of, from the `$scopeinfo`
  /// cells `flatten` leaves in [top] (`TYPE` `module`, the `module`
  /// attribute). The path is the cell's `hdlname` with its parts joined by
  /// `.`, as `flatten` joins them in net names, or the cell name when it has
  /// none (an instance of the top module itself). Empty for a netlist read
  /// without them, which keeps every key as it was.
  static Map<String, String> instanceModulesOf(Module top) {
    final out = <String, String>{};
    for (final cell in top.cells.values) {
      if (cell.type != CdcNetlistReader.scopeInfoType) continue;
      if (cell.parameters['TYPE'] != 'module') continue;
      final module = cell.attributes['module'];
      if (module == null || module.isEmpty) continue;
      final hdlname = cell.attributes['hdlname'];
      final path = hdlname == null || hdlname.isEmpty
          ? cell.name
          : hdlname.split(' ').join('.');
      out[path] = module;
    }
    return out;
  }

  /// The note a reviewed crossing is reported as.
  ///
  /// Same anchor as the finding it replaces (the destination register, the
  /// source attached), and the same `raw` keys, so a waiver, a baseline or a
  /// cross-probe written against the error keeps working against the note.
  /// The reason the user gave is in the message, because that is what a
  /// reviewer six months later needs to see without opening the constraints
  /// file.
  Violation _reviewedNoteFor(
    CdcCrossing crossing,
    SourceLocation fallback,
    YosysSpanPathResolver paths,
  ) {
    final location = _toLocation(crossing.destSpan, paths) ?? fallback;
    final related = <SourceLocation>[
      if (_toLocation(crossing.sourceSpan, paths) case final SourceLocation s)
        s,
    ];
    final src = humanCdcClockName(crossing.sourceClock);
    final dst = humanCdcClockName(crossing.destClock);
    return Violation(
      engineId: id,
      ruleId: 'cdc/reviewed-crossing',
      severity: Severity.note,
      message:
          '${_subjectFor(crossing)} crosses $src → $dst unsynchronized and '
          'is a reviewed crossing, accepted with the reason: '
          '${crossing.reviewReason}',
      location: location,
      relatedLocations: related,
      raw: <String, dynamic>{
        // No merge_key: another engine does not know about the review and
        // still reports this register as an error, so the note and that error
        // stay two rows rather than the note merging into an error.
        ..._rawFor(crossing, null),
        'review_reason': crossing.reviewReason,
      },
    );
  }

  /// The grammatical subject for [crossing]: a named or unnamed bus for a
  /// multi-bit crossing, a named or unnamed signal for a single bit.
  ///
  /// Grammar, not decoration. The placeholder used to be the bare word
  /// `Signal`, which produced "8-bit bus Signal crosses clk_a → clk_b",
  /// reading as though the net were called Signal. An unnamed net needs an
  /// article, and a bus and a single bit need different ones.
  static String _subjectFor(CdcCrossing crossing) {
    final named = crossing.netName != null;
    if (crossing.width > 1) {
      return named
          ? '${crossing.width}-bit bus `${crossing.netName}`'
          : 'An unnamed ${crossing.width}-bit bus';
    }
    return named ? '`${crossing.netName}`' : 'An unnamed signal';
  }

  /// The machine-readable fields every crossing finding carries.
  ///
  /// `merge_key` is `crossing/reg:<module>.<flop>`, the flop the crossing
  /// lands in named by its output net ([CdcCrossing.destName]): every finding
  /// about how a crossing is captured shares the topic, so another engine
  /// reporting the same captured crossing merges with it (see `MergeKey`).
  /// A flop inside an instance is named by the module that declares it
  /// ([registerMergeKey]). Absent when the flop's net has only a generated
  /// name, and when [module] is `null` (a reviewed crossing).
  static Map<String, dynamic> _rawFor(
    CdcCrossing crossing,
    _KeyNames? module,
  ) => <String, dynamic>{
    'src_domain': crossing.sourceClock,
    'dst_domain': crossing.destClock,
    'width': crossing.width,
    'sync_kind': crossing.syncKind.name,
    'src_register': crossing.sourceRegisterPath,
    'dst_register': crossing.destRegisterPath,
    // `path` is the field the NetCrux cross-probe reads to highlight the
    // crossing in the schematic.
    if (crossing.netName case final String n) 'path': n,
    if (module?.key('crossing', crossing.destName) case final String key)
      MergeKey.rawKey: key,
  };

  /// Where a finding is reported: the **destination** register.
  ///
  /// That is where the unsafe sample happens and where a fix goes — adding a
  /// synchronizer is a change to the receiving side, not the driving one. The
  /// source register rides along in `relatedLocations` so the UI can show both
  /// ends of the crossing.
  ///
  /// The [fallback] (the declaration of the analysed top module) is used only
  /// when Yosys recorded no `src` attribute. It deliberately keeps the old
  /// anchor shape rather than dropping the finding: a crossing you cannot
  /// place is still a crossing worth reporting. But note what it costs —
  /// every fallback finding lands on the same (file, line), so a waiver
  /// written against one waives all of them. That is the reason real spans
  /// matter here and not merely for navigation.
  Violation _violationFor(
    CdcCrossing crossing,
    SourceLocation fallback,
    YosysSpanPathResolver paths,
    _KeyNames module, {
    required bool strict,
  }) {
    final location = _toLocation(crossing.destSpan, paths) ?? fallback;
    final related = <SourceLocation>[
      if (_toLocation(crossing.sourceSpan, paths) case final SourceLocation s)
        s,
    ];
    // The per-bit and multi-bit rules below fire only for width > 1, and the
    // single-bit rule only for width 1, so one subject serves all four arms.
    final subject = _subjectFor(crossing);
    final src = humanCdcClockName(crossing.sourceClock);
    final dst = humanCdcClockName(crossing.destClock);
    final (ruleId, severity, message) = switch (crossing) {
      // The value entering the synchronizer is not a flop output of the
      // source domain. A gate with more than one input can glitch, and the
      // first stage can capture the glitch as a pulse the source never sent.
      // A lone inverter cannot glitch, so by default it is a warning about
      // the structure; strict mode asks for no logic at all.
      CdcCrossing(
        syncKind: CdcSyncKind.logicBeforeSync,
        captureLogic: CdcCaptureLogic.inverter,
      ) =>
        (
          'cdc/logic-before-sync',
          strict ? Severity.error : Severity.warning,
          '$subject crosses $src → $dst through an inverter before the '
              'first stage of its synchronizer'
              '${crossing.destName == null ? '' : ' `${crossing.destName}`'}. '
              'An inverter cannot glitch, but the synchronizer no longer '
              'samples a flop of the source domain; move the inverter after '
              'the synchronizer or into the source.',
        ),
      CdcCrossing(syncKind: CdcSyncKind.logicBeforeSync) => (
        'cdc/logic-before-sync',
        Severity.error,
        '$subject crosses $src → $dst through combinational logic before the '
            'first stage of its synchronizer'
            '${crossing.destName == null ? '' : ' `${crossing.destName}`'}. '
            'The logic can glitch, and the synchronizer can capture the '
            'glitch as a pulse the source never sent. Register the value in '
            '$src first.',
      ),
      // Combinational logic between the two flops defeats the MTBF the chain
      // exists to provide — worse than no synchronizer, because it looks like
      // one to a reviewer.
      CdcCrossing(syncKind: CdcSyncKind.comboInSync) => (
        'cdc/combo-in-sync',
        Severity.error,
        'Combinational logic inside the synchronizer between '
            '${crossing.sourceClock} and ${crossing.destClock}. The two-flop '
            'chain no longer provides the settling time it exists for.',
      ),
      // Every bit individually two-flop synchronized, which is why this one is
      // an error rather than a pass: the bits resolve independently, so bits
      // that changed together in the source domain can land in different
      // destination cycles. The receiver sees a value that never existed. It is
      // more dangerous than leaving the bus unsynchronized because it looks
      // careful in review and all the metastability warnings go quiet.
      CdcCrossing(syncKind: CdcSyncKind.perBitSyncBus) => (
        'cdc/per-bit-sync-bus',
        Severity.error,
        '$subject crosses $src → $dst with a separate two-flop '
            'synchronizer per bit. Each bit is safe, but the bus is not. Bits '
            'can resolve in different cycles and the receiver sees a value '
            'that never existed. Use a handshake or an async FIFO.',
      ),
      // A bus crossing unsynchronized risks incoherence: the destination
      // latching a mix of old and new bits, a value that never existed in the
      // source domain. That is a different and more expensive bug than
      // metastability on a single bit, and it is nearly invisible in
      // simulation.
      CdcCrossing(width: final w) when w > 1 => (
        'cdc/unsync-multi-bit',
        Severity.error,
        '$subject crosses $src → $dst with no synchronizer. The '
            'destination can latch a mix of old and new bits, a value never '
            'present in the source domain.',
      ),
      _ => (
        'cdc/unsync-single-bit',
        Severity.warning,
        '$subject crosses $src → $dst with no synchronizer; the '
            'destination flop can go metastable.',
      ),
    };

    return Violation(
      engineId: id,
      ruleId: ruleId,
      severity: severity,
      message: message,
      location: location,
      relatedLocations: related,
      raw: <String, dynamic>{
        ..._rawFor(crossing, module),
        if (crossing.syncKind == CdcSyncKind.logicBeforeSync)
          'capture_logic': crossing.captureLogic.name,
      },
    );
  }

  /// Converts a Yosys-recovered span into the engine's location type, its
  /// file named the way the project names it (see [YosysSpanPathResolver]).
  static SourceLocation? _toLocation(
    CdcSourceSpan? span,
    YosysSpanPathResolver paths,
  ) => span == null
      ? null
      : SourceLocation(
          file: paths.resolve(span.file),
          line: span.line,
          column: span.column,
        );

  /// The `read_slang` options CDC elaborates with.
  ///
  /// CDC reads no assertion, so `--ignore-assertions` removes the one way an
  /// SVA construct yosys-slang cannot lower could stop the read. And
  /// `--ignore-initial` drops initial blocks and declaration initializers,
  /// which describe simulation start-up rather than structure; without it a
  /// `$readmemh` in an `initial` block or a `$value$plusargs` call stops the
  /// read (OpenTitan's memory primitives do both).
  static const List<String> slangOptions = <String>[
    '--ignore-initial',
    '--ignore-assertions',
  ];

  /// The per-engine option (`perEngineOptions.cdc.blackboxedModules`)
  /// listing modules yosys-slang reads as black boxes: their ports are kept,
  /// their contents are not elaborated. For a behavioural model slang cannot
  /// lower, such as an analog macro's (OpenTitan's `rglts_pdm_3p3v`). Each
  /// entry must be a bare module name; anything else fails the run before
  /// Yosys starts. Ignored when the built-in reader is used.
  static const String blackboxedModulesOption = 'blackboxedModules';

  /// [slangOptions] plus one `--blackboxed-module` per entry of
  /// [blackboxedModulesOption]. The checkrtl engine reads with the same
  /// options.
  static List<String> slangOptionsFor(LintRunRequest request) => <String>[
    ...slangOptions,
    if (request.options[blackboxedModulesOption] case final List<Object?> names)
      for (final name in names.whereType<String>()) '--blackboxed-module $name',
  ];

  /// The task reading and analysing the current run's netlist, while there
  /// is one. [cancel] stops it.
  OffloadTask<_NetlistOutcome>? _activeRead;

  /// Set by [cancel]; cleared when a run starts. Lets a cancel that arrives
  /// while Yosys is still running skip the read that would follow.
  bool _cancelRequested = false;

  /// Reads the netlist of [elaborated] and runs the domain analysis over it,
  /// both on a separate isolate. Removes the netlist file, which this run
  /// owns, whether or not it was read.
  ///
  /// [analysisFor] is resolved here, on the calling isolate, because the Pro
  /// overlay's answer depends on the request and on the licence tier; the
  /// analysis object it returns is what crosses to the worker. Only the
  /// netlist path and that object are captured, so nothing of this engine
  /// (its process runner, its Riverpod-bound callbacks) has to be sendable.
  /// An analysis that is not sendable still runs, on this isolate (see
  /// [OffloadTask.ranInProcess]).
  ///
  /// [inputs] are open core's declarations; the analysis [analysisFor]
  /// returns may carry more (Pro's `cdc.yaml` `async_inputs:`), decided with
  /// the tier in that one call. The run's declarations, both merged, come
  /// back with the outcome for the summary sentence.
  Future<_NetlistOutcome> _readAndAnalyze(
    DesignElaborated elaborated,
    LintRunRequest request,
    CdcInputDeclarations inputs,
  ) async {
    final file = elaborated.netlistFile;
    try {
      if (_cancelRequested) return const _NetlistOutcome.cancelled();
      // Only replaced when something is declared, so an analysis handed in
      // whole (a test's subclass) runs as it was given otherwise.
      var analysis = analysisFor(request);
      if (inputs.declaresAny || inputs.notes.isNotEmpty) {
        analysis = analysis.withInputDeclarations(
          inputs.merge(analysis.inputDeclarations),
        );
      }
      final declarations = analysis.inputDeclarations;
      final task = runOffloaded<_NetlistOutcome>(
        _readAndAnalyzeJob(
          path: file?.path,
          rawJson: elaborated.rawJson,
          topModule: request.topModule,
          reader: netlistReader,
          heldPins: heldTestPinsFor(request),
          analysis: analysis,
        ),
      );
      _activeRead = task;
      try {
        return (await task.result).withDeclarations(declarations);
      } on OffloadCancelled {
        return const _NetlistOutcome.cancelled();
      }
    } finally {
      _activeRead = null;
      if (file != null) _removeNetlist(file);
    }
  }

  /// The computation [_readAndAnalyze] sends to the worker, built in a
  /// static context so it captures the arguments and nothing else.
  static _NetlistOutcome Function() _readAndAnalyzeJob({
    required String? path,
    required String rawJson,
    required String? topModule,
    required CdcNetlistReader reader,
    required CdcDomainAnalysis analysis,
    required Map<String, int> heldPins,
  }) => () {
    final NetlistModel model;
    try {
      model = path != null
          ? reader.readFile(File(path), topModule: topModule)
          : reader.readString(rawJson, topModule: topModule);
    } on Object catch (e) {
      return _NetlistOutcome.unreadable('$e');
    }
    final top = topModule != null ? model.modules[topModule] : model.topModule;
    return _NetlistOutcome.analysed(
      analysis.analyze(model, topModuleName: topModule, heldPins: heldPins),
      designSrc: top?.attributes['src'],
      instanceModules: top == null
          ? const <String, String>{}
          : instanceModulesOf(top),
    );
  };

  static void _removeNetlist(File file) {
    try {
      file.deleteSync();
    } on FileSystemException {
      // A temp file left behind is not worth failing the run over.
    }
  }

  /// Whether the Yosys this run starts has the yosys-slang frontend. Cached
  /// per executable by `crux_yosys`, so asking on every run costs one probe
  /// per binary per process.
  Future<bool> _hasSlang(LintRunRequest request) => YosysAvailabilityService(
    runner: EngineYosysProcessRunner(processRunner),
    executableNameOverride: yosysExecutableFor(
      request.binary,
      resolver: bundledBinaryResolver,
    ),
  ).probeSlang();

  /// The finding for a package-based design the built-in reader refused
  /// because this Yosys has no yosys-slang.
  ///
  /// One finding, at the package [use] that makes the design need slang,
  /// marked as an analysis failure so the headless binary exits `3`: nothing
  /// was analysed. The Yosys error is kept, first line only, so a reader can
  /// still see what stopped the built-in reader.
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
      ruleId: 'cdc/needs-slang-frontend',
      severity: Severity.error,
      message:
          'CDC analysis did not run: this design uses SystemVerilog packages '
          '(`${use.construct}` in ${p.basename(use.file)}, line ${use.line}), '
          'and the Yosys in use has no yosys-slang frontend, so its built-in '
          'reader stopped${error.isEmpty ? '' : ' ($error)'}. CDC reads '
          'SystemVerilog with yosys-slang when the Yosys it runs has it. '
          'Install a Yosys that includes yosys-slang, such as the OSS CAD '
          'Suite (github.com/YosysHQ/oss-cad-suite-build), and select it in '
          'Settings > Engines > Yosys check, or pass --yosys-path.',
      location: SourceLocation(file: use.file, line: use.line, column: 1),
      raw: const <String, dynamic>{Violation.analysisFailedKey: true},
    );
  }

  @override
  void cancel() {
    // Yosys is a single subprocess with no mid-run cancel. The netlist read
    // and the analysis that follow it run on their own isolate, which is
    // killed here; a cancel that lands while Yosys is still running skips
    // them.
    _cancelRequested = true;
    _activeRead?.cancel();
  }
}

/// What the worker isolate sends back: the analysis, or why the netlist could
/// not be read, or that the run was cancelled. Holds plain data only.
final class _NetlistOutcome {
  const _NetlistOutcome.analysed(
    CdcAnalysisResult this.analysis, {
    this.designSrc,
    this.declarations = CdcInputDeclarations.none,
    this.instanceModules = const <String, String>{},
  }) : readError = null,
       cancelled = false;

  const _NetlistOutcome.unreadable(String this.readError)
    : analysis = null,
      designSrc = null,
      declarations = CdcInputDeclarations.none,
      instanceModules = const <String, String>{},
      cancelled = false;

  const _NetlistOutcome.cancelled()
    : analysis = null,
      designSrc = null,
      readError = null,
      declarations = CdcInputDeclarations.none,
      instanceModules = const <String, String>{},
      cancelled = true;

  /// This outcome with the run's input [declarations], which the calling
  /// isolate holds and the worker never needs to send back.
  _NetlistOutcome withDeclarations(CdcInputDeclarations declarations) =>
      switch (analysis) {
        final CdcAnalysisResult result => _NetlistOutcome.analysed(
          result,
          designSrc: designSrc,
          declarations: declarations,
          instanceModules: instanceModules,
        ),
        null => this,
      };

  final CdcAnalysisResult? analysis;

  /// Every declaration the analysis applied: open core's and the tier's.
  final CdcInputDeclarations declarations;

  /// The `src` attribute of the analysed top module, as Yosys wrote it
  /// (`top2.sv:1.1-7.10`), or null when it wrote none.
  final String? designSrc;

  /// Instance path to module in the analysed top module
  /// ([CdcEngine.instanceModulesOf]), for the merge keys.
  final Map<String, String> instanceModules;
  final String? readError;
  final bool cancelled;
}

/// The names one run's merge keys are built from: the analysed top module and
/// the module of each flattened instance path (see
/// [CdcEngine.registerMergeKey]).
final class _KeyNames {
  const _KeyNames(this.module, this.instances);

  /// The analysed top module, or `null` when there was none.
  final String? module;

  /// Instance path to module, from [CdcEngine.instanceModulesOf].
  final Map<String, String> instances;

  /// The merge key for the flop [destName] under [topic], or `null`.
  String? key(String topic, String? destName) => CdcEngine.registerMergeKey(
    topic,
    module,
    destName,
    instanceModules: instances,
  );
}
