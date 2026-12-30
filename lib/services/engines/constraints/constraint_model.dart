// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:meta/meta.dart';

/// One port reference in a constraint file.
@immutable
class ConstraintEntry {
  /// Creates an entry.
  const ConstraintEntry({
    required this.port,
    required this.line,
    required this.column,
    this.bit,
    this.pin,
    this.nocase = false,
  });

  /// The port name without any bit index.
  final String port;

  /// Whether [port] was written in a `get_ports -nocase` query, so it names
  /// the port whose name matches it ignoring case.
  final bool nocase;

  /// The bit index written after the name (`led[3]` gives 3), or `null` when
  /// the name carries none.
  final int? bit;

  /// The package pin the line places the port on, or `null` for a line that
  /// names the port without placing it (`IOBUF PORT`, `IO_PORT`).
  final String? pin;

  /// 1-based line of the statement.
  final int line;

  /// 1-based column of the port name.
  final int column;

  /// The name as written, `led[3]` or `clk`.
  String get written => bit == null ? port : '$port[$bit]';

  @override
  String toString() => 'ConstraintEntry($written -> $pin @ $line:$column)';
}

/// A line (or statement) the parser did not recognise.
@immutable
class UnparsedConstraintLine {
  /// Creates a record.
  const UnparsedConstraintLine({
    required this.line,
    required this.column,
    required this.text,
  });

  /// 1-based line where the text starts.
  final int line;

  /// 1-based column where the text starts.
  final int column;

  /// The text, trimmed and cut to a readable length.
  final String text;

  @override
  String toString() => 'UnparsedConstraintLine($line:$column "$text")';
}

// ---------------------------------------------------------------------------
// SDC and XDC: object queries and the constraints that use them.
// ---------------------------------------------------------------------------

/// The kind of design object a query asks for.
enum ConstraintObjectKind {
  /// A top-level port (`get_ports`, `all_inputs`, `all_outputs`).
  port,

  /// A pin of a cell (`get_pins`).
  pin,

  /// A net (`get_nets`).
  net,

  /// A cell: a module instance, a primitive or a register (`get_cells`,
  /// `all_registers`).
  cell,

  /// A clock a constraint declares (`get_clocks`, `all_clocks`).
  clock,

  /// The design itself (`current_design`).
  design,
}

/// One object query as written: `[get_ports {led[*]}]`, `[all_inputs]`, or a
/// bare name standing where a list of objects goes.
@immutable
class ObjectQuery {
  /// Creates a query.
  const ObjectQuery({
    required this.command,
    required this.kind,
    required this.line,
    required this.column,
    this.patterns = const <String>[],
    this.hierarchical = false,
    this.regexp = false,
    this.nocase = false,
    this.quiet = false,
    this.filter,
    this.ofObjects,
    this.scope = '',
    this.checkedAsEntries = false,
    this.includeGeneratedClocks = false,
  });

  /// The command (`get_ports`, `all_inputs`, ...), or the empty string for a
  /// bare name.
  final String command;

  /// What the query asks for, or `null` for a bare name, which Vivado and
  /// the SDC tools look up as any kind of object.
  final ConstraintObjectKind? kind;

  /// The name patterns, each one element of the Tcl list written. Empty for
  /// `all_inputs` and the like, and for a `get_*` given no pattern (every
  /// object of the kind).
  final List<String> patterns;

  /// `-hierarchical`: a pattern matches at any level of the hierarchy.
  final bool hierarchical;

  /// `-regexp`: patterns are regular expressions, not glob patterns.
  final bool regexp;

  /// `-nocase`: patterns match regardless of case.
  final bool nocase;

  /// `-quiet`: the author accepts a query that matches nothing.
  final bool quiet;

  /// The `-filter` expression as written, or `null`.
  final String? filter;

  /// The objects of `-of_objects`, or `null`. A query with it is not
  /// evaluated by name: which pins a net has is not something LintCrux reads.
  final ObjectList? ofObjects;

  /// The hierarchical instance `current_instance` set when the query was
  /// read, `/`-separated, or the empty string for the top.
  final String scope;

  /// Whether the reader turned every literal port name of this query into a
  /// [ConstraintEntry] (an XDC `PACKAGE_PIN`), so the pin checks judge those
  /// names and the object check judges only its wildcard patterns.
  final bool checkedAsEntries;

  /// `-include_generated_clocks` on a `get_clocks`: the query also names
  /// every clock generated from the clocks its patterns match.
  final bool includeGeneratedClocks;

  /// 1-based line of the query command (or the bare name).
  final int line;

  /// 1-based column of the query command (or the bare name).
  final int column;

  /// Whether the query names every object of its kind (`all_inputs`, or a
  /// `get_*` with no pattern and no `-of_objects`).
  bool get matchesAll => patterns.isEmpty && ofObjects == null;

  /// The query as a short text, for messages: `get_ports {led[*]}`.
  String get written {
    final names = patterns.length == 1
        ? patterns.single
        : '{${patterns.join(' ')}}';
    if (command.isEmpty) return names;
    if (patterns.isEmpty) return command;
    return '$command${hierarchical ? ' -hierarchical' : ''} $names';
  }

