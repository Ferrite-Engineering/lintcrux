// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// How far one reported parse error reaches when deciding whether an engine
/// parsed a file.
enum ParseErrorReach {
  /// The engine reads each file on its own, so a parse error in another file
  /// says nothing about this one (Verible).
  file,

  /// The engine reads the whole design and stops reporting at an error limit,
  /// so a parse error anywhere in its run can hide one in this file: the
  /// engine is not counted for any file of that run (Verilator, slang).
  run,
}

/// What counts as "this engine reported a parse error", for one engine.
@immutable
class EngineParseErrorRule {
  /// Creates an [EngineParseErrorRule].
  const EngineParseErrorRule({required this.reach, required this.matches});

  /// How far a matching finding reaches.
  final ParseErrorReach reach;

  /// Whether a finding of the engine's raw output is a parse error.
  final bool Function(Violation finding) matches;
}

/// One engine of a run, as [ParseLimitation] reads it.
@immutable
class EngineParseRecord {
  /// Creates an [EngineParseRecord].
  const EngineParseRecord({
    required this.engineId,
    required this.completed,
    required this.inputs,
    required this.findings,
  });

  /// The engine.
  final String engineId;

  /// Whether the engine finished in phase `completed`: not failed, timed out,
  /// cancelled or unavailable.
  final bool completed;

  /// The source files the engine was given.
  final List<String> inputs;

  /// The engine's own findings, before any transformer (severity override,
  /// waiver) touched them.
  final List<Violation> findings;
}

/// An svlint `parse_error` on a file another engine of the same run parsed
/// is a note about svlint, not a design error.
///
/// svlint's parser (sv-parser) follows IEEE 1800 Annex A to the letter and
/// has gaps of its own, so it rejects files that Verilator, slang and Verible
/// accept. Reported as `svlint/parse_error` at error severity, each such file
/// failed a CI gate on a design nothing else objected to. [rewrite] turns the
/// finding into [ruleId], a [Severity.note] whose message names the engines
/// that did parse the file. A file no engine could parse keeps its error.
///
/// ### The decision
///
/// For an svlint finding with rule [parseErrorRuleId] on file F, another
/// engine counts as having parsed F when all of these hold:
///
/// - it is in [parseErrorRules] (an engine that parses SystemVerilog source);
/// - it finished `completed`, not failed, timed out, cancelled or
///   unavailable;
/// - F is among the files it was given;
/// - it reported no parse error ([EngineParseErrorRule.matches]) on F, or,
///   for an engine whose reach is [ParseErrorReach.run], on any file.
///
/// The test reads each engine's raw output, so a waiver or a severity
/// override on another engine's syntax error cannot make it count.
///
/// ### Where it runs
///
/// `ParallelEngineRunner.runAll`, once every engine is terminal, on svlint's
/// raw findings; the rewritten ones then go through the run's transformer
/// chain like any finding, so a severity override or waiver on [ruleId]
/// applies. The desktop app and the headless binary both run engines through
/// that runner, so the table, the inspector, `--json`, the MCP `lint` tool,
/// SARIF and the baseline gate read the same finding. The lint cache keeps
/// svlint's output as svlint printed it, and its key does not change.
abstract final class ParseLimitation {
  /// The engine whose parse errors are rewritten.
  static const String engineId = 'svlint';

  /// svlint's parse error, as `SvlintParser` names it.
  static const String parseErrorRuleId = 'svlint/parse_error';

  /// The note a rewritten finding carries.
  static const String ruleId = 'svlint/parse-limitation';

  /// The `raw` member listing the engines that parsed the file.
  static const String parsedByKey = 'parsed_by';

  /// The `raw` member keeping svlint's own finding: its rule, message, line
  /// and column.
  static const String originalKey = 'svlint.original';

  /// What counts as a parse error, per engine. One entry per engine that
  /// parses SystemVerilog source; an engine missing here never counts.
  ///
  /// - **verilator**: an error with no warning code (`verilator/UNCLASSIFIED`).
  ///   Verilator prints every lexer, preprocessor and parser error, `syntax
  ///   error, unexpected ...` among them, as `%Error:` with no code; a coded
  ///   error (`%Error-PINNOTFOUND`) comes after the parse. The few uncoded
  ///   elaboration errors also match, which can only keep an svlint error.
  ///   Reach: run (`--error-limit`).
  /// - **slang**: any error or fatal diagnostic. Its parse diagnostics
  ///   (`ExpectedExpression`, `ExpectedToken`, ...) carry no subsystem in the
  ///   JSON, so every error counts. Reach: run (`--error-limit`).
  /// - **verible**: a finding with no rule name (`verible/UNCLASSIFIED`, which
  ///   is how `syntax error at token ...` and `preprocessing error at token
  ///   ...` arrive, since every lint rule names itself), a `syntax-error` rule,
  ///   or a message that says `syntax error` or `preprocessing error`. Reach:
  ///   file, because Verible reads each file on its own.
  static final Map<String, EngineParseErrorRule> parseErrorRules =
      Map<String, EngineParseErrorRule>.unmodifiable(
        <String, EngineParseErrorRule>{
          'verilator': const EngineParseErrorRule(
            reach: ParseErrorReach.run,
            matches: _verilatorParseError,
          ),
          'slang': const EngineParseErrorRule(
            reach: ParseErrorReach.run,
            matches: _slangParseError,
          ),
          'verible': const EngineParseErrorRule(
            reach: ParseErrorReach.file,
            matches: _veribleParseError,
          ),
        },
      );

