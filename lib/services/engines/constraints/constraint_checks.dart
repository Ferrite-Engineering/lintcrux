// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/constraints/constraint_design.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:path/path.dart' as p;

// Pure Dart: no Flutter, no dart:io. The checks the `constraints` engine
// makes over parsed constraint files, the top module's ports and, for SDC and
// XDC, the design's nets, cells and pins.

/// One parsed constraint file.
class ParsedConstraintFile {
  /// Creates the pair.
  const ParsedConstraintFile({
    required this.path,
    required this.format,
    required this.result,
  });

  /// The file's absolute path.
  final String path;

  /// Its format.
  final ConstraintFormat format;

  /// What reading it produced.
  final ConstraintParseResult result;
}

/// One finding of a check, before it becomes a `Violation`.
class ConstraintFinding {
  /// Creates a finding.
  const ConstraintFinding({
    required this.ruleId,
    required this.severity,
    required this.message,
    this.file,
    this.line = 1,
    this.column = 1,
    this.declaration,
    this.port,
    this.pin,
    this.object,
    this.extra = const <String, Object?>{},
  });

  /// The rule's local id, without the `constraints/` prefix.
  final String ruleId;

  /// The rule's default severity.
  final Severity severity;

  /// What is wrong, in a sentence.
  final String message;

  /// The constraint file the finding sits in, or `null` when it sits on
  /// [declaration].
  final String? file;

  /// 1-based line in [file].
  final int line;

  /// 1-based column in [file].
  final int column;

  /// The port's declaration in the RTL, for a finding that sits there.
  final CdcSourceSpan? declaration;

  /// The port the finding is about, for the `raw` map.
  final String? port;

  /// The pin the finding is about, for the `raw` map.
  final String? pin;

  /// The object pattern the finding is about, for the `raw` map.
  final String? object;

  /// Further `raw` entries.
  final Map<String, Object?> extra;
}

/// Local ids of the design rules, as `lib/data/rules/constraints.json` lists
/// them.
abstract final class ConstraintRuleIds {
  /// A constraint names a port the top module does not have.
  static const String unknownPort = 'unknown-port';

  /// A top-level port has no pin.
  static const String unconstrainedPort = 'unconstrained-port';

  /// A constraint names a bit the port does not have.
  static const String bitOutOfRange = 'bit-out-of-range';

  /// A second port is put on a pin another port already has.
  static const String pinReused = 'pin-reused';

  /// A port or bus bit is put on two different pins.
  static const String portReassigned = 'port-reassigned';

  /// A line no reader recognised.
  static const String unparsedLine = 'unparsed-line';

  /// An SDC or XDC query, or a bare name, matches no port, net, cell or pin.
  static const String objectNotFound = 'object-not-found';

  /// An SDC or XDC names a clock no `create_clock` or
  /// `create_generated_clock` declares.
  static const String unknownClock = 'unknown-clock';

  /// Ports with no `set_input_delay` or `set_output_delay`: one summary.
  static const String missingIoDelay = 'missing-io-delay';

  /// A combinational loop, named by its nets.
  static const String combinationalLoop = 'combinational-loop';

  /// A sequential cell whose clock pin no declared or generated clock
  /// reaches.
  static const String noClock = 'no-clock';

  /// A sequential cell whose clock net nothing drives.
  static const String undrivenClock = 'undriven-clock';

  /// A multiplexer in logic that selects between clocks.
  static const String clockMuxInFabric = 'clock-mux-in-fabric';

  /// An input of a clock-buffer multiplexer that no clock reaches.
  static const String clockMuxUnclockedInput = 'clock-mux-unclocked-input';

  /// A clock-buffer multiplexer between clocks that nothing relates.
  static const String clockMuxUnconstrained = 'clock-mux-unconstrained';

  /// A clock pin two unrelated clocks reach.
  static const String multipleClocks = 'multiple-clocks';

  /// The clock checks could not resolve every clock constraint.
  static const String clockCoverageIncomplete = 'clock-coverage-incomplete';
}

/// The longest list of bits one `unconstrained-port` message spells out.
const int kMaxListedBits = 16;

