// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';

import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/engines/constraints/tcl_constraint_reader.dart';

// Pure Dart: no Flutter, no dart:io. The headless binary imports this.
//
// Each pin reader accepts what nextpnr's own reader accepts, at the revision
// recorded in each case's PROVENANCE.md under
// verification/fixtures/engines/constraints/captured/ (nextpnr commit
// 6b438a1c9ab83cfb872fea21d9545d7d0bb8573f):
//
// - PCF: ice40/pcf.cc `apply_pcf`
// - LPF: ecp5/lpf.cc `Arch::apply_lpf`
// - CST: himbaechel/uarch/gowin/cst.cc `GowinCstReader::run`
// - CCF: himbaechel/uarch/gatemate/ccf.cc `GateMateCCFReader::run`
//
// SDC and XDC go through the Tcl subset reader (tcl_constraint_reader.dart).
//
// A line none of them reads is reported in
// [ConstraintParseResult.unparsed], never dropped.

/// The longest line the readers look at. nextpnr reads a line of any length;
/// a constraint line that is not megabytes long is the only kind worth
/// parsing, and a bound keeps one hostile file from becoming one huge string.
const int kMaxConstraintLineLength = 65536;

/// Reads a constraint file of [format] from its [lines], one at a time.
///
/// Takes a stream so a caller reading a file never holds the whole file as
/// one string.
Future<ConstraintParseResult> parseConstraintLines(
  ConstraintFormat format,
  Stream<String> lines,
) async {
  final reader = _readerFor(format);
  var number = 0;
  await for (final line in lines) {
    number++;
    if (line.length > kMaxConstraintLineLength) {
      reader.tooLong(number);
      continue;
    }
    reader.line(line, number);
  }
  return reader.finish();
}

/// Reads [text] as a constraint file of [format].
///
/// For callers that already hold a short string (tests, messages). A file
/// goes through [parseConstraintLines].
ConstraintParseResult parseConstraintText(
  ConstraintFormat format,
  String text,
) {
  final reader = _readerFor(format);
  var number = 0;
  for (final line in const LineSplitter().convert(text)) {
    number++;
    if (line.length > kMaxConstraintLineLength) {
      reader.tooLong(number);
      continue;
    }
    reader.line(line, number);
  }
  return reader.finish();
}

ConstraintLineReader _readerFor(ConstraintFormat format) => switch (format) {
  ConstraintFormat.pcf => _PcfReader(),
  ConstraintFormat.lpf => _LpfReader(),
  ConstraintFormat.cst => _CstReader(),
  ConstraintFormat.ccf => _CcfReader(),
  ConstraintFormat.sdc || ConstraintFormat.xdc => TclConstraintReader(format),
};

/// A whitespace-delimited word and where it starts (1-based line and column).
typedef _Word = ({String text, int column, int line});

abstract class _Reader implements ConstraintLineReader {
  final List<ConstraintEntry> entries = <ConstraintEntry>[];
  final List<UnparsedConstraintLine> unparsed = <UnparsedConstraintLine>[];

  @override
  void line(String raw, int number);

  @override
  void tooLong(int number) {
    unparsed.add(
      UnparsedConstraintLine(
        line: number,
        column: 1,
        text: 'line longer than $kMaxConstraintLineLength characters',
      ),
    );
  }

  @override
  ConstraintParseResult finish() => ConstraintParseResult(
    entries: List<ConstraintEntry>.unmodifiable(entries),
    unparsed: List<UnparsedConstraintLine>.unmodifiable(unparsed),
  );

  void addUnparsed(int line, int column, String text) {
    final trimmed = text.trim();
    unparsed.add(
      UnparsedConstraintLine(
        line: line,
        column: column,
        text: trimmed.length > 80 ? '${trimmed.substring(0, 77)}...' : trimmed,
      ),
    );
  }

  /// Adds an entry for [word] naming a port, optionally placed on [pin].
  void addEntry(_Word word, String? pin) {
    final (port, bit) = splitPortBit(word.text);
    entries.add(
      ConstraintEntry(
        port: port,
        bit: bit,
        pin: pin,
        line: word.line,
        column: word.column,
      ),
    );
  }
}

// A name and its bit index are split by `splitPortBit`: nextpnr names the cell
// of a port bit `led[3]`, so the brackets are part of the name it looks up.
// Nothing is unescaped: a backslash stays in the name.

/// Splits [text] on whitespace the way `std::stringstream >>` does.
List<_Word> _words(String text, int line) {
  final out = <_Word>[];
  var start = -1;
  for (var i = 0; i <= text.length; i++) {
    final space = i == text.length || _isSpace(text.codeUnitAt(i));
    if (space) {
      if (start >= 0) {
        out.add((
          text: text.substring(start, i),
          column: start + 1,
          line: line,
        ));
        start = -1;
      }
    } else if (start < 0) {
      start = i;
    }
  }
  return out;
}

