// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show File;

import 'package:crux_liberty/crux_liberty.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/yosys/yosys_json_pull_reader.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Local ids of the `gatelevel` engine's rules, as
/// `lib/data/rules/gatelevel.json` lists them.
abstract final class GateLevelRules {
  /// Yosys rejected the netlist because it connects pins the Liberty black
  /// boxes lack: power and ground pins.
  static const String poweredNetlist = 'powered-netlist';

  /// Any other reason the netlist could not be checked.
  static const String elaborationFailed = 'elaboration-failed';

  /// An instance of a cell marked `dont_use`, or named by a project list.
  static const String dontUseInstance = 'dont-use-instance';

  /// A cell input tied straight to a constant.
  static const String inputTiedToConstant = 'input-tied-to-constant';

  /// A cell input tied straight to a supply net.
  static const String inputTiedToSupplyNet = 'input-tied-to-supply-net';

  /// A cell input left out, connected to nothing, or driven by `x`/`z`.
  static const String floatingInput = 'floating-input';

  /// Every rule, in the order `gatelevel.json` lists them.
  static const List<String> all = <String>[
    poweredNetlist,
    elaborationFailed,
    dontUseInstance,
    inputTiedToConstant,
    inputTiedToSupplyNet,
    floatingInput,
  ];
}

/// One finding of the gate-level checks, before it becomes a `Violation`.
///
/// Plain data, so a run computed on another isolate can be sent back. A
/// finding about an instance carries the instance's Yosys `src` attribute
/// in [src]; one about an input file carries [file] and [line].
@immutable
class GateLevelFinding {
  /// Creates a finding.
  const GateLevelFinding({
    required this.ruleId,
    required this.severity,
    required this.message,
    this.src,
    this.file,
    this.line,
    this.instance,
    this.cell,
    this.pin,
    this.net,
    this.analysisFailed = false,
  });

  /// The local rule id (one of [GateLevelRules.all]).
  final String ruleId;

  /// The rule's default severity.
  final Severity severity;

  /// One or two sentences for a person.
  final String message;

  /// The instance's Yosys `src` attribute (`file:line.col-line.col`), as
  /// written, or `null`.
  final String? src;

  /// The file the finding is about, when it is not an instance (an input
  /// file that cannot be read).
  final String? file;

  /// The 1-based line in [file].
  final int? line;

  /// The flattened hierarchical instance path (`u_leaf.u_inv`).
  final String? instance;

  /// The Liberty cell of [instance].
  final String? cell;

  /// The input pin, for an input finding.
  final String? pin;

  /// The supply net, for `input-tied-to-supply-net`.
  final String? net;

  /// Whether the finding says the checks did not run, which is never the
  /// same as a pass.
  final bool analysisFailed;

  @override
  String toString() => 'GateLevelFinding($ruleId ${instance ?? file ?? ''})';
}

/// The decisions a deliberately broken variant of the checks turns off, for
/// the mutation proof (`test/services/engines/gatelevel/
/// gate_level_mutation_test.dart`). Every caller but that test uses the
/// default, in which every decision is on.
@immutable
class GateLevelCheckOptions {
  /// Every decision on.
  const GateLevelCheckOptions({
    this.exemptCellsWithoutOutputs = true,
    this.undefinedBitsFloat = true,
    this.matchEveryNameOfBit = true,
    this.exactSupplyNames = true,
    this.exemptTieCells = true,
    this.flatten = true,
  });

  /// A `dont_use` cell with no output pin (fill, decap, tap, antenna) is
  /// not reported: place and route inserts it on purpose.
  final bool exemptCellsWithoutOutputs;

  /// An input driven by an `x` or `z` bit is floating.
  final bool undefinedBitsFloat;

  /// A bit is a supply net when any of its names is a supply name, not only
  /// the first.
  final bool matchEveryNameOfBit;

  /// Supply names match a net name exactly (`VPWR_EN` is not `VPWR`).
  final bool exactSupplyNames;

