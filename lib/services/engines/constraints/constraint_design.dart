// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';

// Pure Dart: no Flutter, no dart:io. The design objects an SDC or XDC query
// is judged against, read from the Yosys `write_json` document the engine
// already elaborates (`hierarchy -check -top <top>; proc`, no `flatten`, no
// `opt`), and the name matching the object check decides with.

/// The most object names [ConstraintDesign.fromNetlist] collects. A design
/// with more is not judged by net, cell or pin name ([ConstraintDesign.
/// complete] is false) rather than judged against part of its names.
const int kMaxDesignObjectNames = 4000000;

/// The pins LintCrux accepts on a register cell (`q_reg/C`). A synthesis
/// tool maps an RTL register to a flip-flop or latch primitive whose pin
/// names the netlist before synthesis does not give, so every pin of the
/// common ones is accepted: FDRE, FDSE, FDCE, FDPE and LDCE.
const Set<String> kRegisterPins = <String>{
  'C',
  'CE',
  'D',
  'Q',
  'R',
  'S',
  'CLR',
  'PRE',
  'G',
  'GE',
};

/// Names a synthesis tool gives the cells and nets it adds, which no netlist
/// before synthesis has: input and output buffers (`clk_IBUF`,
/// `clk_IBUF_BUFG_inst`), replicated and split registers (`q_reg_rep`,
/// `q_reg__0`) and inferred logic (`x_i_1`, `sum0_carry`). A name with one of
/// these is accepted rather than reported as missing: LintCrux cannot know
/// whether the tool will make it.
final RegExp kSynthesisGeneratedName = RegExp(
  '_(IBUF|OBUF|OBUFT|IOBUF|IBUFDS|OBUFDS|BUFG|BUFGCE|BUFR|BUFH|inst|carry|'
  r'rep|replica)(?![A-Za-z0-9])|_i_\d|__\d',
);

/// The design objects of one elaborated design, by Vivado's names: hierarchy
/// levels joined by `/`, a bus bit written `name[3]`, a register's cell
/// `<net>_reg` (or `<net>_reg[3]` for a bit of a vector), a pin `cell/pin`.
class ConstraintDesign {
  /// Creates a design from its object names.
  ConstraintDesign({
    required this.ports,
    required this.cells,
    required this.nets,
    required this.pins,
    this.memories = const <String>{},
    this.complete = true,
  });

  /// Reads the objects of [topModule] and everything below it from a decoded
  /// Yosys `write_json` document [doc].
  ///
  /// Returns a design with [complete] false when the document has more than
  /// [limit] names, and `null` when it has no such module.
  static ConstraintDesign? fromNetlist(
    Object? doc,
    String? topModule,
    List<ElaboratedPort> ports, {
    int limit = kMaxDesignObjectNames,
  }) {
    if (doc is! Map<String, Object?>) return null;
    final modules = doc['modules'];
    if (modules is! Map<String, Object?>) return null;
    final top = _topModule(modules, topModule);
    if (top == null) return null;
    final walker = _Walker(modules, limit);
    final complete = walker.walk(top, '', 0);
    return ConstraintDesign(
      ports: ports,
      cells: walker.cells,
      nets: walker.nets,
      pins: walker.pins,
      memories: walker.memories,
      complete: complete,
    );
  }

  /// The top module's ports.
  final List<ElaboratedPort> ports;

  /// Every cell name: module instances, primitives and registers.
  final Set<String> cells;

  /// Every net name, with each bit of a vector also named on its own.
  final Set<String> nets;

  /// Every pin name, `cell/pin`.
  final Set<String> pins;

  /// The cell of each inferred memory, `<mem>_reg` (also in [cells]). A
  /// synthesis tool maps a memory to one RAM (`mem_reg`) or to several pieces
  /// named from it (`mem_reg_0`, `mem_reg_0_15_0_5`), whose pins the netlist
  /// before synthesis does not give: a cell named `<mem>_reg` followed by
  /// `_<digits>` groups, and any pin of one, is accepted.
  final Set<String> memories;

  /// Whether every name was collected. When false, no query is judged by
  /// net, cell or pin name.
  final bool complete;

  /// Every name a port query can match: each port, and each bit of a vector
  /// port (`led[0]`), with the port's direction as Vivado writes it.
  late final Map<String, String> portNames = <String, String>{
    for (final port in ports) ...{
      port.name: _direction(port.direction),
      if (port.isBus)
        for (final index in port.indexes)
          '${port.name}[$index]': _direction(port.direction),
    },
  };

