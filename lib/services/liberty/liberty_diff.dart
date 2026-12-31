// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_liberty/crux_liberty.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart'
    show LibertyPlace, libertyFunctionsEqual;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// What kind of change a [LibertyChange] is.
enum LibertyChangeKind {
  /// A library unit (`time_unit`, `capacitive_load_unit`,
  /// `leakage_power_unit`) changed.
  unit('unit'),

  /// A cell is in the old library only.
  cellRemoved('cell_removed'),

  /// A cell is in the new library only.
  cellAdded('cell_added'),

  /// A pin, bus or bundle is in the old cell only.
  pinRemoved('pin_removed'),

  /// A pin, bus or bundle is in the new cell only.
  pinAdded('pin_added'),

  /// A pin's direction changed.
  pinDirection('pin_direction'),

  /// A bus's range changed.
  pinRange('pin_range'),

  /// A `pg_pin` is in the old cell only.
  pgPinRemoved('pg_pin_removed'),

  /// A `pg_pin` is in the new cell only.
  pgPinAdded('pg_pin_added'),

  /// A `pg_pin`'s `pg_type` changed.
  pgType('pg_type'),

  /// A pin's `function` computes a different truth table.
  function('function'),

  /// The cell's `dont_use` changed.
  dontUse('dont_use'),

  /// The cell's `area` changed.
  area('area'),

  /// The cell's `cell_leakage_power` changed, in watts.
  leakage('leakage'),

  /// A `leakage_power` group is in the old cell only.
  leakageGroupRemoved('leakage_group_removed'),

  /// A `leakage_power` group is in the new cell only.
  leakageGroupAdded('leakage_group_added'),

  /// A `leakage_power` group's value changed, in watts.
  leakageGroup('leakage_group');

  const LibertyChangeKind(this.wireName);

  /// The `kind` in the `--json` document.
  final String wireName;
}

/// One change between two releases of a Liberty library.
@immutable
class LibertyChange {
  /// Creates a change.
  const LibertyChange({
    required this.kind,
    required this.text,
    this.cell,
    this.pin,
    this.attribute,
    this.oldText,
    this.newText,
    this.oldValue,
    this.newValue,
    this.unit,
    this.relativeChange,
    this.oldAt,
    this.newAt,
  });

  /// What changed.
  final LibertyChangeKind kind;

  /// One line for a person, as the text output writes it.
  final String text;

  /// The cell, for a change inside one.
  final String? cell;

  /// The pin, bus, bundle or `pg_pin`, for a change to one.
  final String? pin;

  /// The attribute, for a unit or a leakage group (its `when` and
  /// `related_pg_pin`).
  final String? attribute;

  /// The old value as written, or `null` when there was none.
  final String? oldText;

  /// The new value as written, or `null` when there is none.
  final String? newText;

  /// The old number, for a numeric change: watts for leakage, as written
  /// for area.
  final double? oldValue;

  /// The new number, as [oldValue].
  final double? newValue;

  /// The unit of [oldValue] and [newValue] (`W`), or `null` for none.
  final String? unit;

  /// `(new - old) / old`, or `null` when there is no old number or it is 0.
  final double? relativeChange;

  /// Where the old value is written, when it has a place.
  final LibertyPlace? oldAt;

  /// Where the new value is written, when it has a place.
  final LibertyPlace? newAt;
}

/// The changes between one old and one new Liberty file.
@immutable
class LibertyDiffPair {
  /// Creates a pair.
  const LibertyDiffPair({
    required this.oldPath,
    required this.newPath,
    required this.changes,
  });

  /// The old file.
  final String oldPath;

  /// The new file.
  final String newPath;

  /// Every change, in report order.
  final List<LibertyChange> changes;
}

/// A file of one directory with no file of the same name in the other.
@immutable
class LibertyUnpaired {
  /// Creates an unpaired file.
  const LibertyUnpaired({
    required this.name,
    required this.path,
    required this.onlyInOld,
  });

  /// The file name both directories were searched for.
  final String name;

  /// The file's path.
  final String path;

  /// Whether it is in the old directory (else the new).
  final bool onlyInOld;
}

