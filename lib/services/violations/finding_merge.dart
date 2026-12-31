// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:meta/meta.dart';

/// The key an engine puts on a finding it wants merged with the same finding
/// from another engine: `raw['merge_key']`.
///
/// ### Grammar
///
/// ```text
/// merge_key = topic "/" kind ":" name
/// topic     = [a-z] [a-z0-9_-]*         what is wrong: crossing, reset, init
/// kind      = "reg" | "signal" | "clock"
/// name      = <module> "." <path>        for reg and signal
///           | <net>                      for clock
/// ```
///
/// Names are the hierarchical names after flattening, as Yosys writes them
/// (`top.u_rx.sync_q`), so two engines that elaborate the same design name the
/// same register the same way. A name has no whitespace; a `reg` or `signal`
/// name has a module part and a path part. Examples:
///
/// - `crossing/reg:top.u_rx.sync_q`: a clock-domain crossing, keyed on the
///   register that captures it.
/// - `reset/reg:top.q`: a reset-pin finding on register `q`.
/// - `init/signal:top.counter`: an initial value on signal `counter`.
///
/// The topic keeps two different problems on one register apart: an
/// unsynchronized crossing and a glitchy reset on the same flop are two
/// findings, and a merge across them would lose one.
///
/// Keys are compared as exact strings. A key that does not follow the grammar
/// is ignored, so the finding is shown as reported: a malformed key costs a
/// duplicate, never a lost finding.
abstract final class MergeKey {
  /// The `raw` member that holds the key.
  static const String rawKey = 'merge_key';

  /// The kinds of name a key can carry.
  static const Set<String> kinds = <String>{'reg', 'signal', 'clock'};

  static final RegExp _grammar = RegExp(
    r'^([a-z][a-z0-9_-]*)/(reg|signal|clock):(\S+)$',
  );

  static final RegExp _hierarchical = RegExp(r'^[^.\s]+\.\S+$');

  /// Whether [key] follows the grammar.
  static bool isValid(String key) {
    final m = _grammar.firstMatch(key);
    if (m == null) return false;
    final kind = m.group(2)!;
    final name = m.group(3)!;
    if (kind == 'clock') return true;
    return _hierarchical.hasMatch(name);
  }

  /// The key for a register [module].[path] under [topic].
  static String register(String topic, String module, String path) =>
      _checked('$topic/reg:$module.$path');

  /// The key for a signal [module].[path] under [topic].
  static String signal(String topic, String module, String path) =>
      _checked('$topic/signal:$module.$path');

  /// The key for clock net [net] under [topic].
  static String clock(String topic, String net) =>
      _checked('$topic/clock:$net');

  static String _checked(String key) {
    if (!isValid(key)) {
      throw ArgumentError.value(key, 'key', 'not a merge key');
    }
    return key;
  }

  /// The valid merge key [violation] carries, or `null`.
  ///
  /// Read from `raw['merge_key']`, or from `raw['properties']['merge_key']`
  /// for a finding read back from a SARIF file, where the writer moved it.
  static String? of(Violation violation) {
    final key = _member(violation.raw, rawKey);
    return key is String && isValid(key) ? key : null;
  }
}

/// The engines that also reported a merged finding: `raw['also_reported_by']`,
/// or `raw['properties']['also_reported_by']` for a finding read back from a
/// SARIF file. Empty for a finding no other engine reported.
List<String> alsoReportedBy(Violation violation) {
  final value = _member(violation.raw, FindingMerge.alsoReportedByKey);
  if (value is! List) return const <String>[];
  return <String>[
    for (final e in value)
      if (e is String && e.isNotEmpty) e,
  ];
}

/// Every engine that reported [violation]: its own, then the others in
/// [FindingMerge.compareEngines] order.
List<String> reportingEngines(Violation violation) => <String>[
  violation.engineId,
  for (final e in alsoReportedBy(violation))
    if (e != violation.engineId) e,
];

Object? _member(Map<String, dynamic> raw, String key) {
  if (raw.containsKey(key)) return raw[key];
  final props = raw['properties'];
  if (props is Map && props.containsKey(key)) return props[key];
  return null;
}

/// Merges the findings that several engines report for one thing into one
/// finding that names every engine.
///
/// A pure function over a run's findings, applied where they are read: the
/// violation store's view (`InMemoryViolationStore`), which the table, the
/// inspector, the headless run, its `--json` document, the MCP `lint` tool,
/// the SARIF export and the baseline gate all read. Never inside the
/// per-engine lint cache: a cached engine result is that engine's raw output
/// and stays valid whichever other engines run.
///
/// ### The rules
///
/// - Findings with equal [MergeKey]s from **different** engines collapse into
///   one. Findings with the same key from one engine stay separate findings.
///   A finding without a valid key is untouched.
/// - The kept finding is the one from the engine first in [compareEngines]
///   order: LintCrux's own engines ([firstPartyPrecedence]), then every other
///   engine by id. Its rule, message and file are unchanged, so its
///   `signature` and its baseline match are the same whether or not the other
///   engine ran. When the kept engine reported the key more than once, each of
///   those findings is kept and annotated.
/// - A kept finding gains `raw['also_reported_by']`: the other engines, in
///   [compareEngines] order. Each dropped finding's location is added to its
///   `relatedLocations`.
/// - Its severity is the most severe of the group's: a dropped error is never
///   shown as a warning.
/// - A waiver or suppression on any finding of the group suppresses the kept
///   one: its own suppression, else the first dropped finding's.
abstract final class FindingMerge {
  /// The `raw` member that lists the other engines.
  static const String alsoReportedByKey = 'also_reported_by';