  /// The inputs of a tie cell (a constant output function, or named by the
  /// project's `tieCells`) may be tied to a constant or a supply net.
  final bool exemptTieCells;

  /// The engine flattens the design before the checks, so an instance below
  /// the top is checked with the constants its parent passes down.
  final bool flatten;
}

/// `*` and `?` name patterns, matched exactly and case-sensitively against
/// a whole name.
@immutable
class NamePatterns {
  /// Patterns from [patterns]; an empty or blank entry matches nothing.
  NamePatterns(Iterable<String> patterns)
    : _patterns = <(String, RegExp?)>[
        for (final raw in patterns)
          if (raw.trim().isNotEmpty) (raw.trim(), _compile(raw.trim())),
      ];

  /// No pattern.
  const NamePatterns.none() : _patterns = const <(String, RegExp?)>[];

  final List<(String, RegExp?)> _patterns;

  /// Whether no pattern was given.
  bool get isEmpty => _patterns.isEmpty;

  /// The first pattern [name] matches, or `null`.
  String? firstMatch(String name) {
    for (final (pattern, regex) in _patterns) {
      if (regex == null ? pattern == name : regex.hasMatch(name)) {
        return pattern;
      }
    }
    return null;
  }

  /// Whether [name] matches any pattern.
  bool matches(String name) => firstMatch(name) != null;

  /// A literal pattern stays a string compare; a glob becomes an anchored
  /// expression.
  static RegExp? _compile(String pattern) {
    if (!pattern.contains('*') && !pattern.contains('?')) return null;
    final out = StringBuffer('^');
    for (final unit in pattern.split('')) {
      out.write(switch (unit) {
        '*' => '.*',
        '?' => '.',
        _ => RegExp.escape(unit),
      });
    }
    out.write(r'$');
    return RegExp(out.toString());
  }
}

/// The names of a cell list file (sky130's `drc_exclude.cells` format):
/// one or more names per line, `#` to the end of a line a comment.
List<String> parseCellList(String text) => <String>[
  for (final line in text.split(RegExp(r'\r?\n')))
    ...line
        .split('#')
        .first
        .trim()
        .split(RegExp(r'\s+'))
        .where((n) => n.isNotEmpty),
];

/// One project cell list, read: its file and its names.
@immutable
class GateLevelCellList {
  /// A list read from [file].
  GateLevelCellList(this.file, List<String> names)
    : patterns = NamePatterns(names);

  /// The list file, as given.
  final String file;

  /// Its names and globs.
  final NamePatterns patterns;
}

/// The project inputs of the gate-level checks.
@immutable
class GateLevelInputs {
  /// Creates the inputs.
  GateLevelInputs({
    this.dontUseLists = const <GateLevelCellList>[],
    Iterable<String> tieCells = const <String>[],
    Iterable<String> supplyNets = const <String>[],
  }) : tieCells = NamePatterns(tieCells),
       supplyNets = NamePatterns(supplyNets);

  /// The project's `dontUseCellLists` and `--dont-use-list` files, read.
  final List<GateLevelCellList> dontUseLists;

  /// The project's `tieCells` and `--tie-cell` names.
  final NamePatterns tieCells;

  /// The project's `supplyNets` and `--supply-net` names.
  final NamePatterns supplyNets;
}

/// What the checks need to know about one Liberty cell.
@immutable
class GateLevelCell {
  /// Creates a cell.
  const GateLevelCell({
    required this.name,
    required this.inputs,
    required this.hasOutput,
    required this.constantOutput,
    required this.dontUseFile,
    this.pgPins = const <String>{},
  });

  /// The cell name.
  final String name;

  /// Its input pins and buses, in declaration order (no `pg_pin`, no
  /// internal pin).
  final List<String> inputs;

  /// Whether it has an output or inout pin, so it can change logic.
  final bool hasOutput;

  /// Whether one of its outputs is the constant `0` or `1`: a tie cell.
  final bool constantOutput;

  /// The first Liberty file that marks it `dont_use : true`, or `null`.
  final String? dontUseFile;

  /// Its `pg_pin` names, which Yosys does not make ports of the black box.
  final Set<String> pgPins;
}

