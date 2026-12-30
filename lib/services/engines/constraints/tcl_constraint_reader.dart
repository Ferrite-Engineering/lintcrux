// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';

// Pure Dart: no Flutter, no dart:io. The headless binary imports this.
//
// A reader for the subset of Tcl that SDC and XDC files are written in. It
// parses Tcl as Tcl does (the twelve rules of Tcl(n): words, braces, double
// quotes, command and variable substitution, backslash sequences, comments
// at the start of a command, backslash-newline continuation) and evaluates
// only the commands a constraint file uses:
//
// - create_clock, create_generated_clock, set_clock_groups, set_false_path,
//   set_max_delay, set_min_delay, set_multicycle_path, set_input_delay,
//   set_output_delay, set_case_analysis, set_property;
// - the queries get_ports, get_pins, get_nets, get_cells, get_clocks,
//   all_inputs, all_outputs, all_clocks, all_registers, current_design and
//   remove_from_collection;
// - set (variables), set_units, current_design and current_instance.
//
// Anything else, a command or an option the reader does not know, a
// variable never set, or a statement Tcl itself would reject, makes the
// whole statement an [UnparsedConstraintLine]: it is reported, never dropped
// and never half read.

/// The longest statement the reader holds while waiting for its end (an open
/// brace, bracket or quote, or a trailing backslash, carries a statement onto
/// the next line).
const int kMaxTclStatementLength = 1024 * 1024;

/// The deepest nesting of brackets the reader follows.
const int kMaxTclNesting = 32;

/// A reader fed one line at a time.
abstract interface class ConstraintLineReader {
  /// Reads line [number] (1-based), [raw] without its terminator.
  void line(String raw, int number);

  /// Records that line [number] was too long to read.
  void tooLong(int number);

  /// What the file produced.
  ConstraintParseResult finish();
}

/// Reads an SDC or XDC file.
class TclConstraintReader implements ConstraintLineReader {
  /// Creates a reader for [format] (SDC or XDC).
  TclConstraintReader(this.format) : assert(format.isTcl, 'SDC or XDC only');

  /// The format being read.
  final ConstraintFormat format;

  final List<ConstraintEntry> _entries = <ConstraintEntry>[];
  final List<UnparsedConstraintLine> _unparsed = <UnparsedConstraintLine>[];
  final List<ClockDefinition> _clocks = <ClockDefinition>[];
  final List<GeneratedClockDefinition> _generated =
      <GeneratedClockDefinition>[];
  final List<ClockGroups> _groups = <ClockGroups>[];
  final List<PathException> _exceptions = <PathException>[];
  final List<IoDelay> _ioDelays = <IoDelay>[];
  final List<CaseAnalysis> _cases = <CaseAnalysis>[];
  final List<PropertyAssignment> _properties = <PropertyAssignment>[];
  final List<ObjectQuery> _queries = <ObjectQuery>[];

  final Map<String, _Value> _variables = <String, _Value>{};
  String _scope = '';

  final StringBuffer _pending = StringBuffer();
  int _pendingLine = 0;

  @override
  void line(String raw, int number) {
    if (_pending.isEmpty) _pendingLine = number;
    _pending
      ..write(raw)
      ..write('\n');
    if (_pending.length > kMaxTclStatementLength) {
      _addUnparsed(
        _pendingLine,
        1,
        'statement longer than $kMaxTclStatementLength characters',
      );
      _pending.clear();
      return;
    }
    // A line ending in an odd run of backslashes continues on the next.
    var trailing = 0;
    for (var i = raw.length - 1; i >= 0 && raw[i] == r'\'; i--) {
      trailing++;
    }
    if (trailing.isOdd) return;
    final text = _pending.toString();
    final parsed = _TclParser(text, _pendingLine).parse();
    switch (parsed) {
      case _Incomplete():
        return;
      case _SyntaxError(:final message):
        _unparsedBecause(_pendingLine, 1, text, message);
      case _Parsed(:final commands):
        commands.forEach(_run);
    }
    _pending.clear();
  }

  @override
  void tooLong(int number) {
    if (_pending.isNotEmpty) {
      _unparsedBecause(
        _pendingLine,
        1,
        _pending.toString(),
        'cut short by line $number',
      );
      _pending.clear();
    }
    _addUnparsed(
      number,
      1,
      'line longer than $kMaxTclStatementLength characters',
    );
  }

  @override
  ConstraintParseResult finish() {
    if (_pending.toString().trim().isNotEmpty) {
      _unparsedBecause(
        _pendingLine,
        1,
        _pending.toString(),
        'unterminated: an open brace, bracket or quote, or a trailing '
        'backslash',
      );
      _pending.clear();
    }
    return ConstraintParseResult(
      entries: List<ConstraintEntry>.unmodifiable(_entries),
      unparsed: List<UnparsedConstraintLine>.unmodifiable(_unparsed),
      clocks: List<ClockDefinition>.unmodifiable(_clocks),
      generatedClocks: List<GeneratedClockDefinition>.unmodifiable(
        _generated,
      ),
      clockGroups: List<ClockGroups>.unmodifiable(_groups),
      pathExceptions: List<PathException>.unmodifiable(_exceptions),
      ioDelays: List<IoDelay>.unmodifiable(_ioDelays),
      caseAnalyses: List<CaseAnalysis>.unmodifiable(_cases),
      properties: List<PropertyAssignment>.unmodifiable(_properties),
      queries: List<ObjectQuery>.unmodifiable(_queries),
    );
  }