bool _isSpace(int unit) => unit == 0x20 || (unit >= 0x09 && unit <= 0x0d);

// ---------------------------------------------------------------------------
// PCF
// ---------------------------------------------------------------------------

/// iCE40 PCF. `#` starts a comment anywhere on the line. `set_io` takes
/// flags (`-pullup` and `-pullup_resistor` take a value; `-nowarn`,
/// `--warn-no-port` and any other flag stand alone), then the port and the
/// pin. `set_frequency` is read and names no port.
class _PcfReader extends _Reader {
  @override
  void line(String raw, int number) {
    final hash = raw.indexOf('#');
    final text = hash >= 0 ? raw.substring(0, hash) : raw;
    final words = _words(text, number);
    if (words.isEmpty) return;
    switch (words.first.text) {
      case 'set_io':
        var i = 1;
        while (i < words.length && words[i].text.startsWith('-')) {
          final flag = words[i].text;
          if (flag == '-pullup' || flag == '-pullup_resistor') i++;
          i++;
        }
        if (i > words.length - 2) {
          addUnparsed(number, words.first.column, text);
          return;
        }
        addEntry(words[i], words[i + 1].text);
      case 'set_frequency':
        if (words.length < 3) addUnparsed(number, words.first.column, text);
      default:
        addUnparsed(number, words.first.column, text);
    }
  }
}

// ---------------------------------------------------------------------------
// LPF
// ---------------------------------------------------------------------------

/// ECP5 LPF. Comments start at `#` or `//`. A statement runs to a `;` and may
/// span lines. `LOCATE COMP "<port>" SITE "<pin>"` places a port;
/// `IOBUF PORT "<port>" <attr>=<value>...` names one. `BLOCK`, `SYSCONFIG`
/// and `FREQUENCY` are read and name no port. Double quotes around a name are
/// removed.
class _LpfReader extends _Reader {
  final List<_Word> _statement = <_Word>[];
  int _statementLine = 0;

  @override
  void line(String raw, int number) {
    var text = raw;
    final hash = text.indexOf('#');
    if (hash >= 0) text = text.substring(0, hash);
    final slashes = text.indexOf('//');
    if (slashes >= 0) text = text.substring(0, slashes);

    var start = -1;
    void endWord(int end) {
      if (start < 0) return;
      if (_statement.isEmpty) _statementLine = number;
      _statement.add((
        text: text.substring(start, end),
        column: start + 1,
        line: number,
      ));
      start = -1;
    }

    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == 0x3b) {
        // ';' ends the word and the statement.
        endWord(i);
        _finishStatement();
      } else if (_isSpace(unit)) {
        endWord(i);
      } else if (start < 0) {
        start = i;
      }
    }
    endWord(text.length);
  }

  @override
  ConstraintParseResult finish() {
    if (_statement.isNotEmpty) {
      addUnparsed(
        _statementLine,
        _statement.first.column,
        '${_statement.map((w) => w.text).join(' ')} (no terminating ";")',
      );
      _statement.clear();
    }
    return super.finish();
  }

  /// [text] with its double quotes removed, or `null` when it opens a quote
  /// it does not close (nextpnr: "expected '"' at end of string").
  static String? _unquote(String text) {
    if (!text.startsWith('"')) return text;
    if (text.length < 2 || !text.endsWith('"')) return null;
    return text.substring(1, text.length - 1);
  }

  /// The port name [unquoted] as a word positioned at the first character of
  /// the name, inside the quotes when it had them.
  static _Word _nameWord(_Word written, String unquoted) => (
    text: unquoted,
    column: written.column + (written.text.startsWith('"') ? 1 : 0),
    line: written.line,
  );

  void _finishStatement() {
    final words = List<_Word>.of(_statement);
    _statement.clear();
    if (words.isEmpty) return;
    final text = words.map((w) => w.text).join(' ');
    final line = _statementLine;
    switch (words.first.text) {
      case 'LOCATE':
        if (words.length != 5 ||
            words[1].text != 'COMP' ||
            words[3].text != 'SITE') {
          addUnparsed(line, words.first.column, text);
          return;
        }
        final port = _unquote(words[2].text);
        final pin = _unquote(words[4].text);
        if (port == null || port.isEmpty || pin == null) {
          addUnparsed(line, words.first.column, text);
          return;
        }
        addEntry(_nameWord(words[2], port), pin);
      case 'IOBUF':
        if (words.length < 3 || words[1].text != 'PORT') {
          addUnparsed(line, words.first.column, text);
          return;
        }
        final port = _unquote(words[2].text);
        if (port == null || port.isEmpty) {
          addUnparsed(line, words.first.column, text);
          return;
        }
        addEntry(_nameWord(words[2], port), null);
      case 'BLOCK' || 'SYSCONFIG' || 'FREQUENCY':
        break;
      default:
        addUnparsed(line, words.first.column, text);
    }
  }
}