/// The Liberty cells of a run, as the gate-level checks read them.
@immutable
class GateLevelLibrary {
  /// Creates the library.
  const GateLevelLibrary({required this.cells, required this.pgPinNames});

  /// Every cell by name.
  final Map<String, GateLevelCell> cells;

  /// Every `pg_pin` name any cell declares: the supply names a library
  /// gives.
  final Set<String> pgPinNames;

  /// The cells that are tie cells by their function, sorted.
  List<String> get tieCellNames => <String>[
    for (final cell in cells.values)
      if (cell.constantOutput) cell.name,
  ]..sort();
}

/// Builds the [GateLevelLibrary] of [groups]: group name to its corners'
/// libraries in order.
///
/// A cell's interface comes from the first library of its group that
/// declares it, and from the first group when two groups declare it;
/// `dont_use` counts when any corner of any group sets it.
GateLevelLibrary buildGateLevelLibrary(
  Map<String, List<LibertyLibrary>> groups,
) {
  final cells = <String, GateLevelCell>{};
  final dontUse = <String, String>{};
  final pgPins = <String>{};
  for (final libraries in groups.values) {
    for (final library in libraries) {
      for (final cell in library.cells) {
        pgPins.addAll(cell.pgPins.keys);
        if (cell.dontUse ?? false) {
          dontUse.putIfAbsent(cell.name, () => library.path);
        }
        cells.putIfAbsent(cell.name, () => _interfaceOf(cell));
      }
    }
  }
  return GateLevelLibrary(
    cells: <String, GateLevelCell>{
      for (final entry in cells.entries)
        entry.key: GateLevelCell(
          name: entry.value.name,
          inputs: entry.value.inputs,
          hasOutput: entry.value.hasOutput,
          constantOutput: entry.value.constantOutput,
          dontUseFile: dontUse[entry.key],
          pgPins: entry.value.pgPins,
        ),
    },
    pgPinNames: pgPins,
  );
}

GateLevelCell _interfaceOf(LibertyCell cell) {
  final inputs = <String>[];
  var hasOutput = false;
  var constant = false;
  for (final pin in cell.pins) {
    // A bundle's members are pins of their own in Yosys's black box; the
    // bundle name is not a port, so it is not checked as one.
    if (pin.group == 'bundle') continue;
    if (cell.pgPins.containsKey(pin.name)) continue;
    switch (pin.direction) {
      case LibertyPinDirection.input:
        inputs.add(pin.name);
      case LibertyPinDirection.output:
        hasOutput = true;
        final expression = pin.functionExpression;
        if (expression != null && expression.variables.isEmpty) {
          constant = true;
        }
      case LibertyPinDirection.inout:
        hasOutput = true;
      case LibertyPinDirection.internal || null:
        break;
    }
  }
  return GateLevelCell(
    name: cell.name,
    inputs: List<String>.unmodifiable(inputs),
    hasOutput: hasOutput,
    constantOutput: constant,
    dontUseFile: null,
    pgPins: Set<String>.unmodifiable(cell.pgPins.keys),
  );
}

/// One power or ground pin connection Yosys refused.
typedef PoweredConnection = ({String instance, String cell, String pin});

/// Yosys's `hierarchy -check` refusal of a port a module lacks, in every
/// release's spelling (older ones escape names with a backslash).
final RegExp _missingPort = RegExp(
  r"Module `\\?([^']+)' referenced in module `\\?[^']*' in cell "
  r"`\\?([^']*)' does not have a port named '\\?([^']+)'",
);

/// The connections a failed elaboration's [stderr] refused because they
/// name a `pg_pin` of a Liberty cell of [library]: a powered netlist, which
/// Yosys cannot read over Liberty black boxes. Empty when the failure is
/// anything else, a port the cell does not have at all included.
List<PoweredConnection> poweredConnectionsIn(
  String stderr,
  GateLevelLibrary library,
) => <PoweredConnection>[
  for (final match in _missingPort.allMatches(stderr))
    if (library.cells[match.group(1)!]?.pgPins.contains(match.group(3)) ??
        false)
      (instance: match.group(2)!, cell: match.group(1)!, pin: match.group(3)!),
];