  static bool _errorOrWorse(Severity s) =>
      severityCompare(s, Severity.error) <= 0;

  static bool _verilatorParseError(Violation v) =>
      v.ruleId == 'verilator/UNCLASSIFIED' && _errorOrWorse(v.severity);

  static bool _slangParseError(Violation v) => _errorOrWorse(v.severity);

  static bool _veribleParseError(Violation v) {
    if (v.ruleId == 'verible/UNCLASSIFIED') return true;
    if (v.ruleId == 'verible/syntax-error') return true;
    final m = v.message.toLowerCase();
    return m.contains('syntax error') || m.contains('preprocessing error');
  }

  /// Whether [finding] is the svlint parse error this pass rewrites.
  static bool isSvlintParseError(Violation finding) =>
      finding.engineId == engineId && finding.ruleId == parseErrorRuleId;

  /// Whether [record]'s engine parsed [file] (see the class documentation),
  /// by [rules].
  static bool parsedFile(
    EngineParseRecord record,
    String file, {
    Map<String, EngineParseErrorRule>? rules,
  }) {
    final rule = (rules ?? parseErrorRules)[record.engineId];
    if (rule == null) return false;
    if (!record.completed) return false;
    final target = _key(file);
    if (!record.inputs.any((input) => _key(input) == target)) return false;
    for (final finding in record.findings) {
      if (!rule.matches(finding)) continue;
      if (rule.reach == ParseErrorReach.run) return false;
      if (_key(finding.location.file) == target) return false;
    }
    return true;
  }

  /// [svlintFindings] with each svlint parse error that another engine of
  /// [others] parsed the file of turned into a [ruleId] note.
  ///
  /// The result has the same length and order; a finding left alone is the
  /// same object. Returns [svlintFindings] itself when nothing changes.
  ///
  /// [parsed] exists for the mutation proof
  /// (`test/services/violations/parse_limitation_mutation_test.dart`), which
  /// runs deliberately broken decisions through this function; every caller
  /// leaves it at [parsedFile].
  static List<Violation> rewrite(
    List<Violation> svlintFindings,
    List<EngineParseRecord> others, {
    @visibleForTesting
    bool Function(EngineParseRecord record, String file) parsed = _parsedFile,
  }) {
    if (!svlintFindings.any(isSvlintParseError)) return svlintFindings;
    var changed = false;
    final out = <Violation>[];
    for (final finding in svlintFindings) {
      if (!isSvlintParseError(finding)) {
        out.add(finding);
        continue;
      }
      final parsedBy = <String>[
        for (final record in others)
          if (record.engineId != engineId &&
              parsed(record, finding.location.file))
            record.engineId,
      ];
      if (parsedBy.isEmpty) {
        out.add(finding);
        continue;
      }
      changed = true;
      out.add(
        _note(
          finding,
          parsedBy.toSet().toList()..sort(FindingMerge.compareEngines),
        ),
      );
    }
    return changed ? out : svlintFindings;
  }

  static bool _parsedFile(EngineParseRecord record, String file) =>
      parsedFile(record, file);

  /// The message of a rewritten finding, naming [parsedBy] in order.
  static String messageFor(List<String> parsedBy) =>
      'svlint could not parse this file, so svlint did not lint it; '
      '${_list(parsedBy)} parsed it without a syntax error';

  static String _list(List<String> names) {
    if (names.length == 1) return names.single;
    return '${names.sublist(0, names.length - 1).join(', ')} '
        'and ${names.last}';
  }

  static Violation _note(Violation finding, List<String> parsedBy) {
    return Violation(
      engineId: finding.engineId,
      ruleId: ruleId,
      severity: Severity.note,
      message: messageFor(parsedBy),
      location: finding.location,
      relatedLocations: finding.relatedLocations,
      suppression: finding.suppression,
      raw: Map<String, dynamic>.unmodifiable(<String, dynamic>{
        ...finding.raw,
        parsedByKey: List<String>.unmodifiable(parsedBy),
        originalKey: Map<String, Object?>.unmodifiable(<String, Object?>{
          'rule': finding.ruleId,
          'message': finding.message,
          'line': finding.location.line,
          'column': finding.location.column,
        }),
      }),
    );
  }

  /// One spelling per file: absolute and normalized, and case-folded on
  /// Windows (`p.canonicalize`).
  static String _key(String path) => p.canonicalize(path);
}