/// The longest list of ports one `missing-io-delay` message spells out per
/// direction.
const int kMaxListedPorts = 10;

/// The longest list of nets one `combinational-loop` message spells out.
const int kMaxListedLoopNets = 8;

/// Checks [files] against [ports], the ports of the module [topModule], and
/// the SDC and XDC object queries against [design] (nets, cells and pins are
/// not judged when it is `null`). [loops] are the design's combinational
/// loops, reported last. [matcher] decides whether a name matches a pattern;
/// a test hands in a broken one to prove the checks depend on it.
///
/// [derivedClocks] are the names of the clocks an MMCM or PLL of the design
/// derives (`checkClockCoverage`'s `onDerivedClockNames`): a query naming
/// one is not `unknown-clock`. Empty when the flattened design was not read,
/// and then such a clock gets the note.
///
/// Findings come back in file order (each file's pin findings, then its
/// object findings, then its unrecognized lines), then the unconstrained
/// ports in declaration order, then the I/O delay summary, then the loops.
/// Pins and ports are compared within one format: a pin number in a `.pcf`
/// and one in a `.cst` belong to different devices.
List<ConstraintFinding> checkConstraints({
  required List<ElaboratedPort> ports,
  required List<ParsedConstraintFile> files,
  required String topModule,
  ConstraintDesign? design,
  List<CombinationalLoop> loops = const <CombinationalLoop>[],
  NameMatcher matcher = matchObjectName,
  Set<String> derivedClocks = const <String>{},
}) {
  final byName = <String, ElaboratedPort>{
    for (final port in ports) port.name: port,
  };
  final findings = <ConstraintFinding>[];
  final portNames =
      (design ?? ConstraintDesign(ports: ports, cells: {}, nets: {}, pins: {}))
          .portNames;
  final clocks = _declaredClocks(
    files,
    portNames,
    matcher,
  )?.union(derivedClocks);

  // Per format: the first owner of each pin, the first pin of each port bit,
  // and which bits have a pin at all.
  final pinOwners = <ConstraintFormat, Map<String, _Placement>>{};
  final firstPins = <ConstraintFormat, Map<String, _Placement>>{};
  final placed = <ConstraintFormat, Map<String, Set<int?>>>{};

  for (final file in files) {
    final owners = pinOwners.putIfAbsent(file.format, () => {});
    final pins = firstPins.putIfAbsent(file.format, () => {});
    final placedBits = placed.putIfAbsent(file.format, () => {});
    final name = p.basename(file.path);

    for (final entry in file.result.entries) {
      ConstraintFinding at(
        String ruleId,
        Severity severity,
        String message, {
        String? pin,
      }) => ConstraintFinding(
        ruleId: ruleId,
        severity: severity,
        message: message,
        file: file.path,
        line: entry.line,
        column: entry.column,
        port: entry.port,
        pin: pin ?? entry.pin,
      );

      final resolved = _resolve(entry, byName);
      switch (resolved) {
        case _Unknown():
          final bus = _lookupPort(entry, entry.port, byName);
          findings.add(
            at(
              ConstraintRuleIds.unknownPort,
              Severity.error,
              bus != null && bus.isBus && entry.bit == null
                  ? '`${entry.port}` is a ${bus.width}-bit bus in `$topModule`, '
                        'so a constraint has to name a bit, such as '
                        '`${entry.port}[${bus.indexRange.$2}]`.'
                  : 'Port `${entry.written}` is not a port of `$topModule`.'
                        '${_didYouMean(entry.port, byName.keys)}',
            ),
          );
        case _OutOfRange(:final port):
          findings.add(
            at(
              ConstraintRuleIds.bitOutOfRange,
              Severity.error,
              port.isBus
                  ? '`${entry.written}` is out of range: `${port.name}` is '
                        'declared ${_range(port)}.'
                  : '`${entry.written}` is out of range: `${port.name}` is a '
                        'single bit.',
            ),
          );
        case _Resolved(:final port, :final key, :final bit):
          final pin = entry.pin;
          if (pin == null) break;
          final here = _Placement(
            key: key,
            pin: pin,
            file: file.path,
            line: entry.line,
          );
          final owner = owners[pin];
          if (owner == null) {
            owners[pin] = here;
          } else if (owner.key != key) {
            findings.add(
              at(
                ConstraintRuleIds.pinReused,
                Severity.error,
                'Pin `$pin` is already used by `${owner.key}` '
                '(${_where(owner, file.path, name)}); `$key` cannot share it.',
              ),
            );
          }
          final earlier = pins[key];
          if (earlier == null) {
            pins[key] = here;
          } else if (earlier.pin != pin) {
            findings.add(
              at(
                ConstraintRuleIds.portReassigned,
                Severity.warning,
                '`$key` is placed on pin `$pin` here and on pin '
                '`${earlier.pin}` (${_where(earlier, file.path, name)}).',
              ),
            );
          }
          placedBits.putIfAbsent(port.name, () => <int?>{}).add(bit);
      }
    }

    for (final query in file.result.queries) {
      findings.addAll(
        _checkQuery(
          query,
          file: file.path,
          topModule: topModule,
          byName: byName,
          portNames: portNames,
          clocks: clocks,
          design: design,
          matcher: matcher,
        ),
      );
    }

    for (final unparsed in file.result.unparsed) {
      findings.add(
        ConstraintFinding(
          ruleId: ConstraintRuleIds.unparsedLine,
          severity: Severity.note,
          message:
              'Line not recognized, so it was not checked: '
              '`${unparsed.text}`.',
          file: file.path,
          line: unparsed.line,
          column: unparsed.column,
        ),
      );
    }
  }

  // The ports with no pin, once per format, so a project with a `.pcf` and a
  // `.cst` is judged against each.
  // SDC places no pin, and an XDC that places none is a timing file, not a
  // pin file: neither is judged for unconstrained ports.
  final formats = <ConstraintFormat>[];
  for (final file in files) {
    if (file.format == ConstraintFormat.sdc) continue;
    if (file.format == ConstraintFormat.xdc &&
        !files.any(
          (f) =>
              f.format == ConstraintFormat.xdc &&
              f.result.entries.any((e) => e.pin != null),
        )) {
      continue;
    }
    if (!formats.contains(file.format)) formats.add(file.format);
  }
  for (final format in formats) {
    final group = <ParsedConstraintFile>[
      for (final f in files)
        if (f.format == format) f,
    ];
    final where = group.length == 1
        ? p.basename(group.first.path)
        : 'any of the ${group.length} ${format.extension} files';
    final placedBits = placed[format] ?? const <String, Set<int?>>{};
    for (final port in ports) {
      final have = placedBits[port.name] ?? const <int?>{};
      final missing = <int>[
        for (final index in port.indexes)
          if (!have.contains(port.isBus ? index : null)) index,
      ];
      if (port.isBus ? missing.isEmpty : have.isNotEmpty) continue;
      findings.add(
        ConstraintFinding(
          ruleId: ConstraintRuleIds.unconstrainedPort,
          severity: Severity.warning,
          message: _unconstrainedMessage(port, missing, where),
          file: group.first.path,
          declaration: port.declaration,
          port: port.name,
        ),
      );
    }
  }
  final summary = _ioDelaySummary(ports, files, matcher);
  if (summary != null) findings.add(summary);

  for (final loop in loops) {
    findings.add(_loopFinding(loop, files.first.path));
  }
  return findings;
}