/// Runs a body over the chunks of one netlist document, opening and closing
/// whatever holds it: [readJsonFile] or [readJsonString].
typedef JsonDocumentReader = void Function(void Function(JsonChunks) body);

/// A [JsonDocumentReader] over the file at [path], opened for each pass and
/// closed after it.
JsonDocumentReader readJsonFile(String path) => (body) {
  final handle = File(path).openSync();
  try {
    body(FileJsonChunks(handle));
  } finally {
    handle.closeSync();
  }
};

/// A [JsonDocumentReader] over a document already in memory.
JsonDocumentReader readJsonString(String json) =>
    (body) => body(StringJsonChunks(json));

/// Checks the flattened Yosys `write_json` netlist that [read] streams,
/// against [library] and [inputs].
///
/// The document is walked twice, a chunk at a time, and never held: once
/// for the top module's net names (which Yosys writes after the cells) to
/// learn which bits are supply nets, once for its cells. Only findings are
/// kept, so a netlist of millions of cells costs the memory of one cell at a
/// time plus the supply bits.
///
/// The module checked is [topModule] when the document has it, otherwise
/// the one Yosys marked `top`. Returns one `elaboration-failed` finding,
/// analysis failed, when there is neither, and lets a [FormatException]
/// from a malformed document propagate.
///
/// Only instances of a Liberty cell are checked: an instance of a type that
/// starts with `$` (`$scopeinfo`, or a Yosys cell in a mixed design) or of
/// a module the sources define is left alone, so RTL with a few hand-placed
/// cells is checked on those cells only.
List<GateLevelFinding> checkGateLevelNetlist({
  required JsonDocumentReader read,
  required GateLevelLibrary library,
  required GateLevelInputs inputs,
  String? topModule,
  GateLevelCheckOptions options = const GateLevelCheckOptions(),
}) {
  final supplyNames = <String>{...library.pgPinNames};
  bool isSupplyName(String name) {
    if (inputs.supplyNets.matches(name)) return true;
    if (options.exactSupplyNames) return supplyNames.contains(name);
    return supplyNames.any(name.startsWith);
  }

  String? supplyNameOf(String netName) {
    if (isSupplyName(netName)) return netName;
    // A net of a flattened instance is named `u_leaf.VDD`.
    final dot = netName.lastIndexOf('.');
    if (dot >= 0 && dot < netName.length - 1) {
      final last = netName.substring(dot + 1);
      if (isSupplyName(last)) return last;
    }
    return null;
  }

  _Top? top;
  read((chunks) {
    top = _TopScan(chunks, topModule, supplyNameOf, options).scan();
  });
  final found = top;
  if (found == null) {
    return <GateLevelFinding>[
      GateLevelFinding(
        ruleId: GateLevelRules.elaborationFailed,
        severity: Severity.error,
        message:
            'Gate-level checks did not run: the elaborated netlist has no top '
            'module${topModule == null ? '' : ' named `$topModule`'}.',
        analysisFailed: true,
      ),
    ];
  }
  var findings = const <GateLevelFinding>[];
  read((chunks) {
    findings = _CellScan(
      chunks,
      module: found.name,
      supplyBits: found.supplyBits,
      library: library,
      inputs: inputs,
      options: options,
    ).scan();
  });
  return findings;
}

/// The module to check and its supply bits.
class _Top {
  _Top(this.name, this.supplyBits);

  final String name;

  /// Net bit id to the supply name it carries.
  final Map<int, String> supplyBits;
}

/// The first pass: which module is the top, and which of its bits are
/// supply nets.
class _TopScan {
  _TopScan(this._chunks, this._topModule, this._supplyNameOf, this._options);

  final JsonChunks _chunks;
  final String? _topModule;
  final String? Function(String name) _supplyNameOf;
  final GateLevelCheckOptions _options;

