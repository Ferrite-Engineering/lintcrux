// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_liberty/crux_liberty.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Local ids of the `liberty` engine's rules, as
/// `lib/data/rules/liberty.json` lists them.
abstract final class LibertyRules {
  /// A file cannot be read as Liberty.
  static const String parseFailed = 'parse-failed';

  /// A group has one file, so its corners were not compared.
  static const String singleCorner = 'single-corner';

  /// Two files of a group share no cell.
  static const String groupMismatch = 'group-mismatch';

  /// A cell is in some corners of a group and not others.
  static const String cellMissingFromCorner = 'cell-missing-from-corner';

  /// A signal pin's interface differs between corners.
  static const String pinMismatch = 'pin-mismatch-across-corners';

  /// A cell attribute (`dont_use`) differs between corners.
  static const String cellAttributeMismatch =
      'cell-attribute-mismatch-across-corners';

  /// A `pg_pin` is in one corner only, or its `pg_type` differs.
  static const String pgPinMismatch = 'pg-pin-mismatch-across-corners';

  /// A signal pin of a powered cell has no `related_power_pin`.
  static const String missingRelatedPowerPin = 'missing-related-power-pin';

  /// A signal pin of a powered cell has no `related_ground_pin`.
  static const String missingRelatedGroundPin = 'missing-related-ground-pin';

  /// A related pin names no `pg_pin` of the cell.
  static const String unknownRelatedPin = 'unknown-related-pin';

  /// An expression does not parse in the Liberty grammar.
  static const String functionUnparseable = 'function-unparseable';

  /// An expression names something the cell does not have.
  static const String functionUnknownName = 'function-unknown-name';

  /// A cell is declared twice in one file.
  static const String duplicateCell = 'duplicate-cell';

  /// Every rule, in the order `liberty.json` lists them.
  static const List<String> all = <String>[
    parseFailed,
    singleCorner,
    groupMismatch,
    cellMissingFromCorner,
    pinMismatch,
    cellAttributeMismatch,
    pgPinMismatch,
    missingRelatedPowerPin,
    missingRelatedGroundPin,
    unknownRelatedPin,
    functionUnparseable,
    functionUnknownName,
    duplicateCell,
  ];
}

/// The most variables two functions are compared over by truth table:
/// 65,536 rows. Above it they are compared as text, and the finding says so.
const int kLibertyMaxTruthTableVariables = 16;

/// A place in a Liberty file.
@immutable
class LibertyPlace {
  /// A place at [line] of [file].
  const LibertyPlace(this.file, this.line);

  /// The Liberty file, as given.
  final String file;

  /// The 1-based line.
  final int line;

  @override
  bool operator ==(Object other) =>
      other is LibertyPlace && other.file == file && other.line == line;

  @override
  int get hashCode => Object.hash(file, line);

  @override
  String toString() => '$file:$line';
}

/// One finding of the library checks, before it becomes a `Violation`.
///
/// Plain data, so a run computed on another isolate can be sent back.
@immutable
class LibertyFinding {
  /// Creates a finding.
  const LibertyFinding({
    required this.ruleId,
    required this.severity,
    required this.message,
    required this.place,
    this.related = const <LibertyPlace>[],
    this.cell,
    this.pin,
    this.group,
    this.analysisFailed = false,
  });

  /// The local rule id (one of [LibertyRules.all]).
  final String ruleId;

  /// The rule's default severity.
  final Severity severity;

  /// One or two sentences for a person.
  final String message;

  /// The line the finding is about: the cell, pin or attribute.
  final LibertyPlace place;

  /// The matching line of the reference corner, for a cross-corner finding.
  final List<LibertyPlace> related;

  /// The cell, when the finding is about one.
  final String? cell;

  /// The pin, when the finding is about one.
  final String? pin;

  /// The library group, for a cross-corner finding.
  final String? group;

  /// Whether the finding says a check did not run (an unreadable file),
  /// which is never the same as a pass.
  final bool analysisFailed;

  @override
  String toString() => 'LibertyFinding($ruleId at $place)';
}