// ---------------------------------------------------------------------------
// Object queries (SDC, XDC)
// ---------------------------------------------------------------------------

/// Every clock name the files declare, or `null` when one clock's name cannot
/// be known, so no clock is reported unknown.
///
/// A clock with no `-name` takes its first source object's name. When that
/// object is found by a wildcard, a regular expression, a filter or
/// `-nocase` (`create_clock -period 10 [get_ports sys*]`), every port the
/// source query matches is taken as a possible name: a name that might be the
/// clock's is never reported unknown. A source that is not a port query (a
/// pin, a net, `-of_objects`) leaves the name unknown.
Set<String>? _declaredClocks(
  List<ParsedConstraintFile> files,
  Map<String, String> portNames,
  NameMatcher matcher,
) {
  final out = <String>{};
  bool add(String? name, ObjectList? sources) {
    if (name != null) {
      out.add(name);
      return true;
    }
    if (sources == null) return true;
    for (final q in sources.queries) {
      if (q.kind != ConstraintObjectKind.port || q.ofObjects != null) {
        return false;
      }
      final filter = q.filter == null
          ? null
          : ObjectFilter.parse(q.filter!, const {'NAME', 'DIRECTION'});
      if (q.filter != null && filter == null) return false;
      for (final port in portNames.entries) {
        if (filter != null &&
            !filter.accepts({'NAME': port.key, 'DIRECTION': port.value})) {
          continue;
        }
        if (q.patterns.isEmpty) {
          out.add(port.key);
          continue;
        }
        for (final pattern in q.patterns) {
          final match = _safeMatch(matcher, pattern, port.key, q);
          if (match == null) return false;
          if (match) out.add(port.key);
        }
      }
    }
    return true;
  }

  for (final file in files) {
    for (final c in file.result.clocks) {
      if (!add(c.effectiveName, c.sources)) return null;
    }
    for (final c in file.result.generatedClocks) {
      if (!add(c.effectiveName, c.targets)) return null;
    }
  }
  return out;
}