/// The whole answer of `lintcrux liberty-diff`.
@immutable
class LibertyDiffResult {
  /// Creates a result.
  const LibertyDiffResult({
    required this.pairs,
    this.unpaired = const <LibertyUnpaired>[],
  });

  /// Each pair of files compared.
  final List<LibertyDiffPair> pairs;

  /// Each file with no partner, when two directories were compared.
  final List<LibertyUnpaired> unpaired;

  /// Every change and unpaired file.
  int get total =>
      pairs.fold<int>(0, (n, pair) => n + pair.changes.length) +
      unpaired.length;
}

/// Thrown when `liberty-diff` is given operands it cannot compare: a path
/// that does not exist, or a file and a directory.
@immutable
class LibertyDiffInputException implements Exception {
  /// Creates the exception.
  const LibertyDiffInputException(
    this.message, {
    this.usage = false,
    this.code = 'liberty_diff.unreadable',
  });

  /// One sentence for a person.
  final String message;

  /// The diagnostic code of the `input_error` document.
  final String code;

  /// Whether the command line is at fault (a file against a directory)
  /// rather than the input.
  final bool usage;

  @override
  String toString() => 'LibertyDiffInputException: $message';
}

/// The extensions a Liberty file may have, lowercase.
const List<String> _libertyExtensions = <String>[
  '.lib',
  '.lib.gz',
  '.liberty',
  '.liberty.gz',
];

bool _isLiberty(String path) {
  final lower = path.toLowerCase();
  return _libertyExtensions.any(lower.endsWith);
}

/// The decisions a deliberately broken variant of the diff turns off, for
/// the mutation proof. Every caller but that test uses the default.
@immutable
class LibertyDiffOptions {
  /// Every decision on.
  const LibertyDiffOptions({
    this.normaliseLeakageUnits = true,
    this.compareFunctionsByTruthTable = true,
  });

  /// Leakage is compared in watts, after each file's `leakage_power_unit`.
  final bool normaliseLeakageUnits;

  /// Functions that compute the same table are equal.
  final bool compareFunctionsByTruthTable;
}

/// Compares [oldPath] with [newPath]: two Liberty files, or two directories
/// whose Liberty files are paired by file name.
///
/// Only the top level of a directory is searched. Throws
/// [LibertyDiffInputException] for a path that does not exist, a file
/// against a directory, or two directories with no Liberty file at their
/// top level, and [LibertyParseException] for a file that cannot be read as
/// Liberty.
LibertyDiffResult diffLibertyPaths(
  String oldPath,
  String newPath, {
  LibertyDiffOptions options = const LibertyDiffOptions(),
}) {
  final oldType = FileSystemEntity.typeSync(oldPath);
  final newType = FileSystemEntity.typeSync(newPath);
  for (final (path, type) in <(String, FileSystemEntityType)>[
    (oldPath, oldType),
    (newPath, newType),
  ]) {
    if (type == FileSystemEntityType.notFound) {
      throw LibertyDiffInputException('$path does not exist.');
    }
  }
  final oldIsDir = oldType == FileSystemEntityType.directory;
  final newIsDir = newType == FileSystemEntityType.directory;
  if (oldIsDir != newIsDir) {
    throw const LibertyDiffInputException(
      'liberty-diff compares two Liberty files or two directories, not a '
      'file with a directory.',
      usage: true,
    );
  }
  if (!oldIsDir) {
    return LibertyDiffResult(
      pairs: <LibertyDiffPair>[
        diffLibertyLibraries(
          LibertyParser.parseFile(oldPath),
          LibertyParser.parseFile(newPath),
          options: options,
        ),
      ],
    );
  }
  Map<String, String> filesOf(String dir) {
    final entries =
        Directory(dir)
            .listSync()
            .whereType<File>()
            .where((f) => _isLiberty(f.path))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    return <String, String>{
      for (final f in entries) p.basename(f.path): f.path,
    };
  }

  final olds = filesOf(oldPath);
  final news = filesOf(newPath);
  // Only the top level of each directory is searched. Two directories with
  // no Liberty file there (a PDK release keeps its files in subdirectories)
  // would otherwise compare nothing and report no change.
  if (olds.isEmpty && news.isEmpty) {
    throw LibertyDiffInputException(
      'There is no Liberty file (.lib, .lib.gz, .liberty, .liberty.gz) '
      'directly in $oldPath or $newPath; name the directories that hold '
      'them. Subdirectories are not searched.',
      code: 'liberty_diff.no_liberty_files',
    );
  }
  final pairs = <LibertyDiffPair>[];
  final unpaired = <LibertyUnpaired>[];
  for (final entry in olds.entries) {
    final partner = news[entry.key];
    if (partner == null) {
      unpaired.add(
        LibertyUnpaired(name: entry.key, path: entry.value, onlyInOld: true),
      );
      continue;
    }
    pairs.add(
      diffLibertyLibraries(
        LibertyParser.parseFile(entry.value),
        LibertyParser.parseFile(partner),
        options: options,
      ),
    );
  }
  for (final entry in news.entries) {
    if (olds.containsKey(entry.key)) continue;
    unpaired.add(
      LibertyUnpaired(name: entry.key, path: entry.value, onlyInOld: false),
    );
  }
  return LibertyDiffResult(pairs: pairs, unpaired: unpaired);
}