/// The decisions a deliberately broken variant of the checks turns off, for
/// the mutation proof (`test/services/engines/liberty/
/// liberty_checks_mutation_test.dart`). Every caller but that test uses the
/// default, in which every decision is on.
@immutable
class LibertyCheckOptions {
  /// Every decision on.
  const LibertyCheckOptions({
    this.compareFunctionsByTruthTable = true,
    this.exemptConstantOutputs = true,
    this.skipFunctionsWithOwnFinding = true,
    this.checkPgPinsAcrossCorners = true,
  });

  /// Functions that compute the same table are equal (`!(A&B)`, `!A+!B`).
  final bool compareFunctionsByTruthTable;

  /// A constant-`0` output needs no power pin, a constant-`1` output no
  /// ground pin.
  final bool exemptConstantOutputs;

  /// A function with a finding of its own is left out of the cross-corner
  /// comparison.
  final bool skipFunctionsWithOwnFinding;

  /// `pg_pin`s are compared between corners.
  final bool checkPgPinsAcrossCorners;
}

/// What reading one Liberty file gave: the library, or why it could not be
/// read.
@immutable
class LibertyRead {
  /// A file that was read.
  const LibertyRead.library(LibertyLibrary this.library) : error = null;

  /// A file that could not be read.
  const LibertyRead.failed(LibertyParseException this.error) : library = null;

  /// The library, or `null` when the file could not be read.
  final LibertyLibrary? library;

  /// Why the file could not be read, or `null`.
  final LibertyParseException? error;
}

/// Reads [path] as Liberty, plain or gzip.
LibertyRead readLibertyFile(String path) {
  try {
    return LibertyRead.library(LibertyParser.parseFile(path));
  } on LibertyParseException catch (e) {
    return LibertyRead.failed(e);
  }
}

/// Every finding of the library checks over [groups]: group name to the
/// Liberty files of its corners, in order, the first the reference corner.
///
/// Each distinct file is read once by [read] and checked once on its own
/// (related pins, functions, duplicate cells). The files of each group are
/// then compared with the group's first file, never with each other's
/// majority and never across groups. A group with one file gets a
/// `single-corner` note instead; a group with a file that cannot be read is
/// not compared at all, since a comparison against part of a group could
/// report cells missing that are not.
List<LibertyFinding> checkLibertyGroups(
  Map<String, List<String>> groups, {
  LibertyRead Function(String path) read = readLibertyFile,
  LibertyCheckOptions options = const LibertyCheckOptions(),
}) {
  final reads = <String, LibertyRead>{};
  for (final files in groups.values) {
    for (final file in files) {
      reads.putIfAbsent(file, () => read(file));
    }
  }
  final findings = <LibertyFinding>[];
  final ownFindings = <String, Set<String>>{};
  for (final entry in reads.entries) {
    final library = entry.value.library;
    final error = entry.value.error;
    if (error != null) {
      findings.add(
        LibertyFinding(
          ruleId: LibertyRules.parseFailed,
          severity: Severity.error,
          message:
              'Liberty check did not run on ${p.basename(entry.key)}: it '
              'cannot be read as Liberty (${error.message}).',
          place: LibertyPlace(entry.key, error.line ?? 1),
          analysisFailed: true,
        ),
      );
      continue;
    }
    if (library == null) continue;
    final checker = _FileChecker(library, options);
    findings.addAll(checker.check());
    ownFindings[entry.key] = checker.functionsWithFindings;
  }
  for (final group in groups.entries) {
    final files = group.value;
    final libraries = <LibertyLibrary>[
      for (final f in files)
        if (reads[f]?.library case final LibertyLibrary library) library,
    ];
    // A file that could not be read leaves its group uncompared.
    if (files.isEmpty || libraries.length != files.length) continue;
    final reference = libraries.first;
    if (files.length == 1) {
      findings.add(
        LibertyFinding(
          ruleId: LibertyRules.singleCorner,
          severity: Severity.note,
          message:
              'Liberty group `${group.key}` has one file '
              '(${p.basename(reference.path)}), so no corners were compared. '
              'Give every corner of the library to the same group to compare '
              'them.',
          place: LibertyPlace(reference.path, reference.line ?? 1),
          group: group.key,
        ),
      );
      continue;
    }
    for (var i = 1; i < files.length; i++) {
      if (files[i] == files.first) continue;
      findings.addAll(
        _CornerComparison(
          group: group.key,
          reference: reference,
          other: libraries[i],
          referenceOwn: ownFindings[files.first] ?? const <String>{},
          otherOwn: ownFindings[files[i]] ?? const <String>{},
          options: options,
        ).compare(),
      );
    }
  }
  return findings;
}