String _noun(ConstraintObjectKind? kind) => switch (kind) {
  ConstraintObjectKind.port => 'port',
  ConstraintObjectKind.pin => 'pin',
  ConstraintObjectKind.net => 'net',
  ConstraintObjectKind.cell => 'cell',
  ConstraintObjectKind.clock => 'clock',
  ConstraintObjectKind.design => 'design',
  null => 'port, pin, net, cell or clock',
};

/// Whether [pattern] is a single name rather than a pattern. A `-nocase`
/// name matches every spelling of it, so it goes through the matcher.
bool _literal(ObjectQuery q, String pattern) =>
    !q.regexp && !q.nocase && !hasGlobWildcard(pattern);

List<ConstraintFinding> _checkQuery(
  ObjectQuery query, {
  required String file,
  required String topModule,
  required Map<String, ElaboratedPort> byName,
  required Map<String, String> portNames,
  required Set<String>? clocks,
  required ConstraintDesign? design,
  required NameMatcher matcher,
}) {
  if (query.quiet || query.kind == ConstraintObjectKind.design) {
    return const <ConstraintFinding>[];
  }
  if (query.ofObjects != null || query.matchesAll && query.filter == null) {
    return const <ConstraintFinding>[];
  }
  ConstraintFinding at(
    String ruleId,
    Severity severity,
    String message,
    String pattern, {
    bool port = false,
  }) => ConstraintFinding(
    ruleId: ruleId,
    severity: severity,
    message: message,
    file: file,
    line: query.line,
    column: query.column,
    port: port ? unescapeGlob(pattern) : null,
    object: pattern,
  );

  String notFound(String pattern) {
    final where = query.command.isEmpty
        ? '`$pattern`'
        : '`$pattern` (`${query.command}`)';
    return 'No ${_noun(query.kind)} in the elaborated design matches $where, '
        'so the constraint applies to nothing there.';
  }

  final out = <ConstraintFinding>[];
  switch (query.kind) {
    case ConstraintObjectKind.port:
      final judged = _judgePorts(query, portNames, matcher);
      if (judged == null) return out;
      for (final pattern in judged) {
        // A name PACKAGE_PIN placed is judged as a pin entry, `-nocase` or
        // not.
        if (query.checkedAsEntries &&
            !query.regexp &&
            !hasGlobWildcard(pattern)) {
          continue;
        }
        if (_literal(query, pattern)) {
          final finding = _literalPort(
            unescapeGlob(pattern),
            byName,
            topModule,
          );
          if (finding != null) {
            final (rule, message) = finding;
            out.add(at(rule, Severity.error, message, pattern, port: true));
          }
          continue;
        }
        out.add(
          at(
            ConstraintRuleIds.objectNotFound,
            Severity.warning,
            notFound(pattern),
            pattern,
          ),
        );
      }
    case ConstraintObjectKind.clock:
      if (query.filter != null || clocks == null) return out;
      for (final pattern in query.patterns) {
        final found = clocks.any(
          (c) => _safeMatch(matcher, pattern, c, query) ?? true,
        );
        if (found) continue;
        out.add(
          at(
            ConstraintRuleIds.unknownClock,
            Severity.note,
            'No clock named `${unescapeGlob(pattern)}` is declared by a '
            'create_clock or create_generated_clock in the constraint files; '
            'a clock a tool derives from an MMCM or PLL output is not one '
            'LintCrux can see.',
            pattern,
          ),
        );
      }
    case ConstraintObjectKind.net ||
        ConstraintObjectKind.cell ||
        ConstraintObjectKind.pin:
      if (design == null) return out;
      final judged = judgeDesignQuery(query, design, matcher: matcher);
      if (judged is! Judged) return out;
      for (final pattern in judged.unmatched) {
        out.add(
          at(
            ConstraintRuleIds.objectNotFound,
            Severity.warning,
            notFound(pattern),
            pattern,
          ),
        );
      }
    case null:
      // A bare name: any kind of object will do.
      for (final pattern in query.patterns) {
        final name = unescapeGlob(pattern);
        final (base, bit) = _splitIndex(name);
        final port = byName[name] ?? byName[base];
        if (port != null && (bit == null || port.hasIndex(bit))) continue;
        if (portNames.keys.any(
          (n) => _safeMatch(matcher, pattern, n, query) ?? true,
        )) {
          continue;
        }
        if (clocks == null ||
            clocks.any((c) => _safeMatch(matcher, pattern, c, query) ?? true)) {
          continue;
        }
        if (design == null || !design.complete) continue;
        var found = false;
        for (final kind in const [
          ConstraintObjectKind.net,
          ConstraintObjectKind.cell,
          ConstraintObjectKind.pin,
        ]) {
          final judged = judgeDesignQuery(
            ObjectQuery(
              command: '',
              kind: kind,
              line: query.line,
              column: query.column,
              patterns: [pattern],
              scope: query.scope,
            ),
            design,
            matcher: matcher,
          );
          if (judged is! Judged || judged.unmatched.isEmpty) {
            found = true;
            break;
          }
        }
        if (found) continue;
        out.add(
          at(
            ConstraintRuleIds.objectNotFound,
            Severity.warning,
            notFound(pattern),
            pattern,
          ),
        );
      }
    case ConstraintObjectKind.design:
      break;
  }
  return out;
}

