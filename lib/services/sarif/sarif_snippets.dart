// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:lintcrux/domain/models/source_location.dart';

/// How much source text a SARIF export carries.
///
/// The browser viewer has no file system, so the excerpt in the report is
/// all the source a reader of an uploaded report can see. These caps keep a
/// report with many findings a reasonable size:
///
/// * the region's own text (`region.snippet`) only when the region spans at
///   most [maxRegionLines] lines and [maxRegionBytes] bytes of UTF-8, and
///   never cut short, since a snippet must be exactly the region's text;
/// * [contextLines] whole lines either side of the region
///   (`contextRegion`), fewer when the text would pass [maxContextBytes];
/// * at most [maxReportBytes] of excerpt text in one report, after which
///   further findings are written without one.
class SarifSnippetLimits {
  /// Creates limits; the defaults are the ones every export uses.
  const SarifSnippetLimits({
    this.contextLines = defaultContextLines,
    this.maxRegionLines = defaultMaxRegionLines,
    this.maxRegionBytes = defaultMaxRegionBytes,
    this.maxContextBytes = defaultMaxContextBytes,
    this.maxReportBytes = defaultMaxReportBytes,
  });

  /// Lines of context either side of the region: 5.
  static const int defaultContextLines = 5;

  /// Longest region, in lines, that gets a snippet: 20.
  static const int defaultMaxRegionLines = 20;

  /// Largest region snippet, in UTF-8 bytes: 2 KiB.
  static const int defaultMaxRegionBytes = 2048;

  /// Largest context snippet, in UTF-8 bytes: 4 KiB.
  static const int defaultMaxContextBytes = 4096;

  /// Excerpt text in one report, in UTF-8 bytes: 8 MiB.
  static const int defaultMaxReportBytes = 8 * 1024 * 1024;

  /// See [defaultContextLines].
  final int contextLines;

  /// See [defaultMaxRegionLines].
  final int maxRegionLines;

  /// See [defaultMaxRegionBytes].
  final int maxRegionBytes;

  /// See [defaultMaxContextBytes].
  final int maxContextBytes;

  /// See [defaultMaxReportBytes].
  final int maxReportBytes;
}

/// Fills a [SourceLocation]'s `snippet` and `contextRegion` from the lines
/// of its file, within [SarifSnippetLimits].
///
/// One builder serves one report: [budgetLeft] counts down from
/// [SarifSnippetLimits.maxReportBytes] as excerpts are attached.
class SarifSnippetBuilder {
  /// Creates a builder for one report.
  SarifSnippetBuilder({this.limits = const SarifSnippetLimits()})
    : budgetLeft = limits.maxReportBytes;

  /// The caps applied.
  final SarifSnippetLimits limits;

  /// Bytes of excerpt text this report may still carry.
  int budgetLeft;

  /// [location] with its region's text and the lines around it taken from
  /// [lines] (the file's lines, without line terminators).
  ///
  /// Returns [location] unchanged when the region does not fit the file (a
  /// line past the end, a column past the end of its line: the file changed
  /// since the engine read it, and an excerpt would show the wrong text),
  /// or when the report's budget is spent.
  SourceLocation attach(SourceLocation location, List<String> lines) {
    final start = location.line;
    final end = location.endLine ?? start;
    if (start < 1 || end < start || end > lines.length) return location;
    final startCol = location.column;
    final endLineText = lines[end - 1];
    final endCol = location.endColumn ?? endLineText.length + 1;
    if (startCol > lines[start - 1].length + 1) return location;
    if (endCol > endLineText.length + 1) return location;
    if (start == end && endCol < startCol) return location;

    final snippet = _regionText(lines, start, end, startCol, endCol);
    final snippetBytes = snippet == null ? 0 : utf8.encode(snippet).length;

    final context = _contextRegion(lines, location, start, end, endCol);
    final contextBytes = context?.snippet == null
        ? 0
        : utf8.encode(context!.snippet!).length;

    final cost = snippetBytes + contextBytes;
    if (cost == 0 || cost > budgetLeft) return location;
    budgetLeft -= cost;
    return location.copyWith(snippet: snippet, contextRegion: context);
  }

  /// The text from ([start], [startCol]) up to, not including, ([end],
  /// [endCol]): SARIF §3.30.2's text region, with columns in UTF-16 code
  /// units (§3.19.23's default `columnKind`), lines joined with `\n`.
  /// `null` past the caps.
  String? _regionText(
    List<String> lines,
    int start,
    int end,
    int startCol,
    int endCol,
  ) {
    if (end - start + 1 > limits.maxRegionLines) return null;
    final String text;
    if (start == end) {
      text = lines[start - 1].substring(startCol - 1, endCol - 1);
    } else {
      text = <String>[
        lines[start - 1].substring(startCol - 1),
        for (var l = start + 1; l < end; l++) lines[l - 1],
        lines[end - 1].substring(0, endCol - 1),
      ].join('\n');
    }
    if (text.isEmpty) return null;
    if (utf8.encode(text).length > limits.maxRegionBytes) return null;
    return text;
  }

  /// Whole lines around the region, [SarifSnippetLimits.contextLines] either
  /// side and fewer when the text passes the byte cap; `null` when even the
  /// region's own lines pass it, or when the context would be no larger than
  /// the region (SARIF requires it to be a proper superset).
  SourceContextRegion? _contextRegion(
    List<String> lines,
    SourceLocation location,
    int start,
    int end,
    int endCol,
  ) {
    if (end - start + 1 > limits.maxRegionLines) return null;
    for (var around = limits.contextLines; around >= 0; around--) {
      final from = (start - around).clamp(1, lines.length);
      final to = (end + around).clamp(1, lines.length);
      final wholeRegion =
          location.column == 1 && endCol == lines[end - 1].length + 1;
      if (from == start && to == end && wholeRegion) return null;
      final text = lines.sublist(from - 1, to).join('\n');
      if (utf8.encode(text).length <= limits.maxContextBytes) {
        return SourceContextRegion(
          startLine: from,
          endLine: to,
          snippet: text,
        );
      }
    }
    return null;
  }
}

/// Splits file [text] into lines without their terminators (`\n` or
/// `\r\n`), the shape [SarifSnippetBuilder.attach] reads.
List<String> splitSourceLines(String text) {
  final lines = text.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  return <String>[for (final l in lines) withoutCarriageReturn(l)];
}

/// [line] without one trailing `\r`, left by splitting `\r\n` text on `\n`.
String withoutCarriageReturn(String line) =>
    line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