/// The key of a pin's function in [_FileChecker.functionsWithFindings].
String _functionKey(String cell, String pin) => '$cell\x00$pin';

/// The checks of one file on its own.
class _FileChecker {
  _FileChecker(this.library, this.options);

  final LibertyLibrary library;
  final LibertyCheckOptions options;

  /// Each `cell, pin` whose `function` has a finding here.
  final Set<String> functionsWithFindings = <String>{};

  String get _file => library.path;

  List<LibertyFinding> check() {
    final out = <LibertyFinding>[];
    for (final duplicate in library.duplicateCells) {
      out.add(
        LibertyFinding(
          ruleId: LibertyRules.duplicateCell,
          severity: Severity.warning,
          message:
              'Cell `${duplicate.name}` is declared again; the declaration at '
              'line ${duplicate.firstLine} is the one used and this one is '
              'not checked.',
          place: LibertyPlace(_file, duplicate.line),
          related: <LibertyPlace>[LibertyPlace(_file, duplicate.firstLine)],
          cell: duplicate.name,
        ),
      );
    }
    for (final cell in library.cells) {
      _relatedPins(cell, out);
      _expressions(cell, out);
    }
    return out;
  }

  int _cellLine(LibertyCell cell) => cell.line ?? library.line ?? 1;

  int _pinLine(LibertyCell cell, LibertyPin pin) => pin.line ?? _cellLine(cell);

  /// Every pin of [cell] that can carry attributes: the top-level groups and
  /// the pins inside a bus or bundle.
  Iterable<LibertyPin> _allPins(LibertyCell cell) sync* {
    for (final pin in cell.pins) {
      yield pin;
      yield* pin.members;
    }
  }

  void _relatedPins(LibertyCell cell, List<LibertyFinding> out) {
    final pgNames = <String>{for (final pg in cell.pgPinDetails) pg.name};
    for (final pin in _allPins(cell)) {
      for (final attribute in const <String>[
        'related_power_pin',
        'related_ground_pin',
      ]) {
        final value = pin.attributes[attribute];
        if (value == null || pgNames.contains(value)) continue;
        out.add(
          LibertyFinding(
            ruleId: LibertyRules.unknownRelatedPin,
            severity: Severity.error,
            message:
                'Pin `${pin.name}` of cell `${cell.name}` gives `$attribute : '
                '$value`, but the cell declares no pg_pin `$value`'
                '${pgNames.isEmpty ? '' : ' (it has ${pgNames.join(', ')})'}.',
            place: LibertyPlace(
              _file,
              pin.attributeLines[attribute] ?? _pinLine(cell, pin),
            ),
            cell: cell.name,
            pin: pin.name,
          ),
        );
      }
    }
    if (pgNames.isEmpty) return;
    for (final pin in cell.pins) {
      if (pin.direction == LibertyPinDirection.internal) continue;
      final constant = _constantOutput(pin);
      _missingRelated(
        cell,
        pin,
        attribute: 'related_power_pin',
        ruleId: LibertyRules.missingRelatedPowerPin,
        exempt: options.exemptConstantOutputs && constant == false,
        out: out,
      );
      _missingRelated(
        cell,
        pin,
        attribute: 'related_ground_pin',
        ruleId: LibertyRules.missingRelatedGroundPin,
        exempt: options.exemptConstantOutputs && constant == true,
        out: out,
      );
    }
  }

  /// The constant an output pin's function always gives, or `null` when it
  /// is not an output or its function is not constant.
  static bool? _constantOutput(LibertyPin pin) {
    if (pin.direction != LibertyPinDirection.output) return null;
    final expression = pin.functionExpression;
    if (expression == null || expression.variables.isNotEmpty) return null;
    return expression.evaluate(const <String>[], 0);
  }