/// [matcher] on one name, or `null` when the pattern does not compile.
bool? _safeMatch(
  NameMatcher matcher,
  String pattern,
  String name,
  ObjectQuery q,
) {
  try {
    return matcher(
      pattern,
      name,
      hierarchical: q.hierarchical,
      regexp: q.regexp,
      nocase: q.nocase,
    );
  } on FormatException {
    return null;
  }
}

/// The patterns of port query [q] to report: each literal pattern (judged
/// against the ports by [_literalPort]) and each other pattern that matches
/// no port. `null` when the query cannot be judged (a `-filter` on a
/// property LintCrux does not read, a regular expression that does not
/// compile).
List<String>? _judgePorts(
  ObjectQuery q,
  Map<String, String> portNames,
  NameMatcher matcher,
) {
  final filter = q.filter == null
      ? null
      : ObjectFilter.parse(q.filter!, const {'NAME', 'DIRECTION'});
  if (q.filter != null && filter == null) return null;
  bool passes(MapEntry<String, String> port) =>
      filter == null ||
      filter.accepts({'NAME': port.key, 'DIRECTION': port.value});
  if (q.patterns.isEmpty) {
    return portNames.entries.any(passes) ? const <String>[] : const ['*'];
  }
  final out = <String>[];
  for (final pattern in q.patterns) {
    if (_literal(q, pattern) && filter == null) {
      out.add(pattern);
      continue;
    }
    var found = false;
    for (final port in portNames.entries) {
      if (!passes(port)) continue;
      final match = _safeMatch(matcher, pattern, port.key, q);
      if (match == null) return null;
      if (match) {
        found = true;
        break;
      }
    }
    if (!found) out.add(pattern);
  }
  return out;
}