  /// Records [source] as unread for [reason]. The reason is kept whole; the
  /// statement is cut to leave it room.
  void _unparsedBecause(int line, int column, String source, String reason) {
    final text = _oneLine(source).trim();
    final shown = text.length > 60 ? '${text.substring(0, 57)}...' : text;
    _unparsed.add(
      UnparsedConstraintLine(
        line: line,
        column: column,
        text: '$shown ($reason)',
      ),
    );
  }

  void _addUnparsed(int line, int column, String text) {
    final trimmed = text.trim();
    _unparsed.add(
      UnparsedConstraintLine(
        line: line,
        column: column,
        text: trimmed.length > 80 ? '${trimmed.substring(0, 77)}...' : trimmed,
      ),
    );
  }

  /// Runs one top-level command. Everything it produces is staged and kept
  /// only when the whole command was understood.
  void _run(_Command command) {
    if (command.words.isEmpty) return;
    final stage = _Stage();
    final scopeBefore = _scope;
    try {
      _evaluate(command, stage);
    } on _Unsupported catch (e) {
      _scope = scopeBefore;
      _unparsedBecause(command.line, command.column, command.source, e.reason);
      return;
    }
    _entries.addAll(stage.entries);
    _clocks.addAll(stage.clocks);
    _generated.addAll(stage.generated);
    _groups.addAll(stage.groups);
    _exceptions.addAll(stage.exceptions);
    _ioDelays.addAll(stage.ioDelays);
    _cases.addAll(stage.cases);
    _properties.addAll(stage.properties);
    _queries.addAll(stage.queries);
    _variables.addAll(stage.variables);
  }

  void _evaluate(_Command command, _Stage stage) {
    final name = _word(command.words.first, stage);
    if (name is! _Str) {
      throw const _Unsupported('the command name is not a plain word');
    }
    final at = ConstraintPosition(command.line, command.column);
    final args = command.words.sublist(1);
    switch (name.text) {
      case 'create_clock':
        _createClock(args, at, stage);
      case 'create_generated_clock':
        _createGeneratedClock(args, at, stage);
      case 'set_clock_groups':
        _setClockGroups(args, at, stage);
      case 'set_false_path':
        _pathException(PathExceptionKind.falsePath, args, at, stage);
      case 'set_max_delay':
        _pathException(PathExceptionKind.maxDelay, args, at, stage);
      case 'set_min_delay':
        _pathException(PathExceptionKind.minDelay, args, at, stage);
      case 'set_multicycle_path':
        _pathException(PathExceptionKind.multicyclePath, args, at, stage);
      case 'set_input_delay':
        _ioDelay(IoDelayDirection.input, args, at, stage);
      case 'set_output_delay':
        _ioDelay(IoDelayDirection.output, args, at, stage);
      case 'set_case_analysis':
        _setCaseAnalysis(args, at, stage);
      case 'set_property':
        _setProperty(args, at, stage);
      case 'set':
        _set(args, stage);
      case 'set_units':
        // Units change how numbers read, not which objects are named.
        _parseArgs('set_units', args, stage, _anyOptionWithValue);
      case 'current_design':
        _currentDesign(args, stage);
      case 'current_instance':
        _currentInstance(args, stage);
      default:
        throw _Unsupported('`${name.text}` is not a command the reader knows');
    }
  }

  // -------------------------------------------------------------------------
  // Commands
  // -------------------------------------------------------------------------

  void _createClock(
    List<_Word> words,
    ConstraintPosition at,
    _Stage stage,
  ) {
    final a = _parseArgs('create_clock', words, stage, const {
      '-period': true,
      '-name': true,
      '-waveform': true,
      '-add': false,
      '-comment': true,
      '-quiet': false,
      '-verbose': false,
    });
    if (a.positional.length > 1) {
      throw const _Unsupported('create_clock takes one list of sources');
    }
    stage.clocks.add(
      ClockDefinition(
        position: at,
        name: a.text('-name'),
        period: a.text('-period'),
        waveform: a.has('-waveform')
            ? splitTclList(a.text('-waveform')!)
            : const <String>[],
        sources: a.positional.isEmpty
            ? null
            : _objects(a.positional.single, null, stage),
        add: a.has('-add'),
      ),
    );
  }

  void _createGeneratedClock(
    List<_Word> words,
    ConstraintPosition at,
    _Stage stage,
  ) {
    final a = _parseArgs('create_generated_clock', words, stage, const {
      '-name': true,
      '-source': true,
      '-master_clock': true,
      '-divide_by': true,
      '-multiply_by': true,
      '-edges': true,
      '-edge_shift': true,
      '-duty_cycle': true,
      '-invert': false,
      '-combinational': false,
      '-add': false,
      '-comment': true,
      '-quiet': false,
      '-verbose': false,
    });
    if (a.positional.length > 1) {
      throw const _Unsupported(
        'create_generated_clock takes one list of targets',
      );
    }
    stage.generated.add(
      GeneratedClockDefinition(
        position: at,
        name: a.text('-name'),
        source: a.has('-source')
            ? _objects(a.value('-source')!, null, stage)
            : null,
        masterClock: a.has('-master_clock')
            ? _objects(
                a.value('-master_clock')!,
                ConstraintObjectKind.clock,
                stage,
              )
            : null,
        divideBy: a.text('-divide_by'),
        multiplyBy: a.text('-multiply_by'),
        edges: a.has('-edges')
            ? splitTclList(a.text('-edges')!)
            : const <String>[],
        invert: a.has('-invert'),
        combinational: a.has('-combinational'),
        add: a.has('-add'),
        targets: a.positional.isEmpty
            ? null
            : _objects(a.positional.single, null, stage),
      ),
    );
  }