  void _missingRelated(
    LibertyCell cell,
    LibertyPin pin, {
    required String attribute,
    required String ruleId,
    required bool exempt,
    required List<LibertyFinding> out,
  }) {
    if (exempt) return;
    final declared =
        pin.attributes.containsKey(attribute) ||
        (pin.members.isNotEmpty &&
            pin.members.every((m) => m.attributes.containsKey(attribute)));
    if (declared) return;
    out.add(
      LibertyFinding(
        ruleId: ruleId,
        severity: Severity.warning,
        message:
            'Pin `${pin.name}` of cell `${cell.name}` has no `$attribute`, '
            'though the cell declares pg_pins: a tool cannot tell which rail '
            'the pin is referenced to.',
        place: LibertyPlace(_file, _pinLine(cell, pin)),
        cell: cell.name,
        pin: pin.name,
      ),
    );
  }

  void _expressions(LibertyCell cell, List<LibertyFinding> out) {
    final names = _NameScope(cell);
    for (final pin in _allPins(cell)) {
      for (final attribute in const <String>['function', 'three_state']) {
        final text = pin.attributes[attribute];
        if (text == null) continue;
        final line = pin.attributeLines[attribute] ?? _pinLine(cell, pin);
        final found = _expression(
          cell,
          what: 'The `$attribute` of pin `${pin.name}`',
          text: text,
          line: line,
          names: names,
          pin: pin.name,
          out: out,
        );
        if (found && attribute == 'function') {
          functionsWithFindings.add(_functionKey(cell.name, pin.name));
        }
      }
    }
    final storage = cell.storage;
    if (storage == null) return;
    final group = storage.kind == LibertyStorageKind.flipFlop ? 'ff' : 'latch';
    for (final (attribute, text) in <(String, String?)>[
      ('next_state', storage.nextState),
      ('clocked_on', storage.clockedOn),
      ('enable', storage.enable),
      ('data_in', storage.dataIn),
      ('clear', storage.clear),
      ('preset', storage.preset),
    ]) {
      if (text == null) continue;
      _expression(
        cell,
        what: 'The `$attribute` of the `$group` group',
        text: text,
        line: storage.attributeLines[attribute] ?? storage.line ?? 1,
        names: names,
        out: out,
      );
    }
  }

  /// Checks one expression; whether it had a finding.
  bool _expression(
    LibertyCell cell, {
    required String what,
    required String text,
    required int line,
    required _NameScope names,
    required List<LibertyFinding> out,
    String? pin,
  }) {
    final expression = LibertyExpression.tryParse(text);
    if (expression == null) {
      out.add(
        LibertyFinding(
          ruleId: LibertyRules.functionUnparseable,
          severity: Severity.error,
          message:
              '$what in cell `${cell.name}`, "$text", is not a Liberty '
              'Boolean expression.',
          place: LibertyPlace(_file, line),
          cell: cell.name,
          pin: pin,
        ),
      );
      return true;
    }
    final unknown = <String>[
      for (final name in expression.variables)
        if (!names.knows(name)) name,
    ];
    if (unknown.isEmpty) return false;
    out.add(
      LibertyFinding(
        ruleId: LibertyRules.functionUnknownName,
        severity: Severity.error,
        message:
            '$what in cell `${cell.name}`, "$text", names '
            '${unknown.map((n) => '`$n`').join(', ')}, which is neither a pin '
            'of the cell nor a state variable of its storage group.',
        place: LibertyPlace(_file, line),
        cell: cell.name,
        pin: pin,
      ),
    );
    return true;
  }
}

