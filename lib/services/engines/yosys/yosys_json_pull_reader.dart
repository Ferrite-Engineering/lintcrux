// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io' show RandomAccessFile;
import 'dart:typed_data';

// The streaming JSON reader the engines that read a Yosys `write_json`
// document share (`CdcNetlistReader`, `InitialValueReader`). A flattened
// SoC netlist runs to hundreds of megabytes; decoding it with `jsonDecode`
// builds a tree several times that size before anything is read, so each
// reader walks the bytes once and keeps only what it uses.

/// A source of document bytes, one chunk at a time.
abstract class JsonChunks {
  /// The next chunk, or `null` at the end of the document. A returned chunk
  /// is valid until the next call.
  Uint8List? next();
}

/// The chunks of an open file, read 1 MiB at a time.
class FileJsonChunks implements JsonChunks {
  /// Reads [_file] from its current position.
  FileJsonChunks(this._file);

  static const int _size = 1 << 20;

  final RandomAccessFile _file;
  final Uint8List _buffer = Uint8List(_size);

  @override
  Uint8List? next() {
    final n = _file.readIntoSync(_buffer);
    if (n <= 0) return null;
    return Uint8List.sublistView(_buffer, 0, n);
  }
}

/// The UTF-8 bytes of a string already in memory, encoded a slice at a
/// time so no second full-size copy is made.
class StringJsonChunks implements JsonChunks {
  /// Reads [_source].
  StringJsonChunks(this._source);

  static const int _size = 1 << 18;

  final String _source;
  int _offset = 0;

  @override
  Uint8List? next() {
    if (_offset >= _source.length) return null;
    var end = _offset + _size;
    if (end >= _source.length) {
      end = _source.length;
    } else if (_isHighSurrogate(_source.codeUnitAt(end - 1))) {
      // Never split a surrogate pair across two slices: each half would
      // encode as a replacement character.
      end--;
    }
    final slice = _source.substring(_offset, end);
    _offset = end;
    return utf8.encode(slice);
  }

  static bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
}

/// A pull reader over JSON bytes: the caller says what it expects next and
/// the reader consumes exactly that, so nothing is decoded that is not used.
class JsonPullReader {
  /// Reads the document [_chunks] yields.
  JsonPullReader(this._chunks);

  final JsonChunks _chunks;
  Uint8List _buffer = Uint8List(0);
  int _pos = 0;
  bool _done = false;

  /// Scratch space for string bytes.
  Uint8List _scratch = Uint8List(256);

  static const int _quote = 0x22;
  static const int _backslash = 0x5C;
  static const int _comma = 0x2C;
  static const int _colon = 0x3A;
  static const int _openBrace = 0x7B;
  static const int _closeBrace = 0x7D;
  static const int _openBracket = 0x5B;
  static const int _closeBracket = 0x5D;

  /// The next byte without consuming it, or -1 at the end.
  int _peekRaw() {
    if (_pos < _buffer.length) return _buffer[_pos];
    if (_done) return -1;
    final next = _chunks.next();
    if (next == null) {
      _done = true;
      _buffer = Uint8List(0);
      _pos = 0;
      return -1;
    }
    _buffer = next;
    _pos = 0;
    return _peekRaw();
  }

  /// The next byte that is not whitespace, not consumed, or -1 at the end.
  int _peek() {
    for (;;) {
      final c = _peekRaw();
      if (c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09) {
        _pos++;
        continue;
      }
      return c;
    }
  }

  int _take() {
    final c = _peekRaw();
    if (c < 0) throw const FormatException('Unexpected end of JSON input');
    _pos++;
    return c;
  }

  void _expect(int expected) {
    final c = _peek();
    if (c != expected) {
      throw FormatException(
        'Expected "${String.fromCharCode(expected)}" but found '
        '${_describe(c)} in JSON input',
      );
    }
    _pos++;
  }

  static String _describe(int c) =>
      c < 0 ? 'the end' : '"${String.fromCharCode(c)}"';

  /// Fails unless only whitespace is left.
  void expectEnd() {
    final c = _peek();
    if (c >= 0) {
      throw FormatException('Unexpected ${_describe(c)} after the JSON value');
    }
  }

  /// Reads an object, calling [onEntry] with each key; [onEntry] must
  /// consume the value.
  void readObject(void Function(String key) onEntry) {
    _expect(_openBrace);
    if (_peek() == _closeBrace) {
      _pos++;
      return;
    }
    for (;;) {
      final key = readString();
      _expect(_colon);
      onEntry(key);
      final c = _peek();
      if (c == _comma) {
        _pos++;
        continue;
      }
      if (c == _closeBrace) {
        _pos++;
        return;
      }
      throw FormatException('Expected "," or "}" but found ${_describe(c)}');
    }
  }

  /// Reads an array, calling [onElement] once per element; [onElement]
  /// must consume it.
  void readArray(void Function() onElement) {
    _expect(_openBracket);
    if (_peek() == _closeBracket) {
      _pos++;
      return;
    }
    for (;;) {
      onElement();
      final c = _peek();
      if (c == _comma) {
        _pos++;
        continue;
      }
      if (c == _closeBracket) {
        _pos++;
        return;
      }
      throw FormatException('Expected "," or "]" but found ${_describe(c)}');
    }
  }