  void _setClockGroups(
    List<_Word> words,
    ConstraintPosition at,
    _Stage stage,
  ) {
    final a = _parseArgs('set_clock_groups', words, stage, const {
      '-name': true,
      '-asynchronous': false,
      '-logically_exclusive': false,
      '-physically_exclusive': false,
      '-group': true,
      '-allow_paths': false,
      '-comment': true,
      '-quiet': false,
      '-verbose': false,
    });
    if (a.positional.isNotEmpty) {
      throw const _Unsupported('set_clock_groups takes options only');
    }
    final kinds = <ClockGroupKind>[
      if (a.has('-asynchronous')) ClockGroupKind.asynchronous,
      if (a.has('-logically_exclusive')) ClockGroupKind.logicallyExclusive,
      if (a.has('-physically_exclusive')) ClockGroupKind.physicallyExclusive,
    ];
    if (kinds.length > 1) {
      throw const _Unsupported('more than one clock group relation');
    }
    stage.groups.add(
      ClockGroups(
        position: at,
        kind: kinds.isEmpty ? null : kinds.single,
        name: a.text('-name'),
        groups: [
          for (final g in a.values('-group'))
            _objects(g, ConstraintObjectKind.clock, stage),
        ],
      ),
    );
  }

  void _pathException(
    PathExceptionKind kind,
    List<_Word> words,
    ConstraintPosition at,
    _Stage stage,
  ) {
    final command = switch (kind) {
      PathExceptionKind.falsePath => 'set_false_path',
      PathExceptionKind.maxDelay => 'set_max_delay',
      PathExceptionKind.minDelay => 'set_min_delay',
      PathExceptionKind.multicyclePath => 'set_multicycle_path',
    };
    final a = _parseArgs(command, words, stage, const {
      '-from': true,
      '-to': true,
      '-through': true,
      '-rise_from': true,
      '-fall_from': true,
      '-rise_to': true,
      '-fall_to': true,
      '-rise_through': true,
      '-fall_through': true,
      '-setup': false,
      '-hold': false,
      '-rise': false,
      '-fall': false,
      '-reset_path': false,
      '-datapath_only': false,
      '-start': false,
      '-end': false,
      '-comment': true,
      '-quiet': false,
      '-verbose': false,
    });
    final wantsValue = kind != PathExceptionKind.falsePath;
    if (a.positional.length != (wantsValue ? 1 : 0)) {
      throw _Unsupported(
        wantsValue ? '$command takes one value' : '$command takes options only',
      );
    }
    ObjectList? one(List<String> flags) {
      final given = [for (final f in flags) ...a.values(f)];
      if (given.isEmpty) return null;
      if (given.length > 1) {
        throw _Unsupported('more than one ${flags.first}');
      }
      return _objects(given.single, null, stage);
    }

    final from = one(const ['-from', '-rise_from', '-fall_from']);
    final to = one(const ['-to', '-rise_to', '-fall_to']);
    // -through keeps its order; the rise and fall forms join it in the order
    // written.
    final through = <ObjectList>[
      for (final v in a.inOrder(const [
        '-through',
        '-rise_through',
        '-fall_through',
      ]))
        _objects(v, null, stage),
    ];
    stage.exceptions.add(
      PathException(
        position: at,
        kind: kind,
        from: from,
        to: to,
        through: through,
        setup: a.has('-setup'),
        hold: a.has('-hold'),
        value: wantsValue ? a.positional.single.text : null,
      ),
    );
  }

  void _ioDelay(
    IoDelayDirection direction,
    List<_Word> words,
    ConstraintPosition at,
    _Stage stage,
  ) {
    final command = direction == IoDelayDirection.input
        ? 'set_input_delay'
        : 'set_output_delay';
    final a = _parseArgs(command, words, stage, const {
      '-clock': true,
      '-reference_pin': true,
      '-clock_fall': false,
      '-rise': false,
      '-fall': false,
      '-max': false,
      '-min': false,
      '-add_delay': false,
      '-network_latency_included': false,
      '-source_latency_included': false,
      '-level_sensitive': false,
      '-quiet': false,
      '-verbose': false,
    });
    if (a.positional.length != 2) {
      throw _Unsupported('$command takes a delay and a list of ports');
    }
    stage.ioDelays.add(
      IoDelay(
        position: at,
        direction: direction,
        clock: a.has('-clock')
            ? _objects(a.value('-clock')!, ConstraintObjectKind.clock, stage)
            : null,
        clockFall: a.has('-clock_fall'),
        min: a.has('-min'),
        max: a.has('-max'),
        addDelay: a.has('-add_delay'),
        value: a.positional.first.text,
        objects: _objects(a.positional[1], ConstraintObjectKind.port, stage),
      ),
    );
  }

  void _setCaseAnalysis(
    List<_Word> words,
    ConstraintPosition at,
    _Stage stage,
  ) {
    final a = _parseArgs('set_case_analysis', words, stage, const {
      '-quiet': false,
      '-verbose': false,
    });
    if (a.positional.length != 2) {
      throw const _Unsupported(
        'set_case_analysis takes a value and a list of objects',
      );
    }
    stage.cases.add(
      CaseAnalysis(
        position: at,
        value: a.positional.first.text,
        objects: _objects(a.positional[1], null, stage),
      ),
    );
  }