// ---------------------------------------------------------------------------
// CST
// ---------------------------------------------------------------------------

/// Gowin CST. One statement per line, starting in column 1: nextpnr matches
/// each whole line against a fixed set of forms. `IO_LOC "<port>" <pin>;`
/// places a port (a second, comma-separated pin is a differential pair's
/// other half and is not read here); `IO_PORT "<port>" <attr>=<value>...;`
/// names one. `INS_LOC`, `CLOCK_LOC` and `USE_ADC_SRC` are read and name no
/// port. A line starting `//` is a comment.
class _CstReader extends _Reader {
  static final RegExp _ioLoc = RegExp(
    '^IO_LOC +"([^"]+)" +([^ ,;]+)(, *[^ ;]+)? *;',
  );
  static final RegExp _ioPort = RegExp('^IO_PORT +"([^"]+)" +([^;]+;)');
  static final RegExp _insLoc = RegExp(
    r'^INS_LOC +"([^"]+)" +(R[0-9]+C[0-9]+\[[0-9]\]\[[AB]\] *;|'
    r'(TOP|RIGHT|BOTTOM|LEFT)SIDE\[[01]\] *;*)',
  );
  static final RegExp _clockLoc = RegExp(
    r'^CLOCK_LOC +"([^"]+)" +BUF[GS](\[[0-7]\])?[^;]*;',
  );
  static final RegExp _adcSrc = RegExp(
    '^USE_ADC_SRC +bus[0-9] +IO[TRBL][0-9]+ *;',
  );

  @override
  void line(String raw, int number) {
    final text = raw.trimRight();
    if (text.isEmpty) return;

    final ioLoc = _ioLoc.firstMatch(text);
    if (ioLoc != null) {
      addEntry((
        text: ioLoc.group(1)!,
        column: text.indexOf('"') + 2,
        line: number,
      ), ioLoc.group(2));
      return;
    }
    final ioPort = _ioPort.firstMatch(text);
    if (ioPort != null) {
      addEntry((
        text: ioPort.group(1)!,
        column: text.indexOf('"') + 2,
        line: number,
      ), null);
      return;
    }
    if (_insLoc.hasMatch(text) ||
        _clockLoc.hasMatch(text) ||
        _adcSrc.hasMatch(text)) {
      return;
    }
    if (text.startsWith('//')) return;
    addUnparsed(number, 1, text);
  }
}

// ---------------------------------------------------------------------------
// CCF
// ---------------------------------------------------------------------------

/// Cologne Chip GateMate CCF, as nextpnr-himbaechel's `GateMateCCFReader`
/// reads it. `//` and `#` start a comment. Lines are joined with nothing
/// between them until a `;` ends a statement. A statement is `|`-separated:
/// its first part is a type, a quoted name and up to three more words that
/// are joined into the first parameter (`Loc = "IO_SB_A8"`); the rest are
/// `NAME=VALUE` parameters. `Net`, `Pin_in`, `Pin_out` and `Pin_inout` name a
/// port, placed on the pin its `LOC` gives; `default_GPIO` sets defaults and
/// names none. Lines between `start floorplanning` and `end floorplanning`
/// place regions, not ports, and are skipped as nextpnr reads them.
class _CcfReader extends _Reader {
  /// The parameter names nextpnr's `parse_params` accepts; any other is an
  /// error there.
  static const Set<String> _parameters = <String>{
    'LOC',
    'DIE',
    'SCHMITT_TRIGGER',
    'PULLUP',
    'PULLDOWN',
    'KEEPER',
    'FF_IBF',
    'FF_OBF',
    'LVDS_BOOST',
    'LVDS_RTERM',
    'SLEW',
    'DRIVE',
    'DELAY_IBF',
    'DELAY_OBF',
  };

  /// Parameters that must have a value; nextpnr defaults any other to `1`.
  static const Set<String> _needsValue = <String>{
    'LOC',
    'DRIVE',
    'DELAY_IBF',
    'DELAY_OBF',
    'DIE',
  };

  final StringBuffer _buffer = StringBuffer();

  /// Where each line joined into [_buffer] starts: its offset in the whole
  /// joined text and its line number.
  final List<(int, int)> _segments = <(int, int)>[];

  /// How much of the joined text earlier statements used.
  int _consumed = 0;
  bool _floorplanning = false;

