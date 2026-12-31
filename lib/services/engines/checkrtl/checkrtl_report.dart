// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:meta/meta.dart';

/// The document `checkrtl -json <file>` writes, as far as the engine reads
/// it.
///
/// Top-level keys (the plugin's `docs/rules.md`, "Output"): `rules` (the
/// rules that ran), `summary`, `flip_flop_bits`, `clocks`, `resets`,
/// `modules` and `findings`, one object per violation, waived or not.
@immutable
class CheckrtlReport {
  /// Creates a report.
  const CheckrtlReport({
    required this.rules,
    required this.findings,
    required this.clockCount,
    required this.flipFlopBits,
  });

  /// Parses the `-json` document in [json].
  ///
  /// Throws [FormatException] for a document that is not the shape checkrtl
  /// writes: not an object, or no `findings` list. A report the engine cannot
  /// read is a failed run, never an empty one.
  factory CheckrtlReport.parse(String json) {
    final Object? doc = jsonDecode(json);
    if (doc is! Map<String, Object?>) {
      throw const FormatException('the checkrtl report is not a JSON object');
    }
    final findings = doc['findings'];
    if (findings is! List) {
      throw const FormatException('the checkrtl report has no findings list');
    }
    final rules = doc['rules'];
    final clocks = doc['clocks'];
    final bits = doc['flip_flop_bits'];
    return CheckrtlReport(
      rules: <String>[
        if (rules is List)
          for (final r in rules)
            if (r is String) r,
      ],
      findings: <CheckrtlFinding>[
        for (final f in findings)
          if (f is Map<String, Object?>) CheckrtlFinding.fromJson(f),
      ],
      clockCount: clocks is List ? clocks.length : 0,
      flipFlopBits: bits is int ? bits : 0,
    );
  }

  /// The rules that ran, as the plugin names them.
  final List<String> rules;

  /// Every finding, waived ones included.
  final List<CheckrtlFinding> findings;

  /// How many clock domains the plugin traced.
  final int clockCount;

  /// How many flip-flop bits the plugin found.
  final int flipFlopBits;
}

/// One entry of a checkrtl report's `findings`.
@immutable
class CheckrtlFinding {
  /// Creates a finding.
  const CheckrtlFinding({
    required this.rule,
    required this.kind,
    required this.text,
    this.severity,
    this.module = '',
    this.wire = '',
    this.range = '',
    this.src = '',
    this.sourceSrc = '',
    this.registerSrc = '',
    this.object = '',
    this.pins = const <String>[],
    this.waived = false,
    this.waiver = '',
    this.width,
    this.lo,
    this.hi,
  });

  /// Reads one `findings` entry. Missing members read as empty.
  factory CheckrtlFinding.fromJson(Map<String, Object?> json) {
    String str(String key) => switch (json[key]) {
      final String s => s,
      _ => '',
    };
    int? number(String key) => switch (json[key]) {
      final int n => n,
      _ => null,
    };
    final pins = json['pins'];
    final severity = json['severity'];
    return CheckrtlFinding(
      width: number('width'),
      lo: number('lo'),
      hi: number('hi'),
      rule: str('rule'),
      kind: str('kind'),
      text: str('text'),
      severity: severity is String && severity.isNotEmpty ? severity : null,
      module: str('module'),
      wire: str('wire'),
      range: str('range'),
      src: str('src'),
      sourceSrc: str('source_src'),
      registerSrc: str('register_src'),
      object: str('object'),
      pins: <String>[
        if (pins is List)
          for (final p in pins)
            if (p is String) p,
      ],
      waived: json['waived'] == true,
      waiver: str('waiver'),
    );
  }

  /// The rule, e.g. `cdc`.
  final String rule;

  /// The kind within the rule, e.g. `single_flop`.
  final String kind;

  /// The plugin's sentence for the finding.
  final String text;

  /// `error`, `warning` or `info`, as the plugin graded the rule; `null`
  /// when the report has none (a plugin older than the field).
  final String? severity;

  /// The module the signal is declared in, by its Yosys name (a
  /// parameterised copy as `$paramod\fifo\W=s32'...`; only the plugin's
  /// printed report says `fifo#(W=8,D=16)`); empty for a finding about the
  /// constraints alone.
  final String module;

  /// The signal: for a crossing, the capturing register.
  final String wire;

  /// The signal with its bits, e.g. `leak [3:0]`.
  final String range;