  void _setProperty(
    List<_Word> words,
    ConstraintPosition at,
    _Stage stage,
  ) {
    final a = _parseArgs('set_property', words, stage, const {
      '-dict': true,
      '-quiet': false,
      '-verbose': false,
    });
    final pairs = <(String, String)>[];
    final _Value objectsValue;
    if (a.has('-dict')) {
      if (a.positional.length != 1) {
        throw const _Unsupported('set_property -dict takes one object list');
      }
      final list = splitTclList(a.text('-dict')!);
      if (list.length.isOdd) {
        throw const _Unsupported('a -dict list has an odd number of items');
      }
      for (var i = 0; i < list.length; i += 2) {
        pairs.add((list[i], list[i + 1]));
      }
      objectsValue = a.positional.single;
    } else {
      if (a.positional.length != 3) {
        throw const _Unsupported(
          'set_property takes a property, a value and an object list',
        );
      }
      pairs.add((a.positional[0].text, a.positional[1].text));
      objectsValue = a.positional[2];
    }
    // The objects are read once: their queries are staged once.
    final objects = _objects(objectsValue, null, stage);
    for (final (property, value) in pairs) {
      stage.properties.add(
        PropertyAssignment(
          position: at,
          property: property.toUpperCase(),
          value: value,
          objects: objects,
        ),
      );
    }
    final pin = [
      for (final (property, value) in pairs)
        if (property.toUpperCase() == 'PACKAGE_PIN') value,
    ];
    if (pin.isEmpty || format != ConstraintFormat.xdc) return;
    // PACKAGE_PIN places each literal port it names: those join the pin
    // checks, and the object check no longer judges them. A query held in a
    // variable was staged by the `set` that made it, so it is found among
    // the queries already read.
    for (final staged in [stage.queries, _queries]) {
      _placePins(staged, objects, pin.last, stage);
    }
  }

  void _placePins(
    List<ObjectQuery> staged,
    ObjectList objects,
    String pin,
    _Stage stage,
  ) {
    for (var i = 0; i < staged.length; i++) {
      final q = staged[i];
      if (!objects.queries.contains(q)) continue;
      if (q.command != 'get_ports' ||
          q.regexp ||
          q.filter != null ||
          q.ofObjects != null) {
        continue;
      }
      for (final pattern in q.patterns) {
        if (hasGlobWildcard(pattern)) continue;
        final (port, bit) = splitPortBit(unescapeGlob(pattern));
        stage.entries.add(
          ConstraintEntry(
            port: port,
            bit: bit,
            pin: pin,
            line: q.line,
            column: q.column,
            nocase: q.nocase,
          ),
        );
      }
      staged[i] = q.withCheckedAsEntries();
    }
  }

  void _set(List<_Word> words, _Stage stage) {
    if (words.isEmpty || words.length > 2) {
      throw const _Unsupported('set takes a name and a value');
    }
    final name = _word(words.first, stage);
    if (name is! _Str) throw const _Unsupported('a variable name is a word');
    if (words.length == 2) {
      stage.variables[name.text] = _word(words[1], stage);
    }
  }

  void _currentDesign(List<_Word> words, _Stage stage) {
    if (words.length > 1) {
      throw const _Unsupported('current_design takes at most one name');
    }
    for (final w in words) {
      _word(w, stage);
    }
  }

  void _currentInstance(List<_Word> words, _Stage stage) {
    final a = _parseArgs('current_instance', words, stage, const {
      '-quiet': false,
      '-verbose': false,
    });
    if (a.positional.length > 1) {
      throw const _Unsupported('current_instance takes at most one instance');
    }
    if (a.positional.isEmpty) {
      _scope = '';
      return;
    }
    final v = a.positional.single;
    final String target;
    if (v is _Objs) {
      final literal =
          v.list.queries.length == 1 &&
              v.list.queries.single.patterns.length == 1 &&
              v.list.queries.single.kind == ConstraintObjectKind.cell &&
              !hasGlobWildcard(v.list.queries.single.patterns.single)
          ? v.list.queries.single
          : null;
      if (literal == null) {
        throw const _Unsupported('current_instance needs one named instance');
      }
      target = _join(literal.scope, literal.patterns.single);
    } else {
      target = _resolveScope(v.text);
    }
    _scope = target;
  }

  String _resolveScope(String text) {
    if (text == '/' || text.isEmpty) return '';
    if (text.startsWith('/')) return text.substring(1);
    if (text == '..') {
      final cut = _scope.lastIndexOf('/');
      return cut < 0 ? '' : _scope.substring(0, cut);
    }
    return _join(_scope, text);
  }

  static String _join(String scope, String name) =>
      scope.isEmpty ? name : '$scope/$name';

  // -------------------------------------------------------------------------
  // Evaluation
  // -------------------------------------------------------------------------

  /// The value of [word].
  _Value _word(_Word word, _Stage stage, [int depth = 0]) {
    if (word.braced) return _Str(word.literal);
    final parts = word.parts;
    if (parts.length == 1 && parts.single is _CmdPart) {
      return _nested(parts.single as _CmdPart, stage, depth);
    }
    // `set c [get_ports clk]; create_clock ... $c`: a variable that holds a
    // collection is that collection. Its queries were staged where it was
    // set, so they are judged once.
    if (parts.length == 1 && parts.single is _VarPart) {
      final v = _variable((parts.single as _VarPart).name, stage);
      if (v is _Objs) return v;
    }
    final text = StringBuffer();
    var plain = true;
    for (final part in parts) {
      final v = switch (part) {
        _LitPart(:final text) => _Str(text),
        _VarPart(:final name) => _variable(name, stage),
        final _CmdPart cmd => _nested(cmd, stage, depth),
      };
      if (v is! _Str) plain = false;
      text.write(v.text);
    }
    return plain ? _Str(text.toString()) : _Opaque(text.toString());
  }

