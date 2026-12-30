// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/core/app_info/build_info.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/cdc/cdc_offload.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart';

/// Checks Liberty (`.lib`) libraries, on their own and across the corners
/// of each library: pins, power pins and `dont_use` that differ between
/// corners, cells missing from a corner, signal pins with no related power
/// or ground pin, and `function` expressions that do not parse or name
/// something the cell does not have.
///
/// The files come from [LintRunRequest.libertyGroups]: the corners of one
/// library form a group, the first file the reference corner. Grouping is
/// declared by the project (`libertyFiles`, `libertyGroups`) or the command
/// line (`--liberty`, `--liberty-group`), never inferred, so two libraries
/// are compared only when they are said to be one.
///
/// It starts no program: the checks are Dart over `crux_liberty`'s reader,
/// run on another isolate so a large library does not stall the app. The
/// engine runs only when the run has Liberty files (the planner leaves it
/// out otherwise) and reads no source file, so it never needs Yosys or a top
/// module. Findings are ordinary [Violation]s on the Liberty file's own
/// line, so waivers, baselines, SARIF export and cross-probe need nothing
/// specific to it. A file that cannot be read gives one finding carrying
/// [Violation.analysisFailedKey]: the check did not happen, which is never
/// the same as a pass.
class LibertyEngine implements LintEngine {
  /// Creates the engine. [options] exists for the mutation proof only.
  LibertyEngine({this.options = const LibertyCheckOptions()});

  /// The decisions the checks make; all on outside the mutation proof.
  final LibertyCheckOptions options;

  OffloadTask<List<LibertyFinding>>? _task;

  /// The engine id.
  static const String engineId = 'liberty';

  @override
  String get id => engineId;

  @override
  String get displayName => 'Liberty';

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: <HdlLanguage>{
      HdlLanguage.verilog,
      HdlLanguage.systemVerilog,
      HdlLanguage.vhdl,
      HdlLanguage.mixed,
    },
    emitsStructuredOutput: true,
    // NOT CACHEABLE. The lint cache keys on the source files, the request
    // config and the engine version; the Liberty files are none of those,
    // and the analysis is Dart rather than a versioned binary.
    cacheable: false,
    readsLibertyFiles: true,
  );

  /// The checks ship inside LintCrux, so their version is LintCrux's.
  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async =>
      LintCruxBuildInfo.productVersion;

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  Stream<Violation> run(LintRunRequest request) async* {
    final groups = <String, List<String>>{
      for (final entry in request.libertyGroups.entries)
        if (entry.value.isNotEmpty) entry.key: List<String>.of(entry.value),
    };
    if (groups.isEmpty) return;
    final options = this.options;
    final task = runOffloaded<List<LibertyFinding>>(
      () => checkLibertyGroups(groups, options: options),
    );
    _task = task;
    final List<LibertyFinding> findings;
    try {
      findings = await task.result;
    } on OffloadCancelled {
      return;
    } finally {
      if (identical(_task, task)) _task = null;
    }
    for (final finding in findings) {
      yield violationFor(finding);
    }
  }

  /// The [Violation] for [finding].
  static Violation violationFor(LibertyFinding finding) => Violation(
    engineId: engineId,
    ruleId: '$engineId/${finding.ruleId}',
    severity: finding.severity,
    message: finding.message,
    location: SourceLocation(
      file: finding.place.file,
      line: finding.place.line,
      column: 1,
    ),
    relatedLocations: <SourceLocation>[
      for (final place in finding.related)
        SourceLocation(file: place.file, line: place.line, column: 1),
    ],
    raw: <String, dynamic>{
      if (finding.cell != null) 'cell': finding.cell,
      if (finding.pin != null) 'pin': finding.pin,
      if (finding.group != null) 'liberty_group': finding.group,
      if (finding.analysisFailed) Violation.analysisFailedKey: true,
    },
  );

  @override
  void cancel() {
    _task?.cancel();
    _task = null;
  }
}