  _Top? scan() {
    final json = JsonPullReader(_chunks);
    _Top? named;
    _Top? marked;
    json.readObject((key) {
      if (key != 'modules') {
        json.skipValue();
        return;
      }
      json.readObject((name) {
        final wantedByName = name == _topModule;
        if (!wantedByName && marked != null) {
          json.skipValue();
          return;
        }
        final read = _readModule(json, name, byName: wantedByName);
        if (read == null) return;
        if (wantedByName) {
          named = read;
        } else {
          marked ??= read;
        }
      });
    });
    json.expectEnd();
    return named ?? marked;
  }

  /// Reads module [name] when it is wanted: by name, or by its `top`
  /// attribute (which Yosys writes first) on a module that is no black box.
  _Top? _readModule(JsonPullReader json, String name, {required bool byName}) {
    var wanted = byName ? true : null;
    final supplyBits = <int, String>{};
    json.readObject((key) {
      if (wanted == false) {
        json.skipValue();
        return;
      }
      switch (key) {
        case 'attributes':
          final attributes = <String, String>{};
          json.readObject((a) => attributes[a] = json.readScalarAsString());
          wanted ??=
              _isSet(attributes['top']) && !_isSet(attributes['blackbox']);
        case 'netnames':
          json.readObject((net) {
            final supply = _supplyNameOf(net);
            json.readObject((field) {
              if (field != 'bits') {
                json.skipValue();
                return;
              }
              json.readArray(() {
                final bit = json.readScalar();
                if (bit is! int) return;
                if (_options.matchEveryNameOfBit) {
                  if (supply != null) supplyBits.putIfAbsent(bit, () => supply);
                } else {
                  // The broken variant: a bit is known by its first name only.
                  supplyBits.putIfAbsent(bit, () => supply ?? '');
                }
              });
            });
          });
        default:
          json.skipValue();
      }
    });
    if (wanted != true) return null;
    supplyBits.removeWhere((_, name) => name.isEmpty);
    return _Top(name, supplyBits);
  }
}

/// The second pass: every cell of the top module.
class _CellScan {
  _CellScan(
    this._chunks, {
    required this.module,
    required this.supplyBits,
    required this.library,
    required this.inputs,
    required this.options,
  });

  final JsonChunks _chunks;
  final String module;
  final Map<int, String> supplyBits;
  final GateLevelLibrary library;
  final GateLevelInputs inputs;
  final GateLevelCheckOptions options;
  final List<GateLevelFinding> _out = <GateLevelFinding>[];
  late final List<String> _tieNames = library.tieCellNames;

  List<GateLevelFinding> scan() {
    final json = JsonPullReader(_chunks);
    var done = false;
    json.readObject((key) {
      if (key != 'modules' || done) {
        json.skipValue();
        return;
      }
      json.readObject((name) {
        if (name != module || done) {
          json.skipValue();
          return;
        }
        done = true;
        json.readObject((field) {
          if (field != 'cells') {
            json.skipValue();
            return;
          }
          json.readObject((instance) => _readCell(json, instance));
        });
      });
    });
    json.expectEnd();
    return _out;
  }

  void _readCell(JsonPullReader json, String instance) {
    String? type;
    String? src;
    Map<String, List<Object?>>? connections;
    json.readObject((key) {
      switch (key) {
        case 'type':
          type = json.readString();
        case 'attributes':
          json.readObject((a) {
            if (a == 'src') {
              src = json.readScalarAsString();
            } else {
              json.skipValue();
            }
          });
        case 'connections':
          final read = <String, List<Object?>>{};
          json.readObject((port) {
            final bits = <Object?>[];
            json.readArray(() => bits.add(json.readScalar()));
            read[port] = bits;
          });
          connections = read;
        default:
          json.skipValue();
      }
    });
    final cellType = type;
    if (cellType == null || cellType.startsWith(r'$')) return;
    final cell = library.cells[cellType];
    if (cell == null) return;
    _check(
      instance,
      cell,
      src,
      connections ?? const <String, List<Object?>>{},
    );
  }