/// The names an expression of one cell may use: its pins, the bits of its
/// buses, and the state variables of its storage groups.
///
/// crux_liberty keeps the state variables of every `ff` and `latch` group of
/// a cell ([LibertyCell.stateNames]) and the arguments of its `ff_bank`,
/// `latch_bank` and `statetable` groups ([LibertyCell.groups]). A cell read
/// from a cache written before [LibertyCell.stateNames] existed can have two
/// or more `ff` or `latch` groups and no names for them (it is marked
/// [LibertyCell.hasOtherStorage] and has no storage, no bank and no state
/// table); its expressions may use state variables the scope cannot see, so
/// in it ([incomplete]) no name is reported unknown: a missed finding is
/// cheaper than an error on a valid library.
class _NameScope {
  _NameScope(LibertyCell cell)
    : incomplete =
          cell.hasOtherStorage &&
          cell.storage == null &&
          cell.stateNames.isEmpty &&
          !cell.groups.any((g) => _storageGroups.contains(g.name)) {
    for (final pin in cell.pins) {
      _names.add(pin.name);
      for (final member in pin.members) {
        _names.add(member.name);
      }
      if ((pin.msb, pin.lsb) case (final int msb, final int lsb)) {
        _buses[pin.name] = msb < lsb ? (msb, lsb) : (lsb, msb);
      }
      _names.addAll(pin.memberNames);
    }
    _names
      ..addAll(cell.storage?.stateNames ?? const <String>[])
      ..addAll(cell.stateNames);
    for (final group in cell.groups) {
      switch (group.name) {
        case 'ff_bank' || 'latch_bank':
          // ff_bank (IQ, IQN, 4): two state variables, each as wide as the
          // bank, so `IQ` and `IQ[0]` to `IQ[3]`.
          final width = group.args.length > 2
              ? int.tryParse(group.args[2].trim())
              : null;
          for (final name in group.args.take(2)) {
            final n = name.trim();
            if (n.isEmpty) continue;
            _names.add(n);
            if (width != null && width > 0) _buses[n] = (0, width - 1);
          }
        case 'statetable':
          // statetable ("CK EN", "IQ"): the second argument lists the
          // internal nodes.
          if (group.args.length > 1) {
            _names.addAll(
              group.args[1].split(RegExp(r'\s+')).where((n) => n.isNotEmpty),
            );
          }
      }
    }
  }

  /// The groups of [LibertyCell.groups] that store state.
  static const Set<String> _storageGroups = <String>{
    'ff_bank',
    'latch_bank',
    'statetable',
  };

  /// Whether the cell may use state variables this scope does not hold.
  final bool incomplete;

  final Set<String> _names = <String>{};
  final Map<String, (int, int)> _buses = <String, (int, int)>{};

  static final RegExp _bit = RegExp(r'^(.+)\[(\d+)\]$');

  bool knows(String name) {
    if (incomplete || _names.contains(name)) return true;
    final match = _bit.firstMatch(name);
    if (match == null) return false;
    final range = _buses[match.group(1)];
    final index = int.tryParse(match.group(2) ?? '');
    return range != null &&
        index != null &&
        index >= range.$1 &&
        index <= range.$2;
  }
}

/// The result of comparing two functions.
enum _Compared { same, different, differentAsText }

/// Compares [a] and [b], both of which parse, by truth table over the union
/// of their variables; above [kLibertyMaxTruthTableVariables] variables, as
/// whitespace-normalised text.
_Compared _compareFunctions(
  String a,
  String b, {
  required bool byTruthTable,
}) {
  final ea = LibertyExpression.tryParse(a);
  final eb = LibertyExpression.tryParse(b);
  String norm(String s) => s.replaceAll(RegExp(r'\s+'), '');
  if (!byTruthTable || ea == null || eb == null) {
    return norm(a) == norm(b) ? _Compared.same : _Compared.different;
  }
  final variables = <String>[...ea.variables];
  for (final v in eb.variables) {
    if (!variables.contains(v)) variables.add(v);
  }
  if (variables.length > kLibertyMaxTruthTableVariables) {
    return norm(a) == norm(b) ? _Compared.same : _Compared.differentAsText;
  }
  final rows = 1 << variables.length;
  for (var row = 0; row < rows; row++) {
    if (ea.evaluate(variables, row) != eb.evaluate(variables, row)) {
      return _Compared.different;
    }
  }
  return _Compared.same;
}

/// Whether [a] and [b] are the same Boolean function, by truth table over
/// the union of their variables (as text above
/// [kLibertyMaxTruthTableVariables] variables, or when either does not
/// parse). For the library diff.
bool libertyFunctionsEqual(String a, String b, {bool byTruthTable = true}) =>
    _compareFunctions(a, b, byTruthTable: byTruthTable) == _Compared.same;