  _Value _variable(String name, _Stage stage) =>
      stage.variables[name] ??
      _variables[name] ??
      (throw _Unsupported('variable `$name` is not set'));

  /// Bracket contents that SDC and XDC tools read as a bus index rather than
  /// a command: `led[0]`, `led[*]`, `data[7:0]`.
  static final RegExp _indexLike = RegExp(r'^\s*(\d+|\*|\d+:\d+)\s*$');

  _Value _nested(_CmdPart part, _Stage stage, int depth) {
    if (depth >= kMaxTclNesting) {
      throw const _Unsupported('brackets nested too deeply');
    }
    if (_indexLike.hasMatch(part.source)) {
      return _Str('[${part.source.trim()}]');
    }
    if (part.commands.length != 1) {
      throw const _Unsupported('a bracket holds more than one command');
    }
    final command = part.commands.single;
    final nameValue = _word(command.words.first, stage, depth + 1);
    if (nameValue is! _Str) {
      throw const _Unsupported('the command name is not a plain word');
    }
    final name = nameValue.text;
    final args = command.words.sublist(1);
    final kind = _queryKinds[name];
    if (kind != null) {
      return _Objs(
        _query(name, kind, args, command, stage, depth + 1),
        part.source,
      );
    }
    switch (name) {
      case 'all_inputs' || 'all_outputs' || 'all_clocks' || 'all_registers':
        _parseArgs(name, args, stage, _anyOptionWithValue, depth + 1);
        final q = ObjectQuery(
          command: name,
          kind: name == 'all_clocks'
              ? ConstraintObjectKind.clock
              : name == 'all_registers'
              ? ConstraintObjectKind.cell
              : ConstraintObjectKind.port,
          line: command.line,
          column: command.column,
          scope: _scope,
        );
        stage.queries.add(q);
        return _Objs(ObjectList(queries: [q]), part.source);
      case 'current_design':
        _currentDesign(args, stage);
        final q = ObjectQuery(
          command: name,
          kind: ConstraintObjectKind.design,
          line: command.line,
          column: command.column,
        );
        stage.queries.add(q);
        return _Objs(ObjectList(queries: [q]), part.source);
      case 'remove_from_collection':
        final a = _parseArgs(name, args, stage, const {
          '-intersect': false,
        }, depth + 1);
        if (a.has('-intersect') || a.positional.length != 2) {
          throw const _Unsupported(
            'remove_from_collection takes two collections',
          );
        }
        final base = _objects(a.positional[0], null, stage);
        final less = _objects(a.positional[1], null, stage);
        return _Objs(
          ObjectList(
            queries: base.queries,
            removed: [...base.removed, ...less.queries],
          ),
          part.source,
        );
      case 'set':
        if (args.length == 1) {
          final v = _word(args.single, stage, depth + 1);
          if (v is! _Str) throw const _Unsupported('a variable name is a word');
          return _variable(v.text, stage);
        }
        _set(args, stage);
        return stage.variables[_word(args.first, stage, depth + 1).text]!;
      case 'expr' ||
          'list' ||
          'concat' ||
          'format' ||
          'join' ||
          'lindex' ||
          'llength' ||
          'string':
        // Arithmetic and string helpers: their value is a number or a text the
        // reader does not need, and they name no object.
        return _Opaque('[${part.source}]');
      default:
        throw _Unsupported('`$name` is not a command the reader knows');
    }
  }

  static const Map<String, ConstraintObjectKind> _queryKinds = {
    'get_ports': ConstraintObjectKind.port,
    'get_pins': ConstraintObjectKind.pin,
    'get_nets': ConstraintObjectKind.net,
    'get_cells': ConstraintObjectKind.cell,
    'get_clocks': ConstraintObjectKind.clock,
  };

  ObjectList _query(
    String name,
    ConstraintObjectKind kind,
    List<_Word> words,
    _Command command,
    _Stage stage,
    int depth,
  ) {
    final a = _parseArgs(name, words, stage, const {
      '-hierarchical': false,
      '-regexp': false,
      '-nocase': false,
      '-filter': true,
      '-of_objects': true,
      '-quiet': false,
      '-verbose': false,
      '-match_style': true,
      '-leaf': false,
      '-include_replicated_objects': false,
      '-boundary_type': true,
      '-top_net_of_hierarchical_group': false,
      '-segments': false,
      '-prop_thru_buffers': false,
      '-scoped_to_current_instance': false,
      '-include_generated_clocks': false,
    }, depth);
    final patterns = <String>[];
    for (final v in a.positional) {
      if (v is! _Str) {
        throw _Unsupported('a pattern of $name is not a plain word');
      }
      patterns.addAll(splitTclList(v.text));
    }
    final q = ObjectQuery(
      command: name,
      kind: kind,
      line: command.line,
      column: command.column,
      patterns: List<String>.unmodifiable(patterns),
      hierarchical: a.has('-hierarchical'),
      regexp: a.has('-regexp'),
      nocase: a.has('-nocase'),
      quiet: a.has('-quiet'),
      filter: a.text('-filter'),
      ofObjects: a.has('-of_objects')
          ? _objects(a.value('-of_objects')!, null, stage)
          : null,
      scope: _scope,
      includeGeneratedClocks: a.has('-include_generated_clocks'),
    );
    stage.queries.add(q);
    return ObjectList(queries: [q]);
  }