  @override
  String toString() => 'ObjectQuery($written @ $line:$column)';
}

/// A list of objects as a constraint gives it: the union of [queries], less
/// the objects of [removed] (`remove_from_collection`).
@immutable
class ObjectList {
  /// Creates a list.
  const ObjectList({
    this.queries = const <ObjectQuery>[],
    this.removed = const <ObjectQuery>[],
  });

  /// The queries whose objects make up the list.
  final List<ObjectQuery> queries;

  /// The queries whose objects `remove_from_collection` takes out.
  final List<ObjectQuery> removed;

  /// Every query of the list, [removed] included, and every query nested in
  /// an `-of_objects`.
  Iterable<ObjectQuery> get allQueries sync* {
    for (final q in [...queries, ...removed]) {
      yield q;
      final of = q.ofObjects;
      if (of != null) yield* of.allQueries;
    }
  }

  @override
  String toString() => 'ObjectList($queries - $removed)';
}

/// A position in a constraint file.
@immutable
class ConstraintPosition {
  /// Creates a position.
  const ConstraintPosition(this.line, this.column);

  /// 1-based line.
  final int line;

  /// 1-based column.
  final int column;
}

/// `create_clock`.
@immutable
class ClockDefinition {
  /// Creates a definition.
  const ClockDefinition({
    required this.position,
    this.name,
    this.period,
    this.waveform = const <String>[],
    this.sources,
    this.add = false,
  });

  /// `-name`, or `null` when the clock takes its source's name.
  final String? name;

  /// `-period` as written.
  final String? period;

  /// `-waveform` edges as written.
  final List<String> waveform;

  /// The source objects, or `null` for a virtual clock.
  final ObjectList? sources;

  /// `-add`: another clock on a source that already has one.
  final bool add;

  /// Where the command starts.
  final ConstraintPosition position;

  /// The clock's name: [name], or the first source's name when it is written
  /// as a single name (the name a clock without `-name` takes), or `null`
  /// when neither is known.
  String? get effectiveName => name ?? _firstLiteral(sources);
}

/// `create_generated_clock`.
@immutable
class GeneratedClockDefinition {
  /// Creates a definition.
  const GeneratedClockDefinition({
    required this.position,
    this.name,
    this.source,
    this.masterClock,
    this.divideBy,
    this.multiplyBy,
    this.edges = const <String>[],
    this.invert = false,
    this.combinational = false,
    this.add = false,
    this.targets,
  });

  /// `-name`, or `null` when the clock takes its target's name.
  final String? name;

  /// `-source`: the master clock's pin or port.
  final ObjectList? source;

  /// `-master_clock`.
  final ObjectList? masterClock;

  /// `-divide_by` as written.
  final String? divideBy;

  /// `-multiply_by` as written.
  final String? multiplyBy;

  /// `-edges` as written.
  final List<String> edges;

  /// `-invert`.
  final bool invert;

  /// `-combinational`.
  final bool combinational;

  /// `-add`.
  final bool add;

  /// The objects the clock is defined on.
  final ObjectList? targets;

  /// Where the command starts.
  final ConstraintPosition position;

  /// The clock's name: [name], or the first target's name when it is written
  /// as a single name, or `null` when neither is known.
  String? get effectiveName => name ?? _firstLiteral(targets);
}

/// The name of the first object [list] names, when it is written as a single
/// name; `null` when the first object is found by a wildcard, a regular
/// expression, a filter, `-of_objects` or `-nocase` (spelled unlike the
/// object it finds), so its name cannot be known from the text.
String? _firstLiteral(ObjectList? list) {
  if (list == null) return null;
  for (final q in list.queries) {
    if (q.patterns.isEmpty) return null;
    if (q.regexp || q.nocase || q.filter != null || q.ofObjects != null) {
      return null;
    }
    final pattern = q.patterns.first;
    return hasGlobWildcard(pattern) ? null : unescapeGlob(pattern);
  }
  return null;
}

/// Whether [pattern] has an unescaped `*` or `?`.
bool hasGlobWildcard(String pattern) {
  for (var i = 0; i < pattern.length; i++) {
    final c = pattern[i];
    if (c == r'\') {
      i++;
    } else if (c == '*' || c == '?') {
      return true;
    }
  }
  return false;
}