/// Every change from [old] to [now], in report order: library units, cells
/// removed, cells added, then for each cell in both (in [old]'s order) its
/// pins, power pins, functions, `dont_use`, area and leakage.
LibertyDiffPair diffLibertyLibraries(
  LibertyLibrary old,
  LibertyLibrary now, {
  LibertyDiffOptions options = const LibertyDiffOptions(),
}) => LibertyDiffPair(
  oldPath: old.path,
  newPath: now.path,
  changes: _Differ(old, now, options).run(),
);

/// Two parsed numbers are the same value when they differ by no more than
/// floating-point rounding: converting `1500` pW and `1.5` nW to watts gives
/// doubles a few units apart in the last place. This is not a tolerance
/// option; any real change, however small, is reported.
bool _sameNumber(double a, double b) {
  if (a == b) return true;
  final scale = a.abs() > b.abs() ? a.abs() : b.abs();
  return (a - b).abs() <= scale * 1e-12;
}

/// [v] as the text output writes it: six significant digits, trailing
/// zeros dropped (`4`, `3.75`, `2.5e-9`).
String formatLibertyNumber(double v) {
  final text = v.toStringAsPrecision(6);
  final e = text.indexOf('e');
  var mantissa = e < 0 ? text : text.substring(0, e);
  final exponent = e < 0 ? '' : text.substring(e);
  if (mantissa.contains('.')) {
    mantissa = mantissa.replaceFirst(RegExp(r'0+$'), '');
    mantissa = mantissa.replaceFirst(RegExp(r'\.$'), '');
  }
  return '$mantissa$exponent';
}

/// [relative] as a signed percentage with at most two decimals (`+25%`,
/// `-6.67%`).
String formatLibertyPercent(double relative) {
  final percent = relative * 100;
  var text = percent.abs().toStringAsFixed(2);
  text = text.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return '${percent < 0 ? '-' : '+'}$text%';
}

class _Differ {
  _Differ(this.old, this.now, this.options);

  final LibertyLibrary old;
  final LibertyLibrary now;
  final LibertyDiffOptions options;
  final List<LibertyChange> _out = <LibertyChange>[];

  LibertyPlace? _oldAt(int? line) =>
      line == null ? null : LibertyPlace(old.path, line);
  LibertyPlace? _newAt(int? line) =>
      line == null ? null : LibertyPlace(now.path, line);