  /// The objects [value] names. A plain word is a list of bare names, looked
  /// up as [kind] (any kind when `null`).
  ObjectList _objects(_Value value, ConstraintObjectKind? kind, _Stage stage) {
    switch (value) {
      case _Objs(:final list):
        return list;
      case _Str(:final text, :final line, :final column):
        final names = splitTclList(text);
        if (names.isEmpty) return const ObjectList();
        final q = ObjectQuery(
          command: '',
          kind: kind,
          line: line,
          column: column,
          patterns: List<String>.unmodifiable(names),
          scope: _scope,
        );
        stage.queries.add(q);
        return ObjectList(queries: [q]);
      case _Opaque():
        throw const _Unsupported('an object list the reader cannot evaluate');
    }
  }

  static const Map<String, bool> _anyOptionWithValue = <String, bool>{};

  /// Splits [words] into options and positional values. [spec] maps each
  /// option to whether it takes a value; an option may be abbreviated to any
  /// unique prefix, as Vivado and the SDC tools accept. An empty [spec]
  /// accepts any option, each taking the next word as its value when that
  /// word is not itself an option.
  _Args _parseArgs(
    String command,
    List<_Word> words,
    _Stage stage,
    Map<String, bool> spec, [
    int depth = 0,
  ]) {
    final args = _Args();
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      final v = _withPosition(_word(word, stage, depth), word);
      final text = v.text;
      if (v is _Str &&
          text.length > 1 &&
          text.startsWith('-') &&
          !_isNumber(text)) {
        if (spec.isEmpty) {
          if (i + 1 < words.length) {
            final next = _word(words[i + 1], stage, depth);
            if (!next.text.startsWith('-')) {
              args.add(text, _withPosition(next, words[i + 1]));
              i++;
              continue;
            }
          }
          args.add(text, null);
          continue;
        }
        final option = _option(text, spec);
        if (option == null) {
          throw _Unsupported('`$text` is not an option of $command');
        }
        if (spec[option]!) {
          if (i + 1 >= words.length) {
            throw _Unsupported('$option of $command needs a value');
          }
          i++;
          args.add(
            option,
            _withPosition(_word(words[i], stage, depth), words[i]),
          );
        } else {
          args.add(option, null);
        }
      } else {
        args.positional.add(v);
      }
    }
    return args;
  }

  static String? _option(String written, Map<String, bool> spec) {
    if (spec.containsKey(written)) return written;
    final matches = [
      for (final o in spec.keys)
        if (o.startsWith(written)) o,
    ];
    return matches.length == 1 ? matches.single : null;
  }

  static bool _isNumber(String text) => double.tryParse(text) != null;

  static _Value _withPosition(_Value v, _Word word) => switch (v) {
    _Str(:final text) => _Str(text, word.line, word.column),
    _ => v,
  };
}

/// What one command produces, kept only when the command is understood.
class _Stage {
  final List<ConstraintEntry> entries = <ConstraintEntry>[];
  final List<ClockDefinition> clocks = <ClockDefinition>[];
  final List<GeneratedClockDefinition> generated = <GeneratedClockDefinition>[];
  final List<ClockGroups> groups = <ClockGroups>[];
  final List<PathException> exceptions = <PathException>[];
  final List<IoDelay> ioDelays = <IoDelay>[];
  final List<CaseAnalysis> cases = <CaseAnalysis>[];
  final List<PropertyAssignment> properties = <PropertyAssignment>[];
  final List<ObjectQuery> queries = <ObjectQuery>[];
  final Map<String, _Value> variables = <String, _Value>{};
}

/// The options and positional values of one command.
class _Args {
  final List<(String, _Value?)> _options = <(String, _Value?)>[];
  final List<_Value> positional = <_Value>[];

  void add(String option, _Value? value) => _options.add((option, value));

  bool has(String option) => _options.any((o) => o.$1 == option);

  _Value? value(String option) {
    final given = values(option);
    if (given.length > 1) {
      throw _Unsupported('$option is given more than once');
    }
    return given.isEmpty ? null : given.single;
  }

  String? text(String option) => value(option)?.text;

  List<_Value> values(String option) => [
    for (final (o, v) in _options)
      if (o == option && v != null) v,
  ];

  List<_Value> inOrder(List<String> options) => [
    for (final (o, v) in _options)
      if (options.contains(o) && v != null) v,
  ];
}

/// A command or option the reader cannot read faithfully.
class _Unsupported implements Exception {
  const _Unsupported(this.reason);
  final String reason;
}

// ---------------------------------------------------------------------------
// Values
// ---------------------------------------------------------------------------

sealed class _Value {
  const _Value();
  String get text;
}

/// A plain string, with the position of the word it came from.
final class _Str extends _Value {
  const _Str(this.text, [this.line = 0, this.column = 0]);
  @override
  final String text;
  final int line;
  final int column;
}

/// A collection of objects a query returned.
final class _Objs extends _Value {
  const _Objs(this.list, this.text);
  final ObjectList list;
  @override
  final String text;
}

/// A value the reader does not compute (an `expr`, a string built from a
/// collection).
final class _Opaque extends _Value {
  const _Opaque(this.text);
  @override
  final String text;
}

// ---------------------------------------------------------------------------
// Tcl lists
// ---------------------------------------------------------------------------