/// [pattern] with each backslash escape replaced by the character it escapes.
String unescapeGlob(String pattern) {
  if (!pattern.contains(r'\')) return pattern;
  final out = StringBuffer();
  for (var i = 0; i < pattern.length; i++) {
    final c = pattern[i];
    if (c == r'\' && i + 1 < pattern.length) {
      out.write(pattern[++i]);
    } else {
      out.write(c);
    }
  }
  return out.toString();
}

/// How `set_clock_groups` relates its groups.
enum ClockGroupKind {
  /// `-asynchronous`.
  asynchronous,

  /// `-logically_exclusive`.
  logicallyExclusive,

  /// `-physically_exclusive`.
  physicallyExclusive,
}

/// `set_clock_groups`.
@immutable
class ClockGroups {
  /// Creates a record.
  const ClockGroups({
    required this.position,
    required this.kind,
    required this.groups,
    this.name,
  });

  /// The relation, or `null` when the command gave none.
  final ClockGroupKind? kind;

  /// One list per `-group`.
  final List<ObjectList> groups;

  /// `-name`.
  final String? name;

  /// Where the command starts.
  final ConstraintPosition position;
}

/// The timing exception commands that share `-from`/`-to`/`-through`.
enum PathExceptionKind {
  /// `set_false_path`.
  falsePath,

  /// `set_max_delay`.
  maxDelay,

  /// `set_min_delay`.
  minDelay,

  /// `set_multicycle_path`.
  multicyclePath,
}

/// `set_false_path`, `set_max_delay`, `set_min_delay` or
/// `set_multicycle_path`.
@immutable
class PathException {
  /// Creates a record.
  const PathException({
    required this.position,
    required this.kind,
    this.from,
    this.to,
    this.through = const <ObjectList>[],
    this.setup = false,
    this.hold = false,
    this.value,
  });

  /// Which command.
  final PathExceptionKind kind;

  /// `-from` (or `-rise_from`, `-fall_from`).
  final ObjectList? from;

  /// `-to` (or `-rise_to`, `-fall_to`).
  final ObjectList? to;

  /// Each `-through` (or `-rise_through`, `-fall_through`), in order.
  final List<ObjectList> through;

  /// `-setup`.
  final bool setup;

  /// `-hold`.
  final bool hold;

  /// The delay or multiplier as written, `null` for `set_false_path`.
  final String? value;

  /// Where the command starts.
  final ConstraintPosition position;
}

/// Whether an I/O delay is on inputs or outputs.
enum IoDelayDirection {
  /// `set_input_delay`.
  input,

  /// `set_output_delay`.
  output,
}

/// `set_input_delay` or `set_output_delay`.
@immutable
class IoDelay {
  /// Creates a record.
  const IoDelay({
    required this.position,
    required this.direction,
    required this.value,
    required this.objects,
    this.clock,
    this.clockFall = false,
    this.min = false,
    this.max = false,
    this.addDelay = false,
  });

  /// Which command.
  final IoDelayDirection direction;

  /// `-clock`.
  final ObjectList? clock;

  /// `-clock_fall`.
  final bool clockFall;

  /// `-min`.
  final bool min;

  /// `-max`.
  final bool max;

  /// `-add_delay`.
  final bool addDelay;

  /// The delay as written.
  final String value;

  /// The ports (or pins) the delay is on.
  final ObjectList objects;

  /// Where the command starts.
  final ConstraintPosition position;
}

/// `set_case_analysis`.
@immutable
class CaseAnalysis {
  /// Creates a record.
  const CaseAnalysis({
    required this.position,
    required this.value,
    required this.objects,
  });

  /// The constant as written (`0`, `1`, `rising`, ...).
  final String value;

  /// The pins or ports it holds.
  final ObjectList objects;

  /// Where the command starts.
  final ConstraintPosition position;
}

/// One property `set_property` gives (one per `-dict` pair).
@immutable
class PropertyAssignment {
  /// Creates a record.
  const PropertyAssignment({
    required this.position,
    required this.property,
    required this.value,
    required this.objects,
  });

  /// The property name, upper case as Vivado compares it.
  final String property;

  /// The value as written.
  final String value;

  /// The objects it is set on.
  final ObjectList objects;

  /// Where the command starts.
  final ConstraintPosition position;
}

/// What reading one constraint file produced.
@immutable
class ConstraintParseResult {
  /// Creates a result.
  const ConstraintParseResult({
    required this.entries,
    required this.unparsed,
    this.clocks = const <ClockDefinition>[],
    this.generatedClocks = const <GeneratedClockDefinition>[],
    this.clockGroups = const <ClockGroups>[],
    this.pathExceptions = const <PathException>[],
    this.ioDelays = const <IoDelay>[],
    this.caseAnalyses = const <CaseAnalysis>[],
    this.properties = const <PropertyAssignment>[],
    this.queries = const <ObjectQuery>[],
  });

  /// Every port reference, in file order.
  final List<ConstraintEntry> entries;

  /// Everything the reader did not recognise, in file order.
  final List<UnparsedConstraintLine> unparsed;

  /// `create_clock`, in file order (SDC and XDC only, as are the lists
  /// below).
  final List<ClockDefinition> clocks;

  /// `create_generated_clock`, in file order.
  final List<GeneratedClockDefinition> generatedClocks;

  /// `set_clock_groups`, in file order.
  final List<ClockGroups> clockGroups;

  /// `set_false_path`, `set_max_delay`, `set_min_delay` and
  /// `set_multicycle_path`, in file order.
  final List<PathException> pathExceptions;

  /// `set_input_delay` and `set_output_delay`, in file order.
  final List<IoDelay> ioDelays;

  /// `set_case_analysis`, in file order.
  final List<CaseAnalysis> caseAnalyses;

  /// `set_property`, one record per property, in file order.
  final List<PropertyAssignment> properties;

  /// Every object query of every recognised command, nested ones included,
  /// in file order: what the object check judges.
  final List<ObjectQuery> queries;
}