/// The comparison of one corner of a group with its reference corner.
class _CornerComparison {
  _CornerComparison({
    required this.group,
    required this.reference,
    required this.other,
    required this.referenceOwn,
    required this.otherOwn,
    required this.options,
  });

  final String group;
  final LibertyLibrary reference;
  final LibertyLibrary other;
  final Set<String> referenceOwn;
  final Set<String> otherOwn;
  final LibertyCheckOptions options;

  final List<LibertyFinding> _out = <LibertyFinding>[];

  String get _refName => reference.name ?? p.basename(reference.path);
  String get _otherName => other.name ?? p.basename(other.path);

  LibertyPlace _otherAt(int? line, [int? fallback]) =>
      LibertyPlace(other.path, line ?? fallback ?? other.line ?? 1);

  LibertyPlace _refAt(int? line, [int? fallback]) =>
      LibertyPlace(reference.path, line ?? fallback ?? reference.line ?? 1);

  void _add(
    String ruleId,
    Severity severity,
    String message,
    LibertyPlace place, {
    LibertyPlace? related,
    String? cell,
    String? pin,
  }) => _out.add(
    LibertyFinding(
      ruleId: ruleId,
      severity: severity,
      message: message,
      place: place,
      related: related == null
          ? const <LibertyPlace>[]
          : <LibertyPlace>[related],
      cell: cell,
      pin: pin,
      group: group,
    ),
  );

  List<LibertyFinding> compare() {
    final refCells = <String, LibertyCell>{
      for (final c in reference.cells) c.name: c,
    };
    final otherCells = <String, LibertyCell>{
      for (final c in other.cells) c.name: c,
    };
    final shared = refCells.keys.where(otherCells.containsKey).toList();
    if (shared.isEmpty) {
      _add(
        LibertyRules.groupMismatch,
        Severity.error,
        '${p.basename(other.path)} and ${p.basename(reference.path)} are in '
        'Liberty group `$group` but share no cell, so they are not corners of '
        'one library. Put them in separate groups (--liberty-group '
        "<name>=<file>, or the project's libertyGroups).",
        _otherAt(other.line),
        related: _refAt(reference.line),
      );
      return _out;
    }
    for (final cell in reference.cells) {
      if (otherCells.containsKey(cell.name)) continue;
      _add(
        LibertyRules.cellMissingFromCorner,
        Severity.warning,
        'Cell `${cell.name}` is in corner $_refName but missing from corner '
        '$_otherName of Liberty group `$group`.',
        _otherAt(other.line),
        related: _refAt(cell.line),
        cell: cell.name,
      );
    }
    for (final cell in other.cells) {
      if (refCells.containsKey(cell.name)) continue;
      _add(
        LibertyRules.cellMissingFromCorner,
        Severity.warning,
        'Cell `${cell.name}` is in corner $_otherName but missing from the '
        'reference corner $_refName of Liberty group `$group`.',
        _refAt(reference.line),
        related: _otherAt(cell.line),
        cell: cell.name,
      );
    }
    for (final rc in reference.cells) {
      final oc = otherCells[rc.name];
      if (oc == null) continue;
      _pins(rc, oc);
      if (options.checkPgPinsAcrossCorners) _pgPins(rc, oc);
      _dontUse(rc, oc);
    }
    return _out;
  }