/// The finding for a literal port name, or `null` when the top module has
/// that port, that bit of it, or (a bus named whole) that bus.
(String, String)? _literalPort(
  String name,
  Map<String, ElaboratedPort> byName,
  String topModule,
) {
  final exact = byName[name];
  if (exact != null) return null;
  final (base, bit) = _splitIndex(name);
  final port = byName[base];
  if (port != null && bit != null) {
    if (port.hasIndex(bit)) return null;
    return (
      ConstraintRuleIds.bitOutOfRange,
      port.isBus
          ? '`$name` is out of range: `${port.name}` is declared '
                '${_range(port)}.'
          : '`$name` is out of range: `${port.name}` is a single bit.',
    );
  }
  return (
    ConstraintRuleIds.unknownPort,
    'Port `$name` is not a port of `$topModule`.'
        '${_didYouMean(base, byName.keys)}',
  );
}

(String, int?) _splitIndex(String name) {
  final match = RegExp(r'^(.+)\[(\d+)\]$').firstMatch(name);
  if (match == null) return (name, null);
  return (match.group(1)!, int.tryParse(match.group(2)!));
}

// ---------------------------------------------------------------------------
// I/O delays
// ---------------------------------------------------------------------------

/// Each bit key of [port]: `clk`, or `led[0]`, `led[1]`...
List<String> _bitKeys(ElaboratedPort port) => port.isBus
    ? [for (final index in port.indexes) '${port.name}[$index]']
    : [port.name];

/// The port bit keys [list] names, or `null` when it names something LintCrux
/// cannot resolve to ports (pins, an `-of_objects`, a filter it does not
/// read).
Set<String>? _portBits(
  ObjectList list,
  List<ElaboratedPort> ports,
  NameMatcher matcher,
) {
  Set<String>? bitsOf(ObjectQuery q) {
    if (q.ofObjects != null) return null;
    if (q.command == 'all_inputs') {
      return {
        for (final port in ports)
          if (port.direction != 'output') ..._bitKeys(port),
      };
    }
    if (q.command == 'all_outputs') {
      return {
        for (final port in ports)
          if (port.direction != 'input') ..._bitKeys(port),
      };
    }
    if (q.kind != ConstraintObjectKind.port && q.kind != null) return null;
    final filter = q.filter == null
        ? null
        : ObjectFilter.parse(q.filter!, const {'NAME', 'DIRECTION'});
    if (q.filter != null && filter == null) return null;
    final out = <String>{};
    for (final port in ports) {
      final direction = switch (port.direction) {
        'input' => 'IN',
        'output' => 'OUT',
        _ => 'INOUT',
      };
      for (final key in _bitKeys(port)) {
        if (filter != null &&
            !filter.accepts({'NAME': key, 'DIRECTION': direction})) {
          continue;
        }
        if (q.patterns.isEmpty) {
          if (q.kind == null) continue;
          out.add(key);
          continue;
        }
        for (final pattern in q.patterns) {
          final whole = _safeMatch(matcher, pattern, port.name, q);
          final bit = _safeMatch(matcher, pattern, key, q);
          if (whole == null || bit == null) return null;
          if (whole || bit) {
            out.add(key);
            break;
          }
        }
      }
    }
    return out;
  }

  final out = <String>{};
  for (final q in list.queries) {
    final bits = bitsOf(q);
    if (bits == null) return null;
    out.addAll(bits);
  }
  for (final q in list.removed) {
    final bits = bitsOf(q);
    if (bits == null) return null;
    out.removeAll(bits);
  }
  return out;
}

