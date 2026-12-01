// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:meta/meta.dart';

/// A source position recovered from a Yosys `src` cell attribute.
///
/// **Why this exists at all.** A CDC finding without a real source position is
/// a finding you cannot waive. The waiver store keys on
/// `(ruleId, filePath, line range)`, so if every crossing anchors to
/// `sourceFiles.first` line 1 — which is what the engine did when the rules
/// first shipped — then waiving one `cdc/unsync-multi-bit` waives *all* of
/// them. That is not a partial feature, it is a wrong one: the user believes
/// they suppressed a single reviewed crossing and silently suppressed the rest
/// of the design's.
@immutable
class CdcSourceSpan {
  /// Creates a span.
  const CdcSourceSpan({
    required this.file,
    required this.line,
    required this.column,
  });

  /// Parses one Yosys `src` attribute value.
  ///
  /// Yosys writes `file:startLine.startCol-endLine.endCol`, and for a cell
  /// synthesized from several statements it writes **several** such spans
  /// joined by `|`. The first span in the design is taken: a `$procdff`
  /// merged from a multi-branch `always` block lists every contributing
  /// branch, and the first is the declaration site, the place a reader wants
  /// to land.
  ///
  /// A span in a library is never taken, because it is not the design: a
  /// Python package or the Python standard library (an Amaranth FSM state
  /// register can carry `.../lib/python3.12/contextlib.py:148`, its logic
  /// `.../site-packages/amaranth/hdl/_dsl.py:486`), or one of Yosys's own
  /// techmap and simulation libraries ([isToolLibraryPath]). When every span
  /// is in a library the answer is `null`.
  ///
  /// Tolerates the shorter `file:line` form, which older Yosys releases and
  /// some frontends emit, and returns `null` for anything else rather than
  /// guessing. A wrong line number is worse than no line number: it sends the
  /// reader to unrelated code and quietly poisons any waiver written there.
  static CdcSourceSpan? parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final part in raw.split('|')) {
      final span = _parseOne(part.trim());
      if (span != null && !isToolLibraryPath(span.file)) return span;
    }
    return null;
  }

  static CdcSourceSpan? _parseOne(String text) {
    if (text.isEmpty) return null;
    // Split on the LAST colon so a Windows path (`C:\rtl\top.v:12.3-14.5`)
    // keeps its drive letter.
    final colon = text.lastIndexOf(':');
    if (colon <= 0 || colon == text.length - 1) return null;
    final file = text.substring(0, colon);
    final position = text.substring(colon + 1);
    final startOfRange = position.split('-').first;
    final parts = startOfRange.split('.');
    final line = int.tryParse(parts.first);
    if (line == null || line < 1) return null;
    final column = parts.length > 1 ? int.tryParse(parts[1]) : null;
    return CdcSourceSpan(
      file: file,
      line: line,
      column: column != null && column >= 1 ? column : 1,
    );
  }

  /// Whether [file] is a library rather than a design source: under a
  /// Python package directory (`site-packages`, `dist-packages`), in the
  /// Python standard library (`lib/python3.12/`, or `Lib/` beside a Windows
  /// Python), or one of Yosys's techmap and simulation libraries (under
  /// `share/yosys` or `techlibs`, or written with a scrubbed `<yosys-share>`
  /// prefix).
  ///
  /// The Yosys part is the rule the shared flow-mapping code applies; it is
  /// kept here rather than imported because LintCrux's CDC engine does not
  /// depend on that package; adopting its span type would move this rule
  /// there.
  static bool isToolLibraryPath(String file) {
    final segments = file.split(RegExp(r'[/\\]'));
    if (segments.isNotEmpty && segments.first == '<yosys-share>') return true;
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      if (segment == 'site-packages' || segment == 'dist-packages') {
        return true;
      }
      if (segment == 'techlibs') return true;
      final next = i + 1 < segments.length ? segments[i + 1] : null;
      if (next == null) continue;
      if (segment == 'share' && next == 'yosys') return true;
      // `lib/python3.12/...`, `lib64/python3.9/...`: the standard library.
      if ((segment == 'lib' || segment == 'lib64') &&
          _pythonVersionDir.hasMatch(next) &&
          i + 2 < segments.length) {
        return true;
      }
      // A Windows Python keeps its standard library in `<prefix>\Lib\`, next
      // to a `python.exe`; `Lib` with a capital is that directory and is not
      // a name a design tree uses for its sources.
      if (segment == 'Lib' &&
          i > 0 &&
          _pythonInstallDir.hasMatch(segments[i - 1])) {
        return true;
      }
    }
    return false;
  }

  static final RegExp _pythonVersionDir = RegExp(r'^python\d+(\.\d+)?$');

  /// A Windows Python install directory: `Python312`, `Python3.12`,
  /// `python311`, or a virtual environment's base (`.venv`, `venv`).
  static final RegExp _pythonInstallDir = RegExp(
    r'^([Pp]ython\d+(\.\d+)?|\.?venv)$',
  );

  /// Source file, exactly as Yosys recorded it.
  final String file;

  /// 1-based line.
  final int line;

  /// 1-based column.
  final int column;

  @override
  bool operator ==(Object other) =>
      other is CdcSourceSpan &&
      other.file == file &&
      other.line == line &&
      other.column == column;

  @override
  int get hashCode => Object.hash(file, line, column);

  @override
  String toString() => '$file:$line:$column';
}