  static String _direction(String yosys) => switch (yosys) {
    'input' => 'IN',
    'output' => 'OUT',
    _ => 'INOUT',
  };
}

Map<String, Object?>? _topModule(
  Map<String, Object?> modules,
  String? topModule,
) {
  if (topModule != null && modules[topModule] is Map<String, Object?>) {
    return modules[topModule]! as Map<String, Object?>;
  }
  for (final candidate in modules.values) {
    if (candidate is! Map<String, Object?>) continue;
    final attributes = candidate['attributes'];
    if (attributes is Map<String, Object?> &&
        _truthy(attributes['top'], binary: true)) {
      return candidate;
    }
  }
  return null;
}

bool _truthy(Object? value, {bool binary = false}) => switch (value) {
  final int v => v != 0,
  final bool b => b,
  final String s => binary ? s.contains('1') : s.isNotEmpty && s != '0',
  _ => false,
};

/// Whether a Yosys object is unnamed in the RTL: its name starts with `$`, or
/// it carries `hide_name`.
bool _hidden(String name, Object? spec) {
  if (name.startsWith(r'$')) return true;
  return spec is Map<String, Object?> && _truthy(spec['hide_name']);
}

/// The RTL name of a Yosys identifier: a leading backslash removed.
String _plain(String name) => name.startsWith(r'\') ? name.substring(1) : name;

/// Cell types whose output holds state: a register (or latch) whose output
/// net becomes a `<net>_reg` cell after synthesis.
bool _isRegisterType(String type) =>
    type.startsWith(r'$dff') ||
    type.startsWith(r'$adff') ||
    type.startsWith(r'$sdff') ||
    type.startsWith(r'$aldff') ||
    type.startsWith(r'$dlatch') ||
    type.startsWith(r'$adlatch') ||
    type == r'$sr' ||
    type == r'$ff' ||
    type.startsWith(r'$_DFF') ||
    type.startsWith(r'$_SDFF') ||
    type.startsWith(r'$_ALDFF') ||
    type.startsWith(r'$_DLATCH') ||
    type.startsWith(r'$_SR_') ||
    type == r'$_FF_';

class _Walker {
  _Walker(this.modules, this.limit);

  final Map<String, Object?> modules;
  final int limit;
  final Set<String> cells = <String>{};
  final Set<String> nets = <String>{};
  final Set<String> pins = <String>{};
  final Set<String> memories = <String>{};

  int get _count => cells.length + nets.length + pins.length;

  static String _join(String prefix, String name) =>
      prefix.isEmpty ? name : '$prefix/$name';

  /// Collects the names of [module] instantiated at [prefix]; `false` once
  /// [limit] is passed.
  bool walk(Map<String, Object?> module, String prefix, int depth) {
    if (depth > 64 || _count > limit) return false;

    final netnames = module['netnames'];
    // Every RTL name a bit carries: `write_json` gives an aliased wire
    // (`assign out = r;`) the same bits as the register it copies, and the
    // synthesis tool may name the register's cell after any of them.
    final bitNames = <Object?, List<String>>{};
    final widths = <String, List<int>>{};
    if (netnames is Map<String, Object?>) {
      for (final MapEntry(key: name, value: spec) in netnames.entries) {
        if (_hidden(name, spec) || spec is! Map<String, Object?>) continue;
        final full = _join(prefix, _plain(name));
        final bits = spec['bits'];
        final width = bits is List ? bits.length : 1;
        final offset = spec['offset'] is int ? spec['offset']! as int : 0;
        final upto = _truthy(spec['upto']);
        final indexes = <int>[
          for (var i = 0; i < width; i++) offset + (upto ? width - 1 - i : i),
        ];
        nets.add(full);
        if (width > 1) {
          for (final index in indexes) {
            nets.add('$full[$index]');
          }
        }
        widths[full] = indexes;
        if (bits is List) {
          for (var i = 0; i < bits.length; i++) {
            (bitNames[bits[i]] ??= <String>[]).add(
              width > 1 ? '$full[${indexes[i]}]' : full,
            );
          }
        }
        if (_count > limit) return false;
      }
    }

    // A memory (`reg [7:0] mem [0:15]`) is no register cell after `proc`:
    // it is an entry under `memories` and `$memrd`/`$memwr` cells naming it
    // by MEMID. Synthesis names the RAM it infers `<mem>_reg`, and its
    // pieces `<mem>_reg_<n>...` (see [ConstraintDesign.memories]).
    final memoryNames = <String>{};
    final memoryMap = module['memories'];
    if (memoryMap is Map<String, Object?>) {
      for (final MapEntry(key: name, value: spec) in memoryMap.entries) {
        if (!_hidden(name, spec)) memoryNames.add(_plain(name));
      }
    }

    final cellMap = module['cells'];
    final registers = <String>{};
    for (final MapEntry(key: name, value: spec)
        in cellMap is Map<String, Object?>
            ? cellMap.entries
            : const <MapEntry<String, Object?>>[]) {
      if (spec is! Map<String, Object?>) continue;
      final type = spec['type'] is String ? spec['type']! as String : '';
      final connections = spec['connections'];
      final definition = modules[type];
      if (definition is Map<String, Object?>) {
        if (_hidden(name, spec)) continue;
        final full = _join(prefix, _plain(name));
        cells.add(full);
        final ports = definition['ports'];
        if (ports is Map<String, Object?>) {
          for (final MapEntry(key: port, value: portSpec) in ports.entries) {
            final pin = '$full/${_plain(port)}';
            pins.add(pin);
            if (portSpec is! Map<String, Object?>) continue;
            final bits = portSpec['bits'];
            if (bits is List && bits.length > 1) {
              // A bus pin is named by the port's own indexes: `input [8:1] d`
              // gives `d[1]` to `d[8]`, as the netnames are.
              final width = bits.length;
              final offset = portSpec['offset'] is int
                  ? portSpec['offset']! as int
                  : 0;
              final upto = _truthy(portSpec['upto']);
              for (var i = 0; i < width; i++) {
                pins.add('$pin[${offset + (upto ? width - 1 - i : i)}]');
              }
            }
          }
        }
        if (!walk(definition, full, depth + 1)) return false;
        continue;
      }
      if (type.startsWith(r'$')) {
        if (_isRegisterType(type) && connections is Map<String, Object?>) {
          final q = connections['Q'];
          if (q is List) {
            for (final bit in q) {
              registers.addAll(bitNames[bit] ?? const <String>[]);
            }
          }
        }
        if (type.startsWith(r'$mem')) {
          final parameters = spec['parameters'];
          final id = parameters is Map<String, Object?>
              ? parameters['MEMID']
              : null;
          if (id is String && !id.startsWith(r'$')) {
            memoryNames.add(_plain(id));
          }
        }
        continue;
      }
      // A cell of a type no module defines: a primitive or black box the
      // design instantiates by name (BUFGMUX, CC_PLL).
      if (_hidden(name, spec)) continue;
      final full = _join(prefix, _plain(name));
      cells.add(full);
      if (connections is Map<String, Object?>) {
        for (final MapEntry(key: port, value: bits) in connections.entries) {
          final pin = '$full/${_plain(port)}';
          pins.add(pin);
          if (bits is List && bits.length > 1) {
            for (var i = 0; i < bits.length; i++) {
              pins.add('$pin[$i]');
            }
          }
        }
      }
    }

    // A register's cell takes its net's name plus `_reg`; a bit of a vector
    // register is `<net>_reg[<index>]`.
    for (final bitName in registers) {
      final open = bitName.lastIndexOf('[');
      final cell = open > 0 && bitName.endsWith(']')
          ? '${bitName.substring(0, open)}_reg${bitName.substring(open)}'
          : '${bitName}_reg';
      cells.add(cell);
      for (final pin in kRegisterPins) {
        pins.add('$cell/$pin');
      }
      if (_count > limit) return false;
    }
    for (final memory in memoryNames) {
      final cell = '${_join(prefix, memory)}_reg';
      cells.add(cell);
      memories.add(cell);
    }
    return _count <= limit;
  }
}

// ---------------------------------------------------------------------------
// Name matching
// ---------------------------------------------------------------------------

/// Decides whether an object [name] matches a query [pattern].
typedef NameMatcher =
    bool Function(
      String pattern,
      String name, {
      required bool hierarchical,
      required bool regexp,
      required bool nocase,
    });

final Map<String, RegExp> _compiled = <String, RegExp>{};

/// Whether [name] matches [pattern] as `get_ports`, `get_cells`,
/// `get_nets` and `get_pins` match.
///
/// A glob pattern's `*` and `?` match any characters but the hierarchy
/// separator `/`; a backslash makes the next character literal; brackets are
/// literal (a bus bit, `led[0]`). With [hierarchical] the pattern matches
/// the full name or any part of it that starts after a `/`, and `*` also
/// matches `/`: a name found at any level is never reported missing. With
/// [regexp] the pattern is a regular expression over the same names. With
/// [nocase] case is ignored. Throws [FormatException] for a regular
/// expression that does not compile.
bool matchObjectName(
  String pattern,
  String name, {
  required bool hierarchical,
  required bool regexp,
  required bool nocase,
}) {
  final key =
      '${hierarchical ? 'h' : '-'}${regexp ? 'r' : '-'}'
      '${nocase ? 'i' : '-'}$pattern';
  final re = _compiled[key] ??= RegExp(
    regexp ? '^(?:$pattern)\$' : _globToRegExp(pattern, hierarchical),
    caseSensitive: !nocase,
  );
  if (_compiled.length > 4096) _compiled.clear();
  if (re.hasMatch(name)) return true;
  if (!hierarchical) return false;
  for (var i = name.indexOf('/'); i >= 0; i = name.indexOf('/', i + 1)) {
    if (re.hasMatch(name.substring(i + 1))) return true;
  }
  return false;
}

String _globToRegExp(String pattern, bool hierarchical) {
  final out = StringBuffer('^');
  for (var i = 0; i < pattern.length; i++) {
    final c = pattern[i];
    if (c == r'\' && i + 1 < pattern.length) {
      out.write(RegExp.escape(pattern[++i]));
    } else if (c == '*') {
      out.write(hierarchical ? '.*' : '[^/]*');
    } else if (c == '?') {
      out.write(hierarchical ? '.' : '[^/]');
    } else {
      out.write(RegExp.escape(c));
    }
  }
  out.write(r'$');
  return out.toString();
}

/// A memory cell's name with the pieces a synthesis tool splits it into
/// (`mem_reg_0`, `mem_reg_0_15_0_5`) and the cells inside a piece
/// (`mem_reg_0_15_0_5/RAMA`): group 1 is the `<mem>_reg` part.
final RegExp _memoryPieceName = RegExp(r'^(.*_reg)(?:_\d+)*(?:/.+)?$');

/// A pin of a memory cell, a piece of one or a cell inside a piece
/// (`mem_reg/CLKARDCLK`, `mem_reg_0_15_0_5/RAMA/CLK`): group 1 is the
/// `<mem>_reg` part.
final RegExp _memoryPinName = RegExp(r'^(.*_reg)(?:_\d+)*/.+$');

/// The result of judging one query by name.
sealed class QueryJudgement {
  const QueryJudgement();
}

/// The query cannot be judged by name: an `-of_objects`, a `-filter` on a
/// property LintCrux does not read, a design too large to collect, a regular
/// expression that does not compile.
final class NotJudged extends QueryJudgement {
  /// Creates the judgement.
  const NotJudged();
}

/// The patterns of the query that match nothing (empty when every one
/// matches something).
final class Judged extends QueryJudgement {
  /// Creates the judgement.
  const Judged(this.unmatched);

  /// Each pattern that matches no object, as written. A query with a
  /// `-filter` and no pattern that matches nothing gives `*`.
  final List<String> unmatched;
}

/// Judges the net, cell or pin query [query] against [design].
///
/// A query of another kind is not judged here ([NotJudged]): ports and clocks
/// have their own checks.
QueryJudgement judgeDesignQuery(
  ObjectQuery query,
  ConstraintDesign design, {
  NameMatcher matcher = matchObjectName,
}) {
  final kind = query.kind;
  if (kind != ConstraintObjectKind.net &&
      kind != ConstraintObjectKind.cell &&
      kind != ConstraintObjectKind.pin) {
    return const NotJudged();
  }
  if (!design.complete || query.ofObjects != null) return const NotJudged();
  if (query.patterns.isEmpty && query.filter == null) {
    return const Judged(<String>[]);
  }
  final filter = query.filter == null
      ? null
      : ObjectFilter.parse(query.filter!, const {'NAME'});
  if (query.filter != null && filter == null) return const NotJudged();
  final names = switch (kind!) {
    ConstraintObjectKind.net => design.nets,
    ConstraintObjectKind.cell => design.cells,
    _ => design.pins,
  };
  final scope = query.scope.isEmpty ? '' : '${query.scope}/';
  Iterable<String> candidates([Iterable<String>? among]) sync* {
    for (final full in among ?? names) {
      if (scope.isEmpty) {
        if (filter == null || filter.accepts({'NAME': full})) yield full;
      } else if (full.startsWith(scope)) {
        if (filter == null || filter.accepts({'NAME': full})) {
          yield full.substring(scope.length);
        }
      }
    }
  }

  bool matches(String pattern, String name) => matcher(
    pattern,
    name,
    hierarchical: query.hierarchical,
    regexp: query.regexp,
    nocase: query.nocase,
  );

  // A piece of an inferred memory (`mem_reg_0_15_0_5`, a cell inside one,
  // `mem_reg_0_15_0_5/RAMA`) or a pin of one (`mem_reg/CLKARDCLK`), judged
  // by the memory's `<mem>_reg` cell.
  bool memoryPiece(String pattern) {
    if (query.regexp ||
        design.memories.isEmpty ||
        kind == ConstraintObjectKind.net) {
      return false;
    }
    final isPin = kind == ConstraintObjectKind.pin;
    final base = (isPin ? _memoryPinName : _memoryPieceName)
        .firstMatch(pattern)
        ?.group(1);
    final slash = pattern.lastIndexOf('/');
    final cellPart = !isPin
        ? pattern
        : slash > 0
        ? pattern.substring(0, slash)
        : null;
    return candidates(design.memories).any(
      (name) =>
          (base != null && matches(base, name)) ||
          (cellPart != null &&
              (matches(cellPart, name) ||
                  // A wildcard over the pieces, `mem_reg_*`.
                  matches(cellPart, '${name}_0'))),
    );
  }

  try {
    if (query.patterns.isEmpty) {
      return Judged(candidates().isEmpty ? const <String>['*'] : <String>[]);
    }
    final unmatched = <String>[];
    for (final pattern in query.patterns) {
      if (!query.regexp && kSynthesisGeneratedName.hasMatch(pattern)) continue;
      final found =
          candidates().any((name) => matches(pattern, name)) ||
          memoryPiece(pattern);
      if (!found) unmatched.add(pattern);
    }
    return Judged(unmatched);
  } on FormatException {
    return const NotJudged();
  }
}

// ---------------------------------------------------------------------------
// -filter
// ---------------------------------------------------------------------------

/// A parsed `-filter` expression over the properties LintCrux knows.
///
/// The grammar is the one Vivado documents for `-filter`: comparisons
/// `PROP == value`, `!=`, `=~` (glob) and `!~`, joined by `&&` and `||`,
/// negated by `!`, grouped by parentheses. A property outside the allowed set,
/// a bare boolean property (`IS_SEQUENTIAL`) or anything that does not parse
/// gives no filter: the query is then not judged.
class ObjectFilter {
  ObjectFilter._(this._root);

  final _Expr _root;

  /// Parses [text], allowing only [properties]; `null` when it cannot.
  static ObjectFilter? parse(String text, Set<String> properties) {
    try {
      final parser = _FilterParser(_tokens(text), properties);
      final root = parser.or();
      if (!parser.done) return null;
      return ObjectFilter._(root);
    } on FormatException {
      return null;
    }
  }

  /// Whether an object with [values] passes.
  bool accepts(Map<String, String> values) => _root.eval(values);
}

sealed class _Expr {
  const _Expr();
  bool eval(Map<String, String> values);
}

final class _Not extends _Expr {
  const _Not(this.inner);
  final _Expr inner;
  @override
  bool eval(Map<String, String> values) => !inner.eval(values);
}

final class _And extends _Expr {
  const _And(this.a, this.b);
  final _Expr a;
  final _Expr b;
  @override
  bool eval(Map<String, String> values) => a.eval(values) && b.eval(values);
}

final class _Or extends _Expr {
  const _Or(this.a, this.b);
  final _Expr a;
  final _Expr b;
  @override
  bool eval(Map<String, String> values) => a.eval(values) || b.eval(values);
}

final class _Compare extends _Expr {
  const _Compare(this.property, this.op, this.value);
  final String property;
  final String op;
  final String value;
  @override
  bool eval(Map<String, String> values) {
    final actual = values[property] ?? '';
    // DIRECTION's values are compared without case, as Vivado does.
    final ignoreCase = property == 'DIRECTION';
    final a = ignoreCase ? actual.toUpperCase() : actual;
    final v = ignoreCase ? value.toUpperCase() : value;
    return switch (op) {
      '==' => a == v,
      '!=' => a != v,
      '=~' => _glob(v).hasMatch(a),
      _ => !_glob(v).hasMatch(a),
    };
  }

  static RegExp _glob(String pattern) => RegExp(_globToRegExp(pattern, true));
}

List<String> _tokens(String text) {
  final out = <String>[];
  var i = 0;
  while (i < text.length) {
    final c = text[i];
    if (c == ' ' || c == '\t' || c == '\n') {
      i++;
      continue;
    }
    final two = i + 1 < text.length ? text.substring(i, i + 2) : c;
    if (const {'==', '!=', '=~', '!~', '&&', '||'}.contains(two)) {
      out.add(two);
      i += 2;
      continue;
    }
    if (c == '(' || c == ')' || c == '!') {
      out.add(c);
      i++;
      continue;
    }
    if (c == '"') {
      final close = text.indexOf('"', i + 1);
      if (close < 0) throw const FormatException('unterminated quote');
      out.add('"${text.substring(i + 1, close)}');
      i = close + 1;
      continue;
    }
    final start = i;
    while (i < text.length &&
        !const {' ', '\t', '\n', '(', ')', '"'}.contains(text[i]) &&
        !(i + 1 < text.length &&
            const {
              '==',
              '!=',
              '=~',
              '!~',
              '&&',
              '||',
            }.contains(text.substring(i, i + 2)))) {
      i++;
    }
    out.add(text.substring(start, i));
  }
  return out;
}

class _FilterParser {
  _FilterParser(this.tokens, this.properties);
  final List<String> tokens;
  final Set<String> properties;
  int i = 0;

  bool get done => i >= tokens.length;

  String _next() {
    if (done) throw const FormatException('unexpected end');
    return tokens[i++];
  }

  _Expr or() {
    var left = and();
    while (!done && tokens[i] == '||') {
      i++;
      left = _Or(left, and());
    }
    return left;
  }

  _Expr and() {
    var left = unary();
    while (!done && tokens[i] == '&&') {
      i++;
      left = _And(left, unary());
    }
    return left;
  }

  _Expr unary() {
    final t = _next();
    if (t == '!') return _Not(unary());
    if (t == '(') {
      final inner = or();
      if (_next() != ')') throw const FormatException('expected )');
      return inner;
    }
    final property = t.toUpperCase();
    if (!properties.contains(property)) {
      throw const FormatException('property not read');
    }
    final op = _next();
    if (!const {'==', '!=', '=~', '!~'}.contains(op)) {
      throw const FormatException('expected a comparison');
    }
    final raw = _next();
    final value = raw.startsWith('"') ? raw.substring(1) : raw;
    return _Compare(property, op, value);
  }
}

// ---------------------------------------------------------------------------
// Combinational loops
// ---------------------------------------------------------------------------

/// One combinational loop in one module.
class CombinationalLoop {
  /// Creates a record.
  const CombinationalLoop({
    required this.module,
    required this.nets,
    required this.cellTypes,
    this.span,
  });

  /// The module, as the RTL names it.
  final String module;

  /// The named nets on the loop, in the module's netname order; a bit of a
  /// vector is written `name[3]`.
  final List<String> nets;

  /// The type of each cell on the loop (`$and`, `$not`), for a loop through
  /// unnamed nets only.
  final List<String> cellTypes;

  /// Where the first cell of the loop is in the RTL, or `null`.
  final CdcSourceSpan? span;
}

/// The most loops [findCombinationalLoops] returns.
const int kMaxReportedLoops = 100;

/// Combinational cell types and how their outputs depend on their inputs.
enum _Edges { bitwise, prefix, all }

_Edges? _edgesOf(String type) {
  switch (type) {
    case r'$not' ||
        r'$pos' ||
        r'$and' ||
        r'$or' ||
        r'$xor' ||
        r'$xnor' ||
        r'$bweqx' ||
        r'$bwmux' ||
        r'$mux' ||
        r'$pmux':
      return _Edges.bitwise;
    case r'$add' || r'$sub' || r'$neg':
      return _Edges.prefix;
    case r'$reduce_and' ||
        r'$reduce_or' ||
        r'$reduce_xor' ||
        r'$reduce_xnor' ||
        r'$reduce_bool' ||
        r'$logic_not' ||
        r'$logic_and' ||
        r'$logic_or' ||
        r'$shl' ||
        r'$shr' ||
        r'$sshl' ||
        r'$sshr' ||
        r'$shift' ||
        r'$shiftx' ||
        r'$lt' ||
        r'$le' ||
        r'$eq' ||
        r'$ne' ||
        r'$eqx' ||
        r'$nex' ||
        r'$ge' ||
        r'$gt' ||
        r'$mul' ||
        r'$div' ||
        r'$mod' ||
        r'$divfloor' ||
        r'$modfloor' ||
        r'$pow' ||
        r'$bmux' ||
        r'$demux' ||
        r'$lut' ||
        r'$sop' ||
        r'$tribuf' ||
        r'$alu' ||
        r'$lcu' ||
        r'$macc' ||
        r'$fa' ||
        r'$_BUF_' ||
        r'$_NOT_' ||
        r'$_AND_' ||
        r'$_NAND_' ||
        r'$_OR_' ||
        r'$_NOR_' ||
        r'$_XOR_' ||
        r'$_XNOR_' ||
        r'$_ANDNOT_' ||
        r'$_ORNOT_' ||
        r'$_MUX_' ||
        r'$_NMUX_' ||
        r'$_AOI3_' ||
        r'$_OAI3_' ||
        r'$_AOI4_' ||
        r'$_OAI4_' ||
        r'$_TBUF_':
      return _Edges.all;
    default:
      // Registers, latches, memories and everything else break a path.
      return null;
  }
}

/// The combinational loops of every module in a decoded Yosys `write_json`
/// document [doc] (after `proc`), at most [kMaxReportedLoops].
///
/// The graph is over net bits. A cell LintCrux knows to be combinational
/// joins each input bit to the output bits that depend on it: bit for bit for
/// the bitwise cells and multiplexers (a select joins every output bit), from
/// each bit to it and every higher bit for adders and subtractors, every
/// input to every output otherwise. Registers, latches, memories, cells of
/// any other type and instances of other modules join nothing, so a loop
/// through a module boundary is not found and a loop is never reported
/// through a register. A loop is a strongly connected set of more than one
/// bit, or a bit that drives itself.
List<CombinationalLoop> findCombinationalLoops(Object? doc) {
  if (doc is! Map<String, Object?>) return const <CombinationalLoop>[];
  final modules = doc['modules'];
  if (modules is! Map<String, Object?>) return const <CombinationalLoop>[];
  final out = <CombinationalLoop>[];
  for (final MapEntry(key: name, value: module) in modules.entries) {
    if (module is! Map<String, Object?>) continue;
    final attributes = module['attributes'];
    if (attributes is Map<String, Object?> && _truthy(attributes['blackbox'])) {
      continue;
    }
    _loopsIn(_plain(name), module, out);
    if (out.length >= kMaxReportedLoops) {
      return out.sublist(0, kMaxReportedLoops);
    }
  }
  return out;
}

void _loopsIn(
  String moduleName,
  Map<String, Object?> module,
  List<CombinationalLoop> out,
) {
  final cells = module['cells'];
  if (cells is! Map<String, Object?>) return;
  final edges = <int, Set<int>>{};
  final cellOf = <(int, int), (String, String?)>{};

  void edge(Object? from, Object? to, String type, String? src) {
    if (from is! int || to is! int) return;
    (edges[from] ??= <int>{}).add(to);
    cellOf.putIfAbsent((from, to), () => (type, src));
  }

  for (final spec in cells.values) {
    if (spec is! Map<String, Object?>) continue;
    final type = spec['type'] is String ? spec['type']! as String : '';
    final kind = _edgesOf(type);
    if (kind == null) continue;
    final connections = spec['connections'];
    final directions = spec['port_directions'];
    if (connections is! Map<String, Object?> ||
        directions is! Map<String, Object?>) {
      continue;
    }
    final attributes = spec['attributes'];
    final src =
        attributes is Map<String, Object?> && attributes['src'] is String
        ? attributes['src']! as String
        : null;
    final outputs = <List<Object?>>[];
    final inputs = <String, List<Object?>>{};
    for (final MapEntry(key: port, value: bits) in connections.entries) {
      if (bits is! List) continue;
      if (directions[port] == 'output') {
        outputs.add(bits);
      } else if (directions[port] == 'input') {
        inputs[port] = bits;
      }
    }
    for (final y in outputs) {
      for (final MapEntry(key: port, value: a) in inputs.entries) {
        final wholeSelect = port == 'S' && type != r'$bwmux';
        for (var j = 0; j < a.length; j++) {
          for (var k = 0; k < y.length; k++) {
            final joins = switch (kind) {
              _Edges.all => true,
              _Edges.prefix => j <= k,
              _Edges.bitwise =>
                wholeSelect ||
                    (type == r'$pmux' && port == 'B'
                        ? j % y.length == k
                        : j == k || (j == a.length - 1 && k >= a.length)),
            };
            if (joins) edge(a[j], y[k], type, src);
          }
        }
      }
    }
  }
  if (edges.isEmpty) return;

  for (final component in _stronglyConnected(edges)) {
    final members = component.toSet();
    final selfLoop =
        component.length == 1 &&
        (edges[component.single]?.contains(component.single) ?? false);
    if (component.length < 2 && !selfLoop) continue;

    final nets = <String>[];
    final netnames = module['netnames'];
    if (netnames is Map<String, Object?>) {
      for (final MapEntry(key: name, value: spec) in netnames.entries) {
        if (_hidden(name, spec) || spec is! Map<String, Object?>) continue;
        final bits = spec['bits'];
        if (bits is! List) continue;
        final offset = spec['offset'] is int ? spec['offset']! as int : 0;
        final upto = _truthy(spec['upto']);
        for (var i = 0; i < bits.length; i++) {
          if (!members.contains(bits[i])) continue;
          final index = offset + (upto ? bits.length - 1 - i : i);
          nets.add(bits.length > 1 ? '${_plain(name)}[$index]' : _plain(name));
        }
      }
    }
    final types = <String>[];
    CdcSourceSpan? first;
    for (final MapEntry(key: (from, to), value: (type, src))
        in cellOf.entries) {
      if (!members.contains(from) || !members.contains(to)) continue;
      types.add(type);
      final span = CdcSourceSpan.parse(src);
      if (span != null &&
          (first == null ||
              span.file.compareTo(first.file) < 0 ||
              (span.file == first.file && span.line < first.line))) {
        first = span;
      }
    }
    out.add(
      CombinationalLoop(
        module: moduleName,
        nets: nets,
        cellTypes: types.toSet().toList()..sort(),
        span: first,
      ),
    );
    if (out.length >= kMaxReportedLoops) return;
  }
}

/// Tarjan's algorithm, iterative so a long chain cannot overflow the stack.
List<List<int>> _stronglyConnected(Map<int, Set<int>> edges) {
  final index = <int, int>{};
  final low = <int, int>{};
  final onStack = <int>{};
  final stack = <int>[];
  final out = <List<int>>[];
  var counter = 0;

  final nodes = <int>{...edges.keys, for (final s in edges.values) ...s};
  for (final root in nodes) {
    if (index.containsKey(root)) continue;
    final work = <(int, Iterator<int>)>[];
    index[root] = low[root] = counter++;
    stack.add(root);
    onStack.add(root);
    work.add((root, (edges[root] ?? const <int>{}).iterator));
    while (work.isNotEmpty) {
      final (node, it) = work.last;
      if (it.moveNext()) {
        final next = it.current;
        if (!index.containsKey(next)) {
          index[next] = low[next] = counter++;
          stack.add(next);
          onStack.add(next);
          work.add((next, (edges[next] ?? const <int>{}).iterator));
        } else if (onStack.contains(next)) {
          low[node] = low[node]! < index[next]! ? low[node]! : index[next]!;
        }
        continue;
      }
      work.removeLast();
      if (work.isNotEmpty) {
        final parent = work.last.$1;
        low[parent] = low[parent]! < low[node]! ? low[parent]! : low[node]!;
      }
      if (low[node] == index[node]) {
        final component = <int>[];
        int member;
        do {
          member = stack.removeLast();
          onStack.remove(member);
          component.add(member);
        } while (member != node);
        out.add(component);
      }
    }
  }
  return out;
}