/// One note naming the ports with no input or output delay, or `null` when
/// every port has one, when no file is SDC or XDC, or when a delay names
/// something LintCrux cannot resolve to ports (then a port reported missing
/// might be covered).
///
/// A port that is a clock's source needs no delay; neither does an input a
/// `set_false_path -from` names, or an output a `set_false_path -to` names.
ConstraintFinding? _ioDelaySummary(
  List<ElaboratedPort> ports,
  List<ParsedConstraintFile> files,
  NameMatcher matcher,
) {
  final tcl = [
    for (final f in files)
      if (f.format.isTcl) f,
  ];
  if (tcl.isEmpty) return null;

  final covered = {
    IoDelayDirection.input: <String>{},
    IoDelayDirection.output: <String>{},
  };
  final unknown = <IoDelayDirection>{};
  final excusedIn = <String>{};
  final excusedOut = <String>{};
  for (final file in tcl) {
    for (final delay in file.result.ioDelays) {
      final bits = _portBits(delay.objects, ports, matcher);
      if (bits == null) {
        unknown.add(delay.direction);
      } else {
        covered[delay.direction]!.addAll(bits);
      }
    }
    for (final clock in file.result.clocks) {
      final sources = clock.sources;
      if (sources == null) continue;
      final bits = _portBits(sources, ports, matcher);
      if (bits != null) excusedIn.addAll(bits);
    }
    for (final exception in file.result.pathExceptions) {
      if (exception.kind != PathExceptionKind.falsePath) continue;
      final from = exception.from;
      if (from != null) excusedIn.addAll(_portBits(from, ports, matcher) ?? {});
      final to = exception.to;
      if (to != null) excusedOut.addAll(_portBits(to, ports, matcher) ?? {});
    }
  }

  List<String> missing(IoDelayDirection direction) {
    if (unknown.contains(direction)) return const <String>[];
    final wanted = direction == IoDelayDirection.input ? 'output' : 'input';
    final excused = direction == IoDelayDirection.input
        ? excusedIn
        : excusedOut;
    return [
      for (final port in ports)
        if (port.direction != wanted &&
            _bitKeys(port).any(
              (k) => !covered[direction]!.contains(k) && !excused.contains(k),
            ))
          port.name,
    ];
  }

  final inputs = missing(IoDelayDirection.input);
  final outputs = missing(IoDelayDirection.output);
  if (inputs.isEmpty && outputs.isEmpty) return null;

  String part(List<String> names, String kind, String command) {
    final shown = names.take(kMaxListedPorts).map((n) => '`$n`').join(', ');
    final more = names.length > kMaxListedPorts
        ? ' and ${names.length - kMaxListedPorts} more'
        : '';
    final verb = names.length == 1 ? 'has' : 'have';
    final noun = names.length == 1 ? 'port' : 'ports';
    return '${names.length} $kind $noun $verb no $command: $shown$more.';
  }

  return ConstraintFinding(
    ruleId: ConstraintRuleIds.missingIoDelay,
    severity: Severity.note,
    message: [
      if (inputs.isNotEmpty) part(inputs, 'input', 'set_input_delay'),
      if (outputs.isNotEmpty) part(outputs, 'output', 'set_output_delay'),
    ].join(' '),
    file: tcl.first.path,
    extra: <String, Object?>{
      if (inputs.isNotEmpty) 'inputs_without_delay': inputs,
      if (outputs.isNotEmpty) 'outputs_without_delay': outputs,
    },
  );
}

// ---------------------------------------------------------------------------
// Combinational loops
// ---------------------------------------------------------------------------

ConstraintFinding _loopFinding(CombinationalLoop loop, String firstFile) {
  final String through;
  if (loop.nets.isEmpty) {
    through =
        'through cells of type ${loop.cellTypes.map((t) => '`$t`').join(', ')}';
  } else {
    final shown = loop.nets
        .take(kMaxListedLoopNets)
        .map((n) => '`$n`')
        .join(', ');
    final more = loop.nets.length > kMaxListedLoopNets
        ? ' and ${loop.nets.length - kMaxListedLoopNets} more'
        : '';
    through = 'through $shown$more';
  }
  return ConstraintFinding(
    ruleId: ConstraintRuleIds.combinationalLoop,
    severity: Severity.warning,
    message:
        'Combinational loop in module `${loop.module}` $through. A timing '
        'tool cannot time a path that feeds itself without a register.',
    file: loop.span == null ? firstFile : null,
    declaration: loop.span,
    extra: <String, Object?>{'module': loop.module, 'loop_nets': loop.nets},
  );
}

