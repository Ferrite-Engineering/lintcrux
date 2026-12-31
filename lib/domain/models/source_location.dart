// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:meta/meta.dart';

/// A pointer into a source file used by [Violation] and friends.
///
/// `file` is normalized to an absolute path during parsing; relative
/// paths in engine output are resolved against the project root before
/// the [SourceLocation] is constructed. `line` and `column` are 1-based
/// to match every engine's native output and every editor's expectation
/// (the IDE shell-out command templates substitute them directly).
///
/// A location read from a SARIF report is the exception: `file` is the
/// `artifactLocation.uri` exactly as the report wrote it, often relative to
/// the base named by [uriBaseId]. Keeping it as written keeps waivers,
/// baselines and signatures matching what they matched before; the source
/// preview resolves it when it opens the file (see `SarifSourceContext`).
///
/// Maps onto SARIF's `physicalLocation.region` — see
/// [SARIF 2.1.0 §3.30](https://docs.oasis-open.org/sarif/sarif/v2.1.0/os/sarif-v2.1.0-os.html).
/// `endLine` / `endColumn` are optional so engines that only report a
/// single line and column don't have to fabricate range fields.
///
/// [uriBaseId], [snippet] and [contextRegion] describe where the text is and
/// what it said when the report was written. They are not part of the
/// location's identity: `==` and `hashCode` compare the file and the range
/// only, so a finding read with an excerpt equals the same finding read
/// without one.
@immutable
class SourceLocation {
  /// Creates a [SourceLocation]. `line` and `column` must be positive
  /// when provided; `endLine` / `endColumn` are optional and default to
  /// `null` (meaning "engine did not provide a range").
  const SourceLocation({
    required this.file,
    required this.line,
    required this.column,
    this.endLine,
    this.endColumn,
    this.uriBaseId,
    this.snippet,
    this.contextRegion,
  }) : assert(line >= 1, 'line must be 1-based and positive'),
       assert(column >= 1, 'column must be 1-based and positive');

  /// Absolute path to the source file, or for a location read from SARIF the
  /// `artifactLocation.uri` as written.
  final String file;

  /// 1-based line of the primary marker.
  final int line;

  /// 1-based column of the primary marker.
  final int column;

  /// Optional 1-based end line. `null` means the engine reported a
  /// single point rather than a range.
  final int? endLine;

  /// Optional 1-based end column.
  final int? endColumn;

  /// The SARIF `artifactLocation.uriBaseId` [file] is relative to, as read
  /// from a report; `null` otherwise.
  final String? uriBaseId;

  /// The text of the region (SARIF `region.snippet.text`, §3.30.13), when a
  /// report carried it or an export read it from the file.
  final String? snippet;

  /// The lines around the region with their text (SARIF
  /// `physicalLocation.contextRegion`, §3.29.5).
  final SourceContextRegion? contextRegion;

  /// Returns a copy with overridden fields. Pass an explicit `null`
  /// using a sentinel parameter only when the wrapper class actually
  /// needs to *clear* a field; no caller of this surface does.
  SourceLocation copyWith({
    String? file,
    int? line,
    int? column,
    int? endLine,
    int? endColumn,
    String? uriBaseId,
    String? snippet,
    SourceContextRegion? contextRegion,
  }) {
    return SourceLocation(
      file: file ?? this.file,
      line: line ?? this.line,
      column: column ?? this.column,
      endLine: endLine ?? this.endLine,
      endColumn: endColumn ?? this.endColumn,
      uriBaseId: uriBaseId ?? this.uriBaseId,
      snippet: snippet ?? this.snippet,
      contextRegion: contextRegion ?? this.contextRegion,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SourceLocation &&
        other.file == file &&
        other.line == line &&
        other.column == column &&
        other.endLine == endLine &&
        other.endColumn == endColumn;
  }

  @override
  int get hashCode => Object.hash(file, line, column, endLine, endColumn);

  @override
  String toString() =>
      'SourceLocation($file:$line:$column'
      '${endLine != null ? '-$endLine:$endColumn' : ''})';
}

/// Whole lines of source around a finding, with their text: SARIF's
/// `contextRegion` (§3.29.5) as LintCrux reads and writes it.
@immutable
class SourceContextRegion {
  /// Creates a [SourceContextRegion].
  const SourceContextRegion({
    required this.startLine,
    this.endLine,
    this.snippet,
  }) : assert(startLine >= 1, 'startLine must be 1-based and positive');

  /// 1-based first line.
  final int startLine;

  /// 1-based last line, or `null` when the region is the one line.
  final int? endLine;

  /// The text of the lines, joined with `\n`, or `null` when the report gave
  /// the range without its text.
  final String? snippet;

  @override
  bool operator ==(Object other) =>
      other is SourceContextRegion &&
      other.startLine == startLine &&
      other.endLine == endLine &&
      other.snippet == snippet;

  @override
  int get hashCode => Object.hash(startLine, endLine, snippet);

  @override
  String toString() => 'SourceContextRegion($startLine-${endLine ?? ''})';
}