  void _check(
    String instance,
    GateLevelCell cell,
    String? src,
    Map<String, List<Object?>> connections,
  ) {
    _dontUse(instance, cell, src);
    final isTie =
        options.exemptTieCells &&
        (cell.constantOutput || inputs.tieCells.matches(cell.name));
    for (final pin in cell.inputs) {
      final bits = connections[pin];
      final floating = _floatingReason(bits);
      if (floating != null) {
        _out.add(
          GateLevelFinding(
            ruleId: GateLevelRules.floatingInput,
            severity: Severity.error,
            message:
                'Input `$pin` of `$instance` (`${cell.name}`) $floating, so '
                'its value is undefined.',
            src: src,
            instance: instance,
            cell: cell.name,
            pin: pin,
          ),
        );
        continue;
      }
      if (isTie) continue;
      final constants = <String>[
        for (final bit in bits!)
          if (bit == '0' || bit == '1') bit! as String,
      ];
      if (constants.isNotEmpty) {
        final value = constants.toSet().length == 1
            ? 'constant ${constants.first}'
            : 'constants';
        _out.add(
          GateLevelFinding(
            ruleId: GateLevelRules.inputTiedToConstant,
            severity: Severity.warning,
            message:
                'Input `$pin` of `$instance` (`${cell.name}`) is tied straight '
                'to $value instead of through a tie cell'
                '${_tieHint()}.',
            src: src,
            instance: instance,
            cell: cell.name,
            pin: pin,
          ),
        );
        continue;
      }
      String? supply;
      for (final bit in bits) {
        if (bit is int) {
          supply = supplyBits[bit];
          if (supply != null) break;
        }
      }
      if (supply != null) {
        _out.add(
          GateLevelFinding(
            ruleId: GateLevelRules.inputTiedToSupplyNet,
            severity: Severity.warning,
            message:
                'Input `$pin` of `$instance` (`${cell.name}`) is tied straight '
                'to the supply net `$supply` instead of through a tie cell'
                '${_tieHint()}.',
            src: src,
            instance: instance,
            cell: cell.name,
            pin: pin,
            net: supply,
          ),
        );
      }
    }
  }

  void _dontUse(String instance, GateLevelCell cell, String? src) {
    if (options.exemptCellsWithoutOutputs && !cell.hasOutput) return;
    final String why;
    if (cell.dontUseFile case final String file) {
      why = 'marked dont_use in ${p.basename(file)}';
    } else {
      String? listed;
      for (final list in inputs.dontUseLists) {
        final pattern = list.patterns.firstMatch(cell.name);
        if (pattern != null) {
          listed = pattern == cell.name
              ? 'listed in ${p.basename(list.file)}'
              : 'matched by `$pattern` in ${p.basename(list.file)}';
          break;
        }
      }
      if (listed == null) return;
      why = listed;
    }
    _out.add(
      GateLevelFinding(
        ruleId: GateLevelRules.dontUseInstance,
        severity: Severity.warning,
        message: 'Instance `$instance` is a `${cell.name}`, a cell $why.',
        src: src,
        instance: instance,
        cell: cell.name,
      ),
    );
  }

  /// Why the input connected to [bits] floats, or `null` when it does not.
  String? _floatingReason(List<Object?>? bits) {
    if (bits == null) return 'is not connected: the instance leaves it out';
    if (bits.isEmpty) return 'is connected to nothing';
    if (!options.undefinedBitsFloat) return null;
    for (final bit in bits) {
      if (bit == 'x') return 'is driven by an undefined value (x)';
      if (bit == 'z') return 'is driven by high impedance (z)';
    }
    return null;
  }

  String _tieHint() {
    if (_tieNames.isEmpty) return '';
    final shown = _tieNames.take(4).join(', ');
    return ' (the library has $shown)';
  }
}

/// The `top` / `blackbox` attribute test: set when any digit is not `0`.
bool _isSet(String? raw) {
  if (raw == null || raw.isEmpty) return false;
  for (final code in raw.codeUnits) {
    if (code != 0x30) return true;
  }
  return false;
}