  @override
  void line(String raw, int number) {
    var text = raw;
    final slashes = text.indexOf('//');
    if (slashes >= 0) text = text.substring(0, slashes);
    final hash = text.indexOf('#');
    if (hash >= 0) text = text.substring(0, hash);
    if (text.trim().isEmpty) return;

    final lower = text.toLowerCase();
    if (lower.contains('start floorplanning')) {
      _floorplanning = true;
      _reset();
      return;
    }
    if (lower.contains('end floorplanning')) {
      _floorplanning = false;
      _reset();
      return;
    }
    if (_floorplanning) {
      _reset();
      return;
    }

    _segments.add((_consumed + _buffer.length, number));
    _buffer.write(text);
    var pending = _buffer.toString();
    var semicolon = pending.indexOf(';');
    while (semicolon >= 0) {
      _statement(pending.substring(0, semicolon), _consumed);
      _consumed += semicolon + 1;
      pending = pending.substring(semicolon + 1);
      semicolon = pending.indexOf(';');
    }
    _buffer
      ..clear()
      ..write(pending);
  }

  void _reset() {
    _consumed += _buffer.length;
    _buffer.clear();
  }

  @override
  ConstraintParseResult finish() {
    final rest = _buffer.toString();
    if (rest.trim().isNotEmpty) {
      final (line, column) = _at(_consumed + _firstNonSpace(rest));
      addUnparsed(line, column, '$rest (no terminating ";")');
      _buffer.clear();
    }
    return super.finish();
  }

  static int _firstNonSpace(String text) {
    for (var i = 0; i < text.length; i++) {
      if (!_isSpace(text.codeUnitAt(i))) return i;
    }
    return 0;
  }

  /// The line and column of offset [at] in the joined text.
  (int, int) _at(int at) {
    var segment = _segments.isEmpty ? (0, 1) : _segments.first;
    for (final s in _segments) {
      if (s.$1 <= at) segment = s;
    }
    return (segment.$2, at - segment.$1 + 1);
  }

  void _statement(String content, int offset) {
    final (line, column) = _at(offset + _firstNonSpace(content));
    void unparsed() => addUnparsed(line, column, '$content;');

    final params = content.split('|');
    final words = _words(params.first, line);
    if (words.isEmpty) {
      unparsed();
      return;
    }
    final type = words.first.text.toLowerCase();
    switch (type) {
      case 'default_gpio':
        if (words.length != 1 || !_paramsValid(params.sublist(1))) unparsed();
      case 'net' || 'pin_in' || 'pin_out' || 'pin_inout':
        if (words.length < 3 || words.length > 5) {
          unparsed();
          return;
        }
        final written = words[1].text;
        final quoted = written.startsWith('"');
        if (quoted && (written.length < 2 || !written.endsWith('"'))) {
          unparsed();
          return;
        }
        final name = quoted
            ? written.substring(1, written.length - 1)
            : written;
        // The words after the name are joined with nothing between them, as
        // nextpnr's stringstream does, into the first parameter.
        final first = words.sublist(2).map((w) => w.text).join();
        final all = [first, ...params.sublist(1)];
        if (!_paramsValid(all)) {
          unparsed();
          return;
        }
        final (nameLine, nameColumn) = _at(
          offset + words[1].column - 1 + (quoted ? 1 : 0),
        );
        addEntry((text: name, column: nameColumn, line: nameLine), _loc(all));
      case 'start' || 'end':
        if (words.length < 2 ||
            words[1].text.toLowerCase() != 'floorplanning') {
          unparsed();
        }
      default:
        unparsed();
    }
  }

  /// Whether every parameter has a name nextpnr knows, and a value where it
  /// needs one.
  static bool _paramsValid(List<String> params) {
    for (final param in params) {
      final parts = param.split('=');
      final name = parts.first.trim().toUpperCase();
      if (!_parameters.contains(name)) return false;
      if (parts.length != 2) {
        if (_needsValue.contains(name)) return false;
        continue;
      }
      if (parts[1].isEmpty) return false;
      if (parts[1].startsWith('"') &&
          (parts[1].length < 2 || !parts[1].endsWith('"'))) {
        return false;
      }
    }
    return true;
  }

  /// The pin `LOC` gives, upper case as nextpnr compares it, or `null`.
  static String? _loc(List<String> params) {
    String? pin;
    for (final param in params) {
      final parts = param.split('=');
      if (parts.length != 2) continue;
      if (parts.first.trim().toUpperCase() != 'LOC') continue;
      var value = parts[1];
      if (value.startsWith('"')) value = value.substring(1, value.length - 1);
      pin = value.trim().toUpperCase();
    }
    return pin;
  }
}