  /// LintCrux's own engines, in the order their findings are kept. An engine
  /// LintCrux adds goes into this list.
  static const List<String> firstPartyPrecedence = <String>[
    'cdc',
    'netlist',
    'constraints',
    'liberty',
    'gatelevel',
  ];

  /// The order in which engines' findings are kept: [firstPartyPrecedence]
  /// first, in its order, then every other engine by id.
  static int compareEngines(String a, String b) {
    final ra = _rank(a);
    final rb = _rank(b);
    if (ra != rb) return ra.compareTo(rb);
    return a.compareTo(b);
  }

  static int _rank(String engineId) {
    final i = firstPartyPrecedence.indexOf(engineId);
    return i < 0 ? firstPartyPrecedence.length : i;
  }

  /// [violations] with every group of equal merge keys from different engines
  /// collapsed. Order is kept: a kept finding stays where it was, a dropped
  /// one is removed. Returns [violations] itself when nothing merges.
  ///
  /// [keyOf] and [compare] exist for the mutation proof
  /// (`test/services/violations/finding_merge_mutation_test.dart`), which runs
  /// deliberately broken key equality and precedence through this function;
  /// every caller leaves them at [MergeKey.of] and [compareEngines].
  static List<Violation> merge(
    List<Violation> violations, {
    @visibleForTesting String? Function(Violation) keyOf = MergeKey.of,
    @visibleForTesting int Function(String, String) compare = compareEngines,
  }) {
    final groups = <String, List<int>>{};
    for (var i = 0; i < violations.length; i++) {
      final key = keyOf(violations[i]);
      if (key == null) continue;
      (groups[key] ??= <int>[]).add(i);
    }
    if (groups.isEmpty) return violations;

    final replaced = <int, Violation>{};
    final dropped = <int>{};
    for (final members in groups.values) {
      final engines = <String>{for (final i in members) violations[i].engineId};
      if (engines.length < 2) continue;
      final keptEngine = engines.reduce((a, b) => compare(a, b) <= 0 ? a : b);
      final kept = <int>[
        for (final i in members)
          if (violations[i].engineId == keptEngine) i,
      ];
      final others =
          <int>[
            for (final i in members)
              if (violations[i].engineId != keptEngine) i,
          ]..sort((a, b) {
            final c = compare(violations[a].engineId, violations[b].engineId);
            return c != 0 ? c : a.compareTo(b);
          });
      dropped.addAll(others);
      final otherFindings = [for (final i in others) violations[i]];
      for (final i in kept) {
        replaced[i] = _annotate(violations[i], otherFindings, compare);
      }
    }
    if (dropped.isEmpty) return violations;
    return <Violation>[
      for (var i = 0; i < violations.length; i++)
        if (!dropped.contains(i)) replaced[i] ?? violations[i],
    ];
  }

  static Violation _annotate(
    Violation kept,
    List<Violation> others,
    int Function(String, String) compare,
  ) {
    final engines = <String>{
      ...alsoReportedBy(kept),
      for (final o in others) ...reportingEngines(o),
    }..remove(kept.engineId);
    final orderedEngines = engines.toList()..sort(compare);

    final related = <SourceLocation>[...kept.relatedLocations];
    for (final o in others) {
      if (o.location != kept.location && !related.contains(o.location)) {
        related.add(o.location);
      }
    }

    var severity = kept.severity;
    for (final o in others) {
      if (severityCompare(o.severity, severity) < 0) severity = o.severity;
    }

    var suppression = kept.suppression;
    if (suppression == null) {
      for (final o in others) {
        if (o.suppression != null) {
          suppression = o.suppression;
          break;
        }
      }
    }

    // Where the list goes: beside the key, or, for a finding read back from
    // a SARIF file that already names other engines, where the reader left
    // it, so the file's old list cannot shadow the new one on the next write.
    final engineList = List<String>.unmodifiable(orderedEngines);
    final raw = <String, dynamic>{...kept.raw};
    final props = raw['properties'];
    if (!raw.containsKey(alsoReportedByKey) &&
        props is Map &&
        props.containsKey(alsoReportedByKey)) {
      raw['properties'] = <String, dynamic>{
        for (final e in props.entries) '${e.key}': e.value,
        alsoReportedByKey: engineList,
      };
    } else {
      raw[alsoReportedByKey] = engineList;
    }

    return Violation(
      engineId: kept.engineId,
      ruleId: kept.ruleId,
      severity: severity,
      message: kept.message,
      location: kept.location,
      relatedLocations: List<SourceLocation>.unmodifiable(related),
      suppression: suppression,
      raw: Map<String, dynamic>.unmodifiable(raw),
    );
  }
}