  void _pins(LibertyCell rc, LibertyCell oc) {
    final refPins = <String, LibertyPin>{for (final p in rc.pins) p.name: p};
    final otherPins = <String, LibertyPin>{for (final p in oc.pins) p.name: p};
    for (final pin in rc.pins) {
      if (otherPins.containsKey(pin.name)) continue;
      _add(
        LibertyRules.pinMismatch,
        Severity.error,
        'Cell `${rc.name}` has ${pin.group} `${pin.name}` in corner $_refName '
        'but not in corner $_otherName.',
        _otherAt(oc.line),
        related: _refAt(pin.line, rc.line),
        cell: rc.name,
        pin: pin.name,
      );
    }
    for (final pin in oc.pins) {
      if (refPins.containsKey(pin.name)) continue;
      _add(
        LibertyRules.pinMismatch,
        Severity.error,
        'Cell `${oc.name}` has ${pin.group} `${pin.name}` in corner '
        '$_otherName but not in the reference corner $_refName.',
        _otherAt(pin.line, oc.line),
        related: _refAt(rc.line),
        cell: oc.name,
        pin: pin.name,
      );
    }
    for (final rp in rc.pins) {
      final op = otherPins[rp.name];
      if (op == null) continue;
      _pin(rc, rp, oc, op);
      // The pins declared inside a bus or bundle present in both corners,
      // paired by name. A member declared in one corner only is not a
      // finding: its attributes may sit on the bus group in the other.
      final otherMembers = <String, LibertyPin>{
        for (final m in op.members) m.name: m,
      };
      for (final rm in rp.members) {
        final om = otherMembers[rm.name];
        if (om != null) _pin(rc, rm, oc, om, refBus: rp, otherBus: op);
      }
    }
  }

  /// Compares pin [rp] of [rc] with pin [op] of [oc]. For a pin declared
  /// inside a bus or bundle, [refBus] and [otherBus] are that group in each
  /// corner: a member without a `direction` or `clock` has its group's, and
  /// a `function` or `three_state` is compared only when both members
  /// declare it, since a member without one takes its bit of the group's.
  void _pin(
    LibertyCell rc,
    LibertyPin rp,
    LibertyCell oc,
    LibertyPin op, {
    LibertyPin? refBus,
    LibertyPin? otherBus,
  }) {
    final at = _otherAt(op.line, oc.line);
    final related = _refAt(rp.line, rc.line);
    String pinOf() => '${rp.group} `${rp.name}` of cell `${rc.name}`';
    final refDirection = rp.direction ?? refBus?.direction;
    final otherDirection = op.direction ?? otherBus?.direction;
    bool clockOf(LibertyPin pin, LibertyPin? bus) =>
        pin.attributes.containsKey('clock')
        ? pin.isClock
        : (bus?.isClock ?? false);
    final refClock = clockOf(rp, refBus);
    final otherClock = clockOf(op, otherBus);
    if (refDirection != otherDirection) {
      _add(
        LibertyRules.pinMismatch,
        Severity.error,
        'The direction of ${pinOf()} is ${otherDirection?.name ?? 'not given'} '
        'in corner $_otherName and ${refDirection?.name ?? 'not given'} in '
        'the reference corner $_refName.',
        at,
        related: related,
        cell: rc.name,
        pin: rp.name,
      );
    }
    if (rp.msb != op.msb || rp.lsb != op.lsb) {
      String range(LibertyPin p) =>
          p.isVector ? '[${p.msb}:${p.lsb}]' : 'a scalar';
      _add(
        LibertyRules.pinMismatch,
        Severity.error,
        'The range of ${pinOf()} is ${range(op)} in corner $_otherName and '
        '${range(rp)} in the reference corner $_refName.',
        at,
        related: related,
        cell: rc.name,
        pin: rp.name,
      );
    }
    if (refClock != otherClock) {
      _add(
        LibertyRules.pinMismatch,
        Severity.error,
        '${_capital(pinOf())} is ${otherClock ? '' : 'not '}a clock in '
        'corner $_otherName and ${refClock ? '' : 'not '}a clock in the '
        'reference corner $_refName.',
        at,
        related: related,
        cell: rc.name,
        pin: rp.name,
      );
    }
    final member = refBus != null;
    _expressionAcross(rc, rp, oc, op, 'function', bothOnly: member);
    _expressionAcross(rc, rp, oc, op, 'three_state', bothOnly: member);
  }