/// Splits [text] into the elements of a Tcl list: white space separates
/// elements, braces group without substitution, double quotes group with
/// backslash sequences replaced, and a backslash outside braces escapes the
/// next character.
List<String> splitTclList(String text) {
  final out = <String>[];
  var i = 0;
  final n = text.length;
  while (true) {
    while (i < n && _isListSpace(text.codeUnitAt(i))) {
      i++;
    }
    if (i >= n) break;
    final c = text[i];
    if (c == '{') {
      var depth = 1;
      final start = ++i;
      while (i < n && depth > 0) {
        final d = text[i];
        if (d == r'\') {
          i += 2;
          continue;
        }
        if (d == '{') depth++;
        if (d == '}') depth--;
        i++;
      }
      out.add(text.substring(start, depth == 0 ? i - 1 : n));
    } else if (c == '"') {
      final b = StringBuffer();
      i++;
      while (i < n && text[i] != '"') {
        if (text[i] == r'\' && i + 1 < n) {
          b.write(_escape(text[i + 1]));
          i += 2;
        } else {
          b.write(text[i++]);
        }
      }
      i++;
      out.add(b.toString());
    } else {
      final b = StringBuffer();
      while (i < n && !_isListSpace(text.codeUnitAt(i))) {
        if (text[i] == r'\' && i + 1 < n) {
          // A backslash in a pattern stays: a glob reads `\[` as a literal
          // bracket, as the tools do.
          b
            ..write(text[i])
            ..write(text[i + 1]);
          i += 2;
        } else {
          b.write(text[i++]);
        }
      }
      out.add(b.toString());
    }
  }
  return out;
}

bool _isListSpace(int unit) =>
    unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d;

String _escape(String c) => switch (c) {
  'n' => '\n',
  't' => '\t',
  'r' => '\r',
  _ => c,
};

/// `led[3]` gives (`led`, 3); anything else is a name with no index.
(String, int?) splitPortBit(String name) {
  final match = _bitPattern.firstMatch(name);
  if (match == null) return (name, null);
  final bit = int.tryParse(match.group(2)!);
  if (bit == null) return (name, null);
  return (match.group(1)!, bit);
}

final RegExp _bitPattern = RegExp(r'^(.+)\[(\d+)\]$');

String _oneLine(String text) =>
    text.replaceAll(RegExp(r'\\\r?\n'), ' ').replaceAll(RegExp(r'\s+'), ' ');

// ---------------------------------------------------------------------------
// The parser
// ---------------------------------------------------------------------------

sealed class _ParseOutcome {
  const _ParseOutcome();
}

final class _Parsed extends _ParseOutcome {
  const _Parsed(this.commands);
  final List<_Command> commands;
}

final class _Incomplete extends _ParseOutcome {
  const _Incomplete();
}

final class _SyntaxError extends _ParseOutcome {
  const _SyntaxError(this.message);
  final String message;
}

class _Command {
  _Command(this.words, this.line, this.column, this.source);
  final List<_Word> words;
  final int line;
  final int column;
  final String source;
}

class _Word {
  _Word.braced(this.literal, this.line, this.column)
    : braced = true,
      parts = const <_Part>[];
  _Word.parts(this.parts, this.line, this.column)
    : braced = false,
      literal = '';
  final bool braced;
  final String literal;
  final List<_Part> parts;
  final int line;
  final int column;
}

sealed class _Part {
  const _Part();
}

final class _LitPart extends _Part {
  const _LitPart(this.text);
  final String text;
}

final class _VarPart extends _Part {
  const _VarPart(this.name);
  final String name;
}

final class _CmdPart extends _Part {
  const _CmdPart(this.commands, this.source);
  final List<_Command> commands;
  final String source;
}

class _IncompleteSignal implements Exception {
  const _IncompleteSignal();
}

class _SyntaxSignal implements Exception {
  const _SyntaxSignal(this.message);
  final String message;
}