String _unconstrainedMessage(
  ElaboratedPort port,
  List<int> missing,
  String where,
) {
  if (!port.isBus) return 'Port `${port.name}` has no pin in $where.';
  if (missing.length == port.width) {
    return 'Port `${port.name}` (${port.width} bits) has no pin in $where.';
  }
  final shown = missing.take(kMaxListedBits).join(', ');
  final more = missing.length > kMaxListedBits
      ? ' and ${missing.length - kMaxListedBits} more'
      : '';
  return 'Bit${missing.length == 1 ? '' : 's'} $shown$more of port '
      '`${port.name}` ${missing.length == 1 ? 'has' : 'have'} no pin in '
      '$where.';
}

String _range(ElaboratedPort port) {
  final (low, high) = port.indexRange;
  return port.upto ? '[$low:$high]' : '[$high:$low]';
}

String _where(_Placement placement, String currentFile, String currentName) {
  final line = 'line ${placement.line}';
  return placement.file == currentFile
      ? '$line of $currentName'
      : '$line of ${p.basename(placement.file)}';
}

class _Placement {
  const _Placement({
    required this.key,
    required this.pin,
    required this.file,
    required this.line,
  });

  final String key;
  final String pin;
  final String file;
  final int line;
}

sealed class _Resolution {
  const _Resolution();
}

final class _Unknown extends _Resolution {
  const _Unknown();
}

final class _OutOfRange extends _Resolution {
  const _OutOfRange(this.port);
  final ElaboratedPort port;
}

final class _Resolved extends _Resolution {
  const _Resolved(this.port, this.key, this.bit);
  final ElaboratedPort port;

  /// How the port bit is written: `led[3]` for a bus, `clk` for a scalar.
  final String key;

  /// The bit index for a bus, `null` for a scalar.
  final int? bit;
}

/// The port named [name] in [entry]; for a `get_ports -nocase` entry, the
/// port that matches it ignoring case.
ElaboratedPort? _lookupPort(
  ConstraintEntry entry,
  String name,
  Map<String, ElaboratedPort> ports,
) {
  final exact = ports[name];
  if (exact != null || !entry.nocase) return exact;
  final lower = name.toLowerCase();
  for (final port in ports.values) {
    if (port.name.toLowerCase() == lower) return port;
  }
  return null;
}

/// Which port bit [entry] names.
///
/// nextpnr treats a one-bit wire as a scalar, so `x[0]` names a one-bit `x`;
/// it names the cells of a bus as `led[3]`, so a bus named with no index
/// matches no cell.
_Resolution _resolve(ConstraintEntry entry, Map<String, ElaboratedPort> ports) {
  ElaboratedPort? lookup(String name) => _lookupPort(entry, name, ports);

  // A port whose own name contains brackets (a Verilog escaped identifier)
  // is the name as written.
  final literal = lookup(entry.written);
  if (literal != null && entry.bit != null) {
    return _Resolved(literal, literal.name, null);
  }
  final port = lookup(entry.port);
  if (port == null) return const _Unknown();
  final bit = entry.bit;
  if (port.isBus) {
    if (bit == null) return const _Unknown();
    if (!port.hasIndex(bit)) return _OutOfRange(port);
    return _Resolved(port, '${port.name}[$bit]', bit);
  }
  if (bit == null || bit == port.offset) {
    return _Resolved(port, port.name, null);
  }
  return _OutOfRange(port);
}

/// A suggestion when exactly one port is within edit distance 2 of [name],
/// ignoring case; empty otherwise.
String _didYouMean(String name, Iterable<String> candidates) {
  final lower = name.toLowerCase();
  String? best;
  var count = 0;
  for (final candidate in candidates) {
    if (_distance(lower, candidate.toLowerCase()) <= 2) {
      best = candidate;
      count++;
    }
  }
  return count == 1 ? ' Did you mean `$best`?' : '';
}

int _distance(String a, String b) {
  if (a == b) return 0;
  var previous = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final current = List<int>.filled(b.length + 1, 0);
    current[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      current[j] = [
        previous[j] + 1,
        current[j - 1] + 1,
        previous[j - 1] + cost,
      ].reduce((x, y) => x < y ? x : y);
    }
    previous = current;
  }
  return previous[b.length];
}
