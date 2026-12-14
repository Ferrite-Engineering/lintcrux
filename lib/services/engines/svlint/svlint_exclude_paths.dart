// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

/// The `exclude_paths` of an svlint configuration (`.svlint.toml`), the
/// one key LintCrux reads from it.
///
/// svlint skips a file whose path matches one of these regular expressions.
/// LintCrux hands svlint every project source by name, so it honors the
/// list itself: `SvlintEngine` leaves each source that [excludes] names out
/// of the svlint run. svlint keeps the key in its `[option]` table:
///
/// ```toml
/// [option]
/// exclude_paths = ["external_lib/", "ip/.*\\.sv"]
/// ```
///
/// This is a narrow reader for that one key, not a TOML parser: a string
/// array (basic or literal strings, over several lines, with comments and a
/// trailing comma) under `[option]`, or `option.exclude_paths` at the top
/// level. Anything it cannot read with certainty (an unterminated array, a
/// multi-line string, an unknown escape, a pattern that is not a valid
/// regular expression) yields `null`, and then nothing is excluded: svlint
/// gets every source, as it did before LintCrux read the key.
class SvlintExcludePaths {
  const SvlintExcludePaths._(this.patterns);

  /// The patterns, in file order.
  final List<RegExp> patterns;

  /// Reads `exclude_paths` from the text of an svlint configuration.
  ///
  /// Returns an empty list when the key is absent, and `null` when the key
  /// is present but cannot be read.
  static SvlintExcludePaths? parse(String toml) {
    final lines = const LineSplitter().convert(toml);
    String? table = '';
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('[[')) {
        table = null;
        continue;
      }
      if (line.startsWith('[')) {
        final end = line.indexOf(']');
        if (end < 0) return null;
        table = line.substring(1, end).trim();
        continue;
      }
      final key = switch (table) {
        'option' => _key,
        '' => _dottedKey,
        _ => null,
      };
      if (key == null) continue;
      final match = key.firstMatch(line);
      if (match == null) continue;
      final rest = <String>[
        line.substring(match.end),
        ...lines.sublist(i + 1),
      ].join('\n');
      final strings = _StringArrayReader(rest).read();
      if (strings == null) return null;
      final patterns = <RegExp>[];
      for (final s in strings) {
        try {
          patterns.add(RegExp(s));
        } on FormatException {
          return null;
        }
      }
      return SvlintExcludePaths._(List<RegExp>.unmodifiable(patterns));
    }
    return const SvlintExcludePaths._(<RegExp>[]);
  }

  static final RegExp _key = RegExp(r'^exclude_paths\s*=\s*');
  static final RegExp _dottedKey = RegExp(
    r'^option\s*\.\s*exclude_paths\s*=\s*',
  );

  /// Whether [relativePath] (project-relative, `/`-separated) matches a
  /// pattern. A pattern matches anywhere in the path, as svlint's does.
  bool excludes(String relativePath) =>
      patterns.any((r) => r.hasMatch(relativePath));
}

/// Reads one TOML array of strings from the start of [_s].
class _StringArrayReader {
  _StringArrayReader(this._s);

  final String _s;
  int _i = 0;

  List<String>? read() {
    if (_i >= _s.length || _s[_i] != '[') return null;
    _i++;
    final out = <String>[];
    while (true) {
      _skipBlank();
      if (_i >= _s.length) return null;
      if (_s[_i] == ']') return out;
      final value = _string();
      if (value == null) return null;
      out.add(value);
      _skipBlank();
      if (_i >= _s.length) return null;
      if (_s[_i] == ',') {
        _i++;
        continue;
      }
      if (_s[_i] == ']') return out;
      return null;
    }
  }

  void _skipBlank() {
    while (_i < _s.length) {
      final c = _s[_i];
      if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
        _i++;
      } else if (c == '#') {
        while (_i < _s.length && _s[_i] != '\n') {
          _i++;
        }
      } else {
        return;
      }
    }
  }

  String? _string() {
    if (_s.startsWith('"""', _i) || _s.startsWith("'''", _i)) return null;
    final quote = _s[_i];
    if (quote == "'") {
      final end = _s.indexOf("'", _i + 1);
      if (end < 0) return null;
      final value = _s.substring(_i + 1, end);
      if (value.contains('\n')) return null;
      _i = end + 1;
      return value;
    }
    if (quote != '"') return null;
    _i++;
    final out = StringBuffer();
    while (_i < _s.length) {
      final c = _s[_i];
      if (c == '"') {
        _i++;
        return out.toString();
      }
      if (c == '\n') return null;
      if (c != r'\') {
        out.write(c);
        _i++;
        continue;
      }
      if (_i + 1 >= _s.length) return null;
      final escape = _s[_i + 1];
      _i += 2;
      switch (escape) {
        case '"':
          out.write('"');
        case r'\':
          out.write(r'\');
        case 'b':
          out.write('\b');
        case 't':
          out.write('\t');
        case 'n':
          out.write('\n');
        case 'f':
          out.write('\f');
        case 'r':
          out.write('\r');
        case 'u' || 'U':
          final length = escape == 'u' ? 4 : 8;
          if (_i + length > _s.length) return null;
          final code = int.tryParse(
            _s.substring(_i, _i + length),
            radix: 16,
          );
          if (code == null || code > 0x10FFFF) return null;
          out.writeCharCode(code);
          _i += length;
        default:
          return null;
      }
    }
    return null;
  }
}