/// Parses a chunk of Tcl that starts at the beginning of line [baseLine].
class _TclParser {
  _TclParser(this.text, this.baseLine) {
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0a) _lineStarts.add(i + 1);
    }
  }

  final String text;
  final int baseLine;
  final List<int> _lineStarts = <int>[0];
  int i = 0;

  _ParseOutcome parse() {
    try {
      return _Parsed(_script(null, 0));
    } on _IncompleteSignal {
      return const _Incomplete();
    } on _SyntaxSignal catch (e) {
      return _SyntaxError(e.message);
    }
  }

  (int, int) _position(int index) {
    var lo = 0;
    var hi = _lineStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (_lineStarts[mid] <= index) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return (baseLine + lo, index - _lineStarts[lo] + 1);
  }

  bool get _eof => i >= text.length;
  String get _c => text[i];

  List<_Command> _script(String? end, int depth) {
    if (depth > kMaxTclNesting) {
      throw const _SyntaxSignal('brackets nested too deeply');
    }
    final commands = <_Command>[];
    while (true) {
      // Between commands: white space, newlines and semicolons.
      while (!_eof &&
          (_c == ' ' ||
              _c == '\t' ||
              _c == '\r' ||
              _c == '\n' ||
              _c == ';' ||
              (_c == r'\' && i + 1 < text.length && text[i + 1] == '\n'))) {
        i += _c == r'\' ? 2 : 1;
      }
      if (_eof) {
        if (end != null) throw const _IncompleteSignal();
        return commands;
      }
      if (end != null && _c == end) {
        i++;
        return commands;
      }
      if (_c == '#') {
        // A comment runs to the end of the line; a backslash-newline
        // continues it.
        while (!_eof && _c != '\n') {
          i += _c == r'\' ? 2 : 1;
        }
        if (i > text.length) i = text.length;
        continue;
      }
      commands.add(_command(end, depth));
    }
  }

  _Command _command(String? end, int depth) {
    final start = i;
    final words = <_Word>[];
    while (true) {
      while (!_eof &&
          (_c == ' ' ||
              _c == '\t' ||
              _c == '\r' ||
              (_c == r'\' && i + 1 < text.length && text[i + 1] == '\n'))) {
        i += _c == r'\' ? 2 : 1;
      }
      if (_eof || _c == '\n' || _c == ';') break;
      if (end != null && _c == end) break;
      words.add(_word(end, depth));
    }
    final (line, column) = _position(start);
    return _Command(words, line, column, text.substring(start, i));
  }

  bool _atWordEnd(String? end) =>
      _eof ||
      _c == ' ' ||
      _c == '\t' ||
      _c == '\r' ||
      _c == '\n' ||
      _c == ';' ||
      (end != null && _c == end) ||
      (_c == r'\' && i + 1 < text.length && text[i + 1] == '\n');

  _Word _word(String? end, int depth) {
    final (line, column) = _position(i);
    if (_c == '{') {
      var level = 1;
      i++;
      final b = StringBuffer();
      while (true) {
        if (_eof) throw const _IncompleteSignal();
        final c = _c;
        if (c == r'\') {
          if (i + 1 >= text.length) throw const _IncompleteSignal();
          if (text[i + 1] == '\n') {
            // Backslash-newline and the white space after it become one
            // space, even inside braces.
            i += 2;
            while (!_eof && (_c == ' ' || _c == '\t')) {
              i++;
            }
            b.write(' ');
            continue;
          }
          b
            ..write(c)
            ..write(text[i + 1]);
          i += 2;
          continue;
        }
        if (c == '{') level++;
        if (c == '}') {
          level--;
          if (level == 0) {
            i++;
            break;
          }
        }
        b.write(c);
        i++;
      }
      if (!_atWordEnd(end)) {
        throw const _SyntaxSignal('extra characters after close-brace');
      }
      return _Word.braced(b.toString(), line, column);
    }
    if (_c == '"') {
      i++;
      final parts = _parts(depth, quoted: true, end: end);
      if (_eof) throw const _IncompleteSignal();
      i++; // the closing quote
      if (!_atWordEnd(end)) {
        throw const _SyntaxSignal('extra characters after close-quote');
      }
      return _Word.parts(parts, line, column);
    }
    return _Word.parts(_parts(depth, quoted: false, end: end), line, column);
  }

  /// The parts of a bare or quoted word, up to its end (not consumed).
  List<_Part> _parts(int depth, {required bool quoted, String? end}) {
    final parts = <_Part>[];
    final literal = StringBuffer();
    void flush() {
      if (literal.isNotEmpty) {
        parts.add(_LitPart(literal.toString()));
        literal.clear();
      }
    }

    while (true) {
      if (_eof) {
        if (quoted) throw const _IncompleteSignal();
        break;
      }
      final c = _c;
      if (quoted) {
        if (c == '"') break;
      } else if (_atWordEnd(end)) {
        break;
      }
      if (c == r'\') {
        if (i + 1 >= text.length) throw const _IncompleteSignal();
        final next = text[i + 1];
        i += 2;
        if (next == '\n') {
          while (!_eof && (_c == ' ' || _c == '\t')) {
            i++;
          }
          literal.write(' ');
        } else {
          literal.write(_escape(next));
        }
        continue;
      }
      if (c == r'$') {
        final name = _variableName();
        if (name == null) {
          literal.write(r'$');
          i++;
        } else {
          flush();
          parts.add(_VarPart(name));
        }
        continue;
      }
      if (c == '[') {
        flush();
        final start = ++i;
        final commands = _script(']', depth + 1);
        parts.add(_CmdPart(commands, text.substring(start, i - 1)));
        continue;
      }
      literal.write(c);
      i++;
    }
    flush();
    return parts;
  }

  /// Reads `$name` or `${name}` at [i] and returns the name, or `null` when
  /// the dollar sign starts no variable (it is then a literal `$`).
  String? _variableName() {
    final start = i + 1;
    if (start < text.length && text[start] == '{') {
      final close = text.indexOf('}', start + 1);
      if (close < 0) throw const _IncompleteSignal();
      i = close + 1;
      return text.substring(start + 1, close);
    }
    var j = start;
    while (j < text.length) {
      final u = text.codeUnitAt(j);
      final word =
          (u >= 0x30 && u <= 0x39) ||
          (u >= 0x41 && u <= 0x5a) ||
          (u >= 0x61 && u <= 0x7a) ||
          u == 0x5f;
      if (word) {
        j++;
      } else if (u == 0x3a && j + 1 < text.length && text[j + 1] == ':') {
        j += 2;
      } else {
        break;
      }
    }
    if (j == start) return null;
    i = j;
    return text.substring(start, j);
  }
}

/// A copy of a query with [ObjectQuery.checkedAsEntries] set.
extension on ObjectQuery {
  ObjectQuery withCheckedAsEntries() => ObjectQuery(
    command: command,
    kind: kind,
    line: line,
    column: column,
    patterns: patterns,
    hierarchical: hierarchical,
    regexp: regexp,
    nocase: nocase,
    quiet: quiet,
    filter: filter,
    ofObjects: ofObjects,
    scope: scope,
    checkedAsEntries: true,
    includeGeneratedClocks: includeGeneratedClocks,
  );
}