  /// Where the signal is declared: `file:line.col-line.col`, `file:line.col`
  /// from yosys-slang, several joined by `|`, or empty.
  final String src;

  /// Where the launching register is declared; empty when unknown.
  final String sourceSrc;

  /// Where the register is written (its `always_ff`, or its flip-flop cell),
  /// for the clock and reset rules; empty otherwise.
  final String registerSrc;

  /// For a finding about a constraint on a missing object (`sdc/no_object`),
  /// that object.
  final String object;

  /// The plugin's short facts (`from clock clk_a`, `source a_q`).
  final List<String> pins;

  /// Whether a waiver in the design or a `-waivers` file accepted it.
  final bool waived;

  /// The waiver's reason, when [waived].
  final String waiver;

  /// The width of [wire] in bits; `null` when the report has none.
  final int? width;

  /// The lowest and highest bit of [wire] the finding is about, counted from
  /// the wire's least significant bit (RTLIL's indexes, not the declared
  /// range [range] shows); `null` when the report has none.
  final int? lo;

  /// See [lo].
  final int? hi;

  /// The register as the cdc engine names it in its `merge_key`: [wire],
  /// with the bits when they are part of it (`q[1]`, `q[3:0]`), counted from
  /// its least significant bit. [wire] alone when the finding is about every
  /// bit, or the report gives no bits.
  String get registerName {
    final w = width;
    final l = lo;
    final h = hi;
    if (w == null || l == null || h == null) return wire;
    if (l < 0 || h < l || h >= w) return wire;
    if (l == 0 && h == w - 1) return wire;
    return l == h ? '$wire[$l]' : '$wire[$h:$l]';
  }
}

/// Turns checkrtl findings into LintCrux [Violation]s.
///
/// The decision code of the engine: which severity a finding gets, where it
/// is reported, and which key merges it with the CDC engine's finding for the
/// same register. Its mutation proof is
/// `test/services/engines/checkrtl/checkrtl_mapping_mutation_test.dart`.
abstract final class CheckrtlFindingMapper {
  /// The engine id every violation carries.
  static const String engineId = 'checkrtl';

  /// The kind checkrtl gives a crossing into a register whose enable is
  /// synchronized from the source clock. The plugin hides it unless `-all`
  /// is given, and grades it with its rule (`cdc`, an error); LintCrux
  /// reports it as a warning: the crossing is very likely protected, but a
  /// reviewer must confirm the data is held while the enable crosses.
  static const String qualifiedKind = 'qualified';

  /// The checkrtl rules whose findings are clock-domain crossings: `cdc`
  /// (one signal) and `cdcbus` (a bus synchronized bit by bit), the findings
  /// the CDC engine reports as crossings.
  static const Set<String> crossingRules = <String>{'cdc', 'cdcbus'};

  /// The rule id of a waived crossing: [CheckrtlFindingMapper.engineId] and
  /// this, as the CDC engine reports a crossing it was told is reviewed as
  /// `cdc/reviewed-crossing`.
  static const String reviewedCrossingRule = 'reviewed-crossing';

  /// The `raw` key that carries a waived finding's reason, the key the CDC
  /// engine's reviewed crossing uses.
  static const String reviewReasonKey = 'review_reason';

  /// Whether [finding] is a crossing that a waiver accepted: in the design
  /// (`(* checkrtl_waive *)`, `ASYNC_REG`) or in a `-waivers` file. Such a
  /// finding is reported as a reviewed crossing, never dropped.
  ///
  /// [crossings] exists for the mutation proof; every caller leaves it at
  /// [crossingRules].
  static bool isReviewedCrossing(
    CheckrtlFinding finding, {
    @visibleForTesting Set<String> crossings = crossingRules,
  }) => finding.waived && crossings.contains(finding.rule);

  /// The rule id of [finding]: `checkrtl/<rule>`, or
  /// `checkrtl/reviewed-crossing` for a waived crossing
  /// ([isReviewedCrossing]). The kind stays in `raw['checkrtl.kind']` and the
  /// rule in `raw['checkrtl.rule']`, so a waiver or a filter by rule covers
  /// every kind of that rule, as the plugin's own `-rule` does.
  ///
  /// [reviewed] exists for the mutation proof; every caller leaves it at
  /// [isReviewedCrossing].
  static String ruleIdOf(
    CheckrtlFinding finding, {
    @visibleForTesting
    bool Function(CheckrtlFinding finding) reviewed = isReviewedCrossing,
  }) => reviewed(finding)
      ? '$engineId/$reviewedCrossingRule'
      : 'checkrtl/${finding.rule.isEmpty ? 'unknown' : finding.rule}';