  /// Reads a string value.
  String readString() {
    _expect(_quote);
    var length = 0;
    var ascii = true;
    for (;;) {
      final c = _take();
      if (c == _quote) break;
      if (c < 0x20) {
        throw const FormatException('Control character in JSON string');
      }
      if (c == _backslash) {
        final code = _readEscape();
        if (code < 0x80) {
          length = _put(length, code);
        } else {
          ascii = false;
          for (final b in utf8.encode(String.fromCharCode(code))) {
            length = _put(length, b);
          }
        }
        continue;
      }
      if (c >= 0x80) ascii = false;
      length = _put(length, c);
    }
    final bytes = Uint8List.sublistView(_scratch, 0, length);
    return ascii ? String.fromCharCodes(bytes) : utf8.decode(bytes);
  }

  int _put(int length, int byte) {
    if (length == _scratch.length) {
      _scratch = Uint8List(_scratch.length * 2)..setAll(0, _scratch);
    }
    _scratch[length] = byte;
    return length + 1;
  }

  /// The code point of the escape after a backslash, a surrogate pair
  /// joined into one.
  int _readEscape() {
    final c = _take();
    switch (c) {
      case _quote:
      case _backslash:
      case 0x2F: // '/'
        return c;
      case 0x62: // 'b'
        return 0x08;
      case 0x66: // 'f'
        return 0x0C;
      case 0x6E: // 'n'
        return 0x0A;
      case 0x72: // 'r'
        return 0x0D;
      case 0x74: // 't'
        return 0x09;
      case 0x75: // 'u'
        final unit = _readHex4();
        if (unit >= 0xD800 && unit <= 0xDBFF && _peekRaw() == _backslash) {
          _pos++;
          if (_take() != 0x75) {
            throw const FormatException('Invalid surrogate escape in JSON');
          }
          final low = _readHex4();
          if (low >= 0xDC00 && low <= 0xDFFF) {
            return 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
          }
          throw const FormatException('Invalid surrogate pair in JSON');
        }
        return unit;
      default:
        throw FormatException('Invalid escape ${_describe(c)} in JSON string');
    }
  }

  int _readHex4() {
    var value = 0;
    for (var i = 0; i < 4; i++) {
      final c = _take();
      final int digit;
      if (c >= 0x30 && c <= 0x39) {
        digit = c - 0x30;
      } else if (c >= 0x61 && c <= 0x66) {
        digit = c - 0x61 + 10;
      } else if (c >= 0x41 && c <= 0x46) {
        digit = c - 0x41 + 10;
      } else {
        throw const FormatException(r'Invalid \u escape in JSON string');
      }
      value = value * 16 + digit;
    }
    return value;
  }

  /// Reads a string, number, `true`, `false` or `null`, as `jsonDecode`
  /// would give it.
  Object? readScalar() {
    final c = _peek();
    if (c == _quote) return readString();
    if (c == 0x2D || (c >= 0x30 && c <= 0x39)) return _readNumber();
    if (c == 0x74) return _readLiteral('true', true);
    if (c == 0x66) return _readLiteral('false', false);
    if (c == 0x6E) return _readLiteral('null', null);
    throw FormatException('Expected a JSON value but found ${_describe(c)}');
  }

  /// A scalar the way the netlist model stores an attribute value:
  /// `value?.toString() ?? ''`. An object or a list is skipped and reads as
  /// an empty string.
  String readScalarAsString() {
    final c = _peek();
    if (c == _openBrace || c == _openBracket) {
      skipValue();
      return '';
    }
    return readScalar()?.toString() ?? '';
  }

  Object? _readLiteral(String word, Object? value) {
    for (var i = 0; i < word.length; i++) {
      if (_take() != word.codeUnitAt(i)) {
        throw FormatException('Invalid literal in JSON, expected "$word"');
      }
    }
    return value;
  }

  num _readNumber() {
    // The number's text goes to the string scratch space, which is free
    // between strings, and is only turned into a String for the rare number
    // that is not a short integer.
    var length = 0;
    var integral = true;
    var value = 0;
    var negative = false;
    var count = 0;
    for (;;) {
      final c = _peekRaw();
      if (c >= 0x30 && c <= 0x39) {
        if (integral && count < 18) value = value * 10 + (c - 0x30);
        count++;
      } else if (c == 0x2D && length == 0) {
        negative = true;
      } else if (c == 0x2E ||
          c == 0x65 ||
          c == 0x45 ||
          c == 0x2B ||
          c == 0x2D) {
        // A fraction or an exponent (whose sign may be `-`): not an int.
        integral = false;
      } else {
        break;
      }
      length = _put(length, c);
      _pos++;
    }
    if (count == 0) throw const FormatException('Invalid number in JSON');
    if (integral && count < 18) return negative ? -value : value;
    final text = String.fromCharCodes(
      Uint8List.sublistView(_scratch, 0, length),
    );
    return num.tryParse(text) ??
        (throw FormatException('Invalid number "$text" in JSON'));
  }

  /// Consumes one value of any kind without building it.
  void skipValue() {
    final c = _peek();
    if (c == _openBrace || c == _openBracket) {
      _skipContainer();
    } else if (c == _quote) {
      _skipString();
    } else {
      readScalar();
    }
  }

  void _skipString() {
    _expect(_quote);
    for (;;) {
      final c = _take();
      if (c == _quote) return;
      if (c == _backslash) _take();
    }
  }

  /// Skips a balanced object or array. Brackets inside strings do not count.
  void _skipContainer() {
    var depth = 0;
    for (;;) {
      final c = _peekRaw();
      if (c < 0) throw const FormatException('Unexpected end of JSON input');
      if (c == _quote) {
        _skipString();
        continue;
      }
      _pos++;
      if (c == _openBrace || c == _openBracket) {
        depth++;
      } else if (c == _closeBrace || c == _closeBracket) {
        depth--;
        if (depth == 0) return;
      }
    }
  }
}