  List<LibertyChange> run() {
    _units();
    final newCells = <String, LibertyCell>{
      for (final c in now.cells) c.name: c,
    };
    final oldCells = <String, LibertyCell>{
      for (final c in old.cells) c.name: c,
    };
    for (final cell in old.cells) {
      if (newCells.containsKey(cell.name)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.cellRemoved,
          text: 'cell ${cell.name}: removed',
          cell: cell.name,
          oldAt: _oldAt(cell.line),
        ),
      );
    }
    for (final cell in now.cells) {
      if (oldCells.containsKey(cell.name)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.cellAdded,
          text: 'cell ${cell.name}: added',
          cell: cell.name,
          newAt: _newAt(cell.line),
        ),
      );
    }
    for (final cell in old.cells) {
      final other = newCells[cell.name];
      if (other != null) _cell(cell, other);
    }
    return _out;
  }

  void _units() {
    final units = <(String, String?, String?)>[
      ('time_unit', old.timeUnit, now.timeUnit),
      ('capacitive_load_unit', old.capacitiveLoadUnit, now.capacitiveLoadUnit),
      ('leakage_power_unit', old.leakagePowerUnit, now.leakagePowerUnit),
    ];
    for (final (name, a, b) in units) {
      if (a == b) continue;
      final lineName = name == 'capacitive_load_unit' ? null : name;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.unit,
          text: 'library: $name changed: ${a ?? '(none)'} -> ${b ?? '(none)'}',
          attribute: name,
          oldText: a,
          newText: b,
          oldAt: _oldAt(lineName == null ? null : old.attributeLines[lineName]),
          newAt: _newAt(lineName == null ? null : now.attributeLines[lineName]),
        ),
      );
    }
  }

  void _cell(LibertyCell a, LibertyCell b) {
    final name = a.name;
    final aPins = <String, LibertyPin>{for (final pin in a.pins) pin.name: pin};
    final bPins = <String, LibertyPin>{for (final pin in b.pins) pin.name: pin};
    for (final pin in a.pins) {
      if (bPins.containsKey(pin.name)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.pinRemoved,
          text: 'cell $name: ${pin.group} ${pin.name} removed',
          cell: name,
          pin: pin.name,
          oldAt: _oldAt(pin.line),
        ),
      );
    }
    for (final pin in b.pins) {
      if (aPins.containsKey(pin.name)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.pinAdded,
          text: 'cell $name: ${pin.group} ${pin.name} added',
          cell: name,
          pin: pin.name,
          newAt: _newAt(pin.line),
        ),
      );
    }
    // Each pin in both cells, followed by the pins declared inside it (a bus
    // or bundle's members) that are in both, paired by name. A member in one
    // release only is not listed: its attributes may sit on the bus group in
    // the other. A member without a direction has its group's, and a
    // member's function is compared only when both releases declare it.
    final paired = <_PinPair>[];
    for (final pa in a.pins) {
      final pb = bPins[pa.name];
      if (pb == null) continue;
      paired.add(_PinPair(pa, pb, pa.direction, pb.direction, member: false));
      final bMembers = <String, LibertyPin>{
        for (final m in pb.members) m.name: m,
      };
      for (final ma in pa.members) {
        final mb = bMembers[ma.name];
        if (mb == null) continue;
        paired.add(
          _PinPair(
            ma,
            mb,
            ma.direction ?? pa.direction,
            mb.direction ?? pb.direction,
            member: true,
          ),
        );
      }
    }
    for (final pair in paired) {
      final pa = pair.old;
      final pb = pair.now;
      if (pair.oldDirection != pair.newDirection) {
        final from = pair.oldDirection?.name ?? '(none)';
        final to = pair.newDirection?.name ?? '(none)';
        _out.add(
          LibertyChange(
            kind: LibertyChangeKind.pinDirection,
            text:
                'cell $name: direction of ${pa.group} ${pa.name} changed: '
                '$from -> $to',
            cell: name,
            pin: pa.name,
            oldText: pair.oldDirection?.name,
            newText: pair.newDirection?.name,
            oldAt: _oldAt(pa.attributeLines['direction'] ?? pa.line),
            newAt: _newAt(pb.attributeLines['direction'] ?? pb.line),
          ),
        );
      }
      if (pa.msb != pb.msb || pa.lsb != pb.lsb) {
        String range(LibertyPin pin) =>
            pin.isVector ? '[${pin.msb}:${pin.lsb}]' : 'scalar';
        _out.add(
          LibertyChange(
            kind: LibertyChangeKind.pinRange,
            text:
                'cell $name: range of ${pa.group} ${pa.name} changed: '
                '${range(pa)} -> ${range(pb)}',
            cell: name,
            pin: pa.name,
            oldText: range(pa),
            newText: range(pb),
            oldAt: _oldAt(pa.line),
            newAt: _newAt(pb.line),
          ),
        );
      }
    }
    _pgPins(a, b);
    for (final pair in paired) {
      final pa = pair.old;
      final pb = pair.now;
      final fa = pa.function;
      final fb = pb.function;
      if (fa == null && fb == null) continue;
      if (pair.member && (fa == null || fb == null)) continue;
      if (fa != null &&
          fb != null &&
          libertyFunctionsEqual(
            fa,
            fb,
            byTruthTable: options.compareFunctionsByTruthTable,
          )) {
        continue;
      }
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.function,
          text:
              'cell $name: function of ${pa.name} changed: '
              '${fa ?? '(none)'} -> ${fb ?? '(none)'}',
          cell: name,
          pin: pa.name,
          oldText: fa,
          newText: fb,
          oldAt: _oldAt(pa.attributeLines['function'] ?? pa.line),
          newAt: _newAt(pb.attributeLines['function'] ?? pb.line),
        ),
      );
    }
    final da = a.dontUse ?? false;
    final db = b.dontUse ?? false;
    if (da != db) {
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.dontUse,
          text: 'cell $name: dont_use changed: $da -> $db',
          cell: name,
          oldText: '$da',
          newText: '$db',
          oldAt: _oldAt(a.attributeLines['dont_use'] ?? a.line),
          newAt: _newAt(b.attributeLines['dont_use'] ?? b.line),
        ),
      );
    }
    _number(
      kind: LibertyChangeKind.area,
      cell: name,
      label: 'area',
      a: a.area,
      b: b.area,
      unit: null,
      note: 'area compared as written',
      oldAt: _oldAt(a.attributeLines['area'] ?? a.line),
      newAt: _newAt(b.attributeLines['area'] ?? b.line),
    );
    _leakage(a, b);
  }

  void _pgPins(LibertyCell a, LibertyCell b) {
    final name = a.name;
    final aPg = <String, LibertyPgPin>{
      for (final pg in a.pgPinDetails) pg.name: pg,
    };
    final bPg = <String, LibertyPgPin>{
      for (final pg in b.pgPinDetails) pg.name: pg,
    };
    for (final pg in a.pgPinDetails) {
      if (bPg.containsKey(pg.name)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.pgPinRemoved,
          text: 'cell $name: pg_pin ${pg.name} removed',
          cell: name,
          pin: pg.name,
          oldAt: _oldAt(pg.line),
        ),
      );
    }
    for (final pg in b.pgPinDetails) {
      if (aPg.containsKey(pg.name)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.pgPinAdded,
          text: 'cell $name: pg_pin ${pg.name} added',
          cell: name,
          pin: pg.name,
          newAt: _newAt(pg.line),
        ),
      );
    }
    for (final pa in a.pgPinDetails) {
      final pb = bPg[pa.name];
      if (pb == null || pa.pgType == pb.pgType) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.pgType,
          text:
              'cell $name: pg_type of pg_pin ${pa.name} changed: '
              '${pa.pgType ?? '(none)'} -> ${pb.pgType ?? '(none)'}',
          cell: name,
          pin: pa.name,
          oldText: pa.pgType,
          newText: pb.pgType,
          oldAt: _oldAt(pa.attributeLines['pg_type'] ?? pa.line),
          newAt: _newAt(pb.attributeLines['pg_type'] ?? pb.line),
        ),
      );
    }
  }

  /// The scale that turns [library]'s leakage numbers into watts, or `null`
  /// when they are compared as written (no unit, or normalisation off).
  double? _wattsOf(LibertyLibrary library) =>
      options.normaliseLeakageUnits ? library.leakagePowerUnitWatts : null;

  void _leakage(LibertyCell a, LibertyCell b) {
    final sa = _wattsOf(old);
    final sb = _wattsOf(now);
    final inWatts = sa != null && sb != null;
    double? scaled(double? v, double? s) =>
        v == null ? null : (inWatts ? v * (s ?? 1) : v);
    final la = a.cellLeakagePower;
    final lb = b.cellLeakagePower;
    if (la != null && lb != null) {
      _number(
        kind: LibertyChangeKind.leakage,
        cell: a.name,
        label: 'leakage',
        a: scaled(la, sa),
        b: scaled(lb, sb),
        unit: inWatts ? 'W' : null,
        note: inWatts ? null : 'compared as written: no leakage_power_unit',
        oldAt: _oldAt(a.attributeLines['cell_leakage_power'] ?? a.line),
        newAt: _newAt(b.attributeLines['cell_leakage_power'] ?? b.line),
      );
    }
    String keyOf(LibertyGroup g) =>
        'when "${g.attributes['when'] ?? ''}" related_pg_pin '
        '${g.attributes['related_pg_pin'] ?? '(none)'}';
    final ga = <String, LibertyGroup>{
      for (final g in a.leakagePowers) keyOf(g): g,
    };
    final gb = <String, LibertyGroup>{
      for (final g in b.leakagePowers) keyOf(g): g,
    };
    double? valueOf(LibertyGroup g) =>
        double.tryParse(g.attributes['value'] ?? '');
    for (final entry in ga.entries) {
      if (gb.containsKey(entry.key)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.leakageGroupRemoved,
          text: 'cell ${a.name}: leakage_power ${entry.key} removed',
          cell: a.name,
          attribute: entry.key,
          oldValue: scaled(valueOf(entry.value), sa),
          unit: inWatts ? 'W' : null,
          oldAt: _oldAt(entry.value.line),
        ),
      );
    }
    for (final entry in gb.entries) {
      if (ga.containsKey(entry.key)) continue;
      _out.add(
        LibertyChange(
          kind: LibertyChangeKind.leakageGroupAdded,
          text: 'cell ${a.name}: leakage_power ${entry.key} added',
          cell: a.name,
          attribute: entry.key,
          newValue: scaled(valueOf(entry.value), sb),
          unit: inWatts ? 'W' : null,
          newAt: _newAt(entry.value.line),
        ),
      );
    }
    for (final entry in ga.entries) {
      final other = gb[entry.key];
      if (other == null) continue;
      _number(
        kind: LibertyChangeKind.leakageGroup,
        cell: a.name,
        label: 'leakage_power ${entry.key}',
        attribute: entry.key,
        a: scaled(valueOf(entry.value), sa),
        b: scaled(valueOf(other), sb),
        unit: inWatts ? 'W' : null,
        note: inWatts ? null : 'compared as written: no leakage_power_unit',
        oldAt: _oldAt(entry.value.attributeLines['value'] ?? entry.value.line),
        newAt: _newAt(other.attributeLines['value'] ?? other.line),
      );
    }
  }

  void _number({
    required LibertyChangeKind kind,
    required String cell,
    required String label,
    required double? a,
    required double? b,
    required String? unit,
    String? note,
    String? attribute,
    LibertyPlace? oldAt,
    LibertyPlace? newAt,
  }) {
    if (a == null && b == null) return;
    if (a != null && b != null && _sameNumber(a, b)) return;
    final relative = (a == null || b == null || a == 0) ? null : (b - a) / a;
    String show(double? v) => v == null
        ? '(none)'
        : '${formatLibertyNumber(v)}${unit == null ? '' : ' $unit'}';
    final details = <String>[
      if (relative != null) formatLibertyPercent(relative),
      ?note,
    ];
    _out.add(
      LibertyChange(
        kind: kind,
        text:
            'cell $cell: $label changed: ${show(a)} -> ${show(b)}'
            '${details.isEmpty ? '' : ' (${details.join(', ')})'}',
        cell: cell,
        attribute: attribute,
        oldValue: a,
        newValue: b,
        unit: unit,
        relativeChange: relative,
        oldAt: oldAt,
        newAt: newAt,
      ),
    );
  }
}

/// One pin of a cell in both releases: a top-level pin, bus or bundle, or a
/// pin declared inside one ([member]), with the direction each has (a
/// member's own, else its group's).
class _PinPair {
  _PinPair(
    this.old,
    this.now,
    this.oldDirection,
    this.newDirection, {
    required this.member,
  });

  final LibertyPin old;
  final LibertyPin now;
  final LibertyPinDirection? oldDirection;
  final LibertyPinDirection? newDirection;
  final bool member;
}