  /// The severity of [finding].
  ///
  /// The report's own `severity` (`error`, `warning`, `info`) decides, except
  /// that a [qualifiedKind] crossing is a warning, and a waived finding is a
  /// note: it is kept visible, as the CDC engine keeps a reviewed crossing,
  /// rather than dropped. A finding with no severity, or one this version
  /// does not know, is an error: a missing grade must never hide a defect
  /// behind a milder one.
  ///
  /// [qualified] and [grade] exist for the mutation proof, which runs a
  /// broken kind or grading through this function; every caller leaves them
  /// at [qualifiedKind] and [gradeOf].
  static Severity severityOf(
    CheckrtlFinding finding, {
    @visibleForTesting String qualified = qualifiedKind,
    @visibleForTesting Severity Function(String? severity) grade = gradeOf,
  }) {
    if (finding.waived) return Severity.note;
    if (finding.kind == qualified) return Severity.warning;
    return grade(finding.severity);
  }

  /// The LintCrux severity of a report's `severity` value: `warning` and
  /// `info` (a note) as named, anything else, a missing value included, an
  /// error.
  static Severity gradeOf(String? severity) => switch (severity) {
    'warning' => Severity.warning,
    'info' => Severity.note,
    _ => Severity.error,
  };

  /// The span a finding is reported at: [CheckrtlFinding.registerSrc] (the
  /// block that writes the register, where the CDC engine reports the same
  /// crossing), else [CheckrtlFinding.src] (the declaration), else `null`.
  static CdcSourceSpan? anchorOf(CheckrtlFinding finding) =>
      CdcSourceSpan.parse(finding.registerSrc) ??
      CdcSourceSpan.parse(finding.src);

  /// The checkrtl kind of a design clock that the `-sdc` file does not
  /// declare (rule `sdc`).
  static const String unconstrainedClockKind = 'unconstrained';

  /// The `merge_key` (see [MergeKey]) of [finding], or `null`.
  ///
  /// A crossing (`cdc`) is keyed on its module and capturing register,
  /// `crossing/reg:<module>.<register>`, the key the CDC engine puts on its
  /// finding for the same register. An asynchronous reset computed from
  /// logic (`rstglitch`, `computed` or `gated`) is keyed
  /// `reset/reg:<module>.<register>`, the key of the CDC engine's
  /// `cdc/async-reset-from-logic`. A register with no reset that decides what
  /// registers capture (`xctrl`, both its kinds) is keyed
  /// `unreset/reg:<module>.<register>`, the key the netlist engine's
  /// `netlist/unreset-control` puts on the same register. The register is
  /// [CheckrtlFinding.registerName]: the bits are named when they are part
  /// of a wider wire (`q[1]`), as the CDC engine names them. A clock of the
  /// top module [topModule] that the `-sdc` file does not declare (`sdc`,
  /// kind [unconstrainedClockKind]) is keyed `unconstrained/clock:<net>`, the
  /// key the constraints engine puts on its finding for a clock that no
  /// declared clock reaches; a clock net inside another module is not keyed,
  /// because its name alone does not say which instance it is. Nothing else
  /// is keyed: a finding no other engine reports has nothing to merge with.
  ///
  /// A waived finding of a crossing or a computed reset has no key, as the CDC
  /// engine's reviewed crossing has none: the other engine may not know about
  /// the waiver and still report the register as an error, and merged, the
  /// note would become an error row whose message says the crossing was
  /// accepted. The two stay two rows.
  ///
  /// [unconstrained] and [keyWaived] exist for the mutation proof; every
  /// caller leaves them at [unconstrainedClockKind] and false.
  static String? mergeKeyOf(
    CheckrtlFinding finding, {
    String? topModule,
    @visibleForTesting String unconstrained = unconstrainedClockKind,
    @visibleForTesting bool keyWaived = false,
  }) {
    if (finding.rule == 'sdc') {
      if (finding.kind != unconstrained ||
          topModule == null ||
          finding.module != topModule ||
          finding.wire.isEmpty) {
        return null;
      }
      final key = 'unconstrained/clock:${finding.wire}';
      return MergeKey.isValid(key) ? key : null;
    }
    if (finding.waived && !keyWaived) return null;
    final topic = switch (finding.rule) {
      'cdc' => 'crossing',
      'rstglitch' => 'reset',
      'xctrl' => 'unreset',
      _ => null,
    };
    if (topic == null || finding.module.isEmpty || finding.wire.isEmpty) {
      return null;
    }
    final key = '$topic/reg:${finding.module}.${finding.registerName}';
    return MergeKey.isValid(key) ? key : null;
  }