  void _expressionAcross(
    LibertyCell rc,
    LibertyPin rp,
    LibertyCell oc,
    LibertyPin op,
    String attribute, {
    bool bothOnly = false,
  }) {
    final rt = rp.attributes[attribute];
    final ot = op.attributes[attribute];
    if (rt == null && ot == null) return;
    if (bothOnly && (rt == null || ot == null)) return;
    if (attribute == 'function' && options.skipFunctionsWithOwnFinding) {
      final key = _functionKey(rc.name, rp.name);
      if (referenceOwn.contains(key) || otherOwn.contains(key)) return;
    } else if (attribute == 'three_state') {
      // A three_state condition with its own finding is not compared either.
      if ((rt != null && LibertyExpression.tryParse(rt) == null) ||
          (ot != null && LibertyExpression.tryParse(ot) == null)) {
        return;
      }
    }
    final at = _otherAt(op.attributeLines[attribute], op.line ?? oc.line);
    final related = _refAt(rp.attributeLines[attribute], rp.line ?? rc.line);
    final what =
        'The `$attribute` of ${rp.group} `${rp.name}` of cell '
        '`${rc.name}`';
    if (rt == null || ot == null) {
      _add(
        LibertyRules.pinMismatch,
        Severity.error,
        '$what is ${ot == null ? 'absent' : '"$ot"'} in corner $_otherName '
        'and ${rt == null ? 'absent' : '"$rt"'} in the reference corner '
        '$_refName.',
        at,
        related: related,
        cell: rc.name,
        pin: rp.name,
      );
      return;
    }
    final compared = _compareFunctions(
      rt,
      ot,
      byTruthTable: options.compareFunctionsByTruthTable,
    );
    if (compared == _Compared.same) return;
    _add(
      LibertyRules.pinMismatch,
      Severity.error,
      '$what is "$ot" in corner $_otherName and "$rt" in the reference '
      'corner $_refName'
      '${compared == _Compared.differentAsText ? ' (compared as text: more than $kLibertyMaxTruthTableVariables variables)' : ', which compute different truth tables'}.',
      at,
      related: related,
      cell: rc.name,
      pin: rp.name,
    );
  }

  void _pgPins(LibertyCell rc, LibertyCell oc) {
    final refPg = <String, LibertyPgPin>{
      for (final p in rc.pgPinDetails) p.name: p,
    };
    final otherPg = <String, LibertyPgPin>{
      for (final p in oc.pgPinDetails) p.name: p,
    };
    for (final pg in rc.pgPinDetails) {
      final op = otherPg[pg.name];
      if (op == null) {
        _add(
          LibertyRules.pgPinMismatch,
          Severity.error,
          'Cell `${rc.name}` has pg_pin `${pg.name}` in corner $_refName but '
          'not in corner $_otherName.',
          _otherAt(oc.line),
          related: _refAt(pg.line, rc.line),
          cell: rc.name,
          pin: pg.name,
        );
        continue;
      }
      if (pg.pgType != op.pgType) {
        _add(
          LibertyRules.pgPinMismatch,
          Severity.error,
          'The pg_type of pg_pin `${pg.name}` of cell `${rc.name}` is '
          '${op.pgType ?? 'not given'} in corner $_otherName and '
          '${pg.pgType ?? 'not given'} in the reference corner $_refName.',
          _otherAt(op.attributeLines['pg_type'], op.line ?? oc.line),
          related: _refAt(pg.attributeLines['pg_type'], pg.line ?? rc.line),
          cell: rc.name,
          pin: pg.name,
        );
      }
    }
    for (final op in oc.pgPinDetails) {
      if (refPg.containsKey(op.name)) continue;
      _add(
        LibertyRules.pgPinMismatch,
        Severity.error,
        'Cell `${oc.name}` has pg_pin `${op.name}` in corner $_otherName but '
        'not in the reference corner $_refName.',
        _otherAt(op.line, oc.line),
        related: _refAt(rc.line),
        cell: oc.name,
        pin: op.name,
      );
    }
  }

  void _dontUse(LibertyCell rc, LibertyCell oc) {
    final r = rc.dontUse ?? false;
    final o = oc.dontUse ?? false;
    if (r == o) return;
    _add(
      LibertyRules.cellAttributeMismatch,
      Severity.warning,
      'Cell `${rc.name}` is ${o ? '' : 'not '}dont_use in corner $_otherName '
      'and ${r ? '' : 'not '}dont_use in the reference corner $_refName.',
      _otherAt(oc.attributeLines['dont_use'], oc.line),
      related: _refAt(rc.attributeLines['dont_use'], rc.line),
      cell: rc.name,
    );
  }
}

String _capital(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