  /// The violation for [finding].
  ///
  /// [paths] names each file the way the project does (yosys-slang writes
  /// them relative to the directory Yosys ran in). [fallback] is the location
  /// of a finding with no source position (`sdc/no_object`). [topModule] is
  /// the design's top module, which an unconstrained clock's merge key needs
  /// (see [mergeKeyOf]).
  ///
  /// A waived crossing ([isReviewedCrossing]) is the note the CDC engine
  /// gives a reviewed crossing: rule `checkrtl/reviewed-crossing`, severity
  /// note, the waiver's reason in the message and in `raw['review_reason']`,
  /// the same anchor and `raw` keys as the finding it replaces, and no merge
  /// key. Another waived finding stays under its own rule, as a note naming
  /// the waiver. Neither is ever dropped.
  ///
  /// [reviewed], [severity] and [mergeKey] exist for the mutation proof;
  /// every caller leaves them at [isReviewedCrossing], [severityOf] and
  /// [mergeKeyOf] (with [topModule]).
  static Violation toViolation(
    CheckrtlFinding finding, {
    required YosysSpanPathResolver paths,
    required SourceLocation fallback,
    String? topModule,
    @visibleForTesting
    bool Function(CheckrtlFinding finding) reviewed = isReviewedCrossing,
    @visibleForTesting
    Severity Function(CheckrtlFinding finding) severity = _severityOf,
    @visibleForTesting String? Function(CheckrtlFinding finding)? mergeKey,
  }) {
    SourceLocation? locate(CdcSourceSpan? span) => span == null
        ? null
        : SourceLocation(
            file: paths.resolve(span.file),
            line: span.line,
            column: span.column,
          );

    final location = locate(anchorOf(finding)) ?? fallback;
    final related = <SourceLocation>[];
    for (final raw in <String>[finding.sourceSrc, finding.src]) {
      final extra = locate(CdcSourceSpan.parse(raw));
      if (extra != null && extra != location && !related.contains(extra)) {
        related.add(extra);
      }
    }
    // `module.signal [bits]: `, as the plugin's printed report places it; a
    // finding about the constraints alone names no signal.
    final signal = finding.range.isEmpty ? finding.wire : finding.range;
    final subject = finding.module.isEmpty || signal.isEmpty
        ? ''
        : '${finding.module}.$signal: ';
    final isReviewed = reviewed(finding);
    final reason = finding.waiver.isEmpty ? 'no reason given' : finding.waiver;
    final String message;
    if (isReviewed) {
      final text = finding.text.trimRight();
      final stop = text.isEmpty || text.endsWith('.') ? '' : '.';
      message =
          '$subject$text$stop This is a reviewed crossing, accepted with the '
          'reason: $reason';
    } else if (finding.waived) {
      message =
          'Waived in the design'
          '${finding.waiver.isEmpty ? '' : ' (${finding.waiver})'}: '
          '$subject${finding.text}';
    } else {
      message = '$subject${finding.text}';
    }
    final key = (mergeKey ?? (f) => mergeKeyOf(f, topModule: topModule))(
      finding,
    );
    return Violation(
      engineId: engineId,
      ruleId: ruleIdOf(finding, reviewed: reviewed),
      severity: severity(finding),
      message: message,
      location: location,
      relatedLocations: related,
      raw: <String, dynamic>{
        // The rule id no longer names the plugin's rule.
        if (isReviewed) 'checkrtl.rule': finding.rule,
        'checkrtl.kind': finding.kind,
        'checkrtl.severity': ?finding.severity,
        if (finding.module.isNotEmpty) 'module': finding.module,
        if (finding.wire.isNotEmpty) 'path': finding.wire,
        if (finding.range.isNotEmpty) 'range': finding.range,
        if (finding.object.isNotEmpty) 'object': finding.object,
        if (finding.pins.isNotEmpty) 'pins': finding.pins,
        if (finding.waived) 'waived': true,
        if (finding.waiver.isNotEmpty) 'waiver': finding.waiver,
        if (isReviewed) reviewReasonKey: reason,
        MergeKey.rawKey: ?key,
      },
    );
  }

  static Severity _severityOf(CheckrtlFinding finding) => severityOf(finding);
}
