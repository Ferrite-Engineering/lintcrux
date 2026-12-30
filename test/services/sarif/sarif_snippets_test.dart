// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/headless/headless_export_writer.dart';
import 'package:lintcrux/services/sarif/sarif_snippets.dart';
import 'package:path/path.dart' as p;

/// Expected texts are derived by hand from SARIF 2.1.0 §3.30.2 (a text
/// region runs from (startLine, startColumn) up to, not including, (endLine,
/// endColumn); an absent endLine is startLine, an absent endColumn is one
/// past the end of endLine) with columns counted in UTF-16 code units
/// (SARIF §3.19.23's default `columnKind`), and from the caps
/// [SarifSnippetLimits] states.
void main() {
  // line N reads "lN: abcdefghij": 15 characters from line 10 on, where the
  // region tests sit, so `a` is column 6.
  final lines = <String>[for (var i = 1; i <= 40; i++) 'l$i: abcdefghij'];

  group('SarifSnippetBuilder', () {
    test('a point region is the rest of its line', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 10, column: 6),
        lines,
      );
      expect(out.snippet, 'abcdefghij');
    });

    test('a column range is exactly those characters', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 10, column: 6, endColumn: 9),
        lines,
      );
      expect(out.snippet, 'abc');
    });

    test(r'a multi-line region joins its lines with \n', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(
          file: 'f',
          line: 10,
          column: 12,
          endLine: 12,
          endColumn: 4,
        ),
        lines,
      );
      expect(out.snippet, 'ghij\nl11: abcdefghij\nl12');
    });

    test('the context is five whole lines either side', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 10, column: 6),
        lines,
      );
      expect(out.contextRegion!.startLine, 5);
      expect(out.contextRegion!.endLine, 15);
      expect(out.contextRegion!.snippet, lines.sublist(4, 15).join('\n'));
    });

    test('the context is clamped to the file', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 2, column: 1, endColumn: 3),
        lines,
      );
      expect(out.contextRegion!.startLine, 1);
      expect(out.contextRegion!.endLine, 7);
    });

    test('a whole one-line file gets no context, which would equal the '
        'region', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 1, column: 1),
        const ['module m; endmodule'],
      );
      expect(out.snippet, 'module m; endmodule');
      expect(out.contextRegion, isNull);
    });

    test('a region past the end of the file gets nothing', () {
      const loc = SourceLocation(file: 'f', line: 41, column: 1);
      final out = SarifSnippetBuilder().attach(loc, lines);
      expect(out.snippet, isNull);
      expect(out.contextRegion, isNull);
    });

    test('a column past the end of its line gets nothing (the file '
        'changed)', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 10, column: 30),
        lines,
      );
      expect(out.snippet, isNull);
      expect(out.contextRegion, isNull);
    });

    test('a region longer than 20 lines gets no text at all', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 1, column: 1, endLine: 21),
        lines,
      );
      expect(out.snippet, isNull);
      expect(out.contextRegion, isNull);
    });

    test('a region of exactly 20 lines gets its text', () {
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 1, column: 1, endLine: 20),
        lines,
      );
      expect(out.snippet, lines.sublist(0, 20).join('\n'));
    });

    test('a region over 2 KiB is omitted, never cut short', () {
      final long = ['x' * 2049];
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 1, column: 1),
        long,
      );
      expect(out.snippet, isNull);
      expect(
        SarifSnippetBuilder().attach(
          const SourceLocation(file: 'f', line: 1, column: 1),
          [
            'x' * 2048,
          ],
        ).snippet,
        hasLength(2048),
      );
    });

    test('the context shrinks to stay under 4 KiB', () {
      // 1000-byte lines: the region line plus 1 either side is 3002 bytes,
      // plus 2 either side would be 5004.
      final wide = <String>[for (var i = 0; i < 20; i++) '$i'.padRight(1000)];
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 10, column: 1, endColumn: 2),
        wide,
      );
      expect(out.contextRegion!.startLine, 9);
      expect(out.contextRegion!.endLine, 11);
      expect(
        utf8.encode(out.contextRegion!.snippet!).length,
        lessThanOrEqualTo(SarifSnippetLimits.defaultMaxContextBytes),
      );
    });

    test('bytes are UTF-8 bytes, not characters', () {
      // 700 three-byte characters: 2100 bytes, over the region cap.
      final out = SarifSnippetBuilder().attach(
        const SourceLocation(file: 'f', line: 1, column: 1),
        ['信' * 700],
      );
      expect(out.snippet, isNull);
    });

    test('the report budget stops further excerpts', () {
      final builder = SarifSnippetBuilder(
        limits: const SarifSnippetLimits(maxReportBytes: 40),
      );
      const loc = SourceLocation(
        file: 'f',
        line: 10,
        column: 6,
        endColumn: 9,
      );
      // 3 bytes of region and 15 of a context of the line alone: the
      // default five lines of context would not fit 40, so use none.
      final tight = SarifSnippetBuilder(
        limits: const SarifSnippetLimits(contextLines: 0, maxReportBytes: 40),
      );
      expect(tight.attach(loc, lines).snippet, 'abc');
      expect(tight.budgetLeft, 40 - 3 - 15);
      expect(tight.attach(loc, lines).snippet, 'abc');
      expect(tight.budgetLeft, 40 - 2 * 18);
      final third = tight.attach(loc, lines);
      expect(third.snippet, isNull, reason: 'budget spent');
      expect(third.contextRegion, isNull);
      // A single excerpt larger than the whole budget is never written.
      final whole = builder.attach(loc, lines);
      expect(whole.snippet, isNull);
      expect(whole.contextRegion, isNull);
    });

    test('splitSourceLines drops CR and the final newline', () {
      expect(splitSourceLines('a\r\nb\r\n'), ['a', 'b']);
      expect(splitSourceLines('a\nb'), ['a', 'b']);
      expect(splitSourceLines(''), isEmpty);
    });
  });

  group('HeadlessExportWriter.renderSarif source text', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('lintcrux_snippets_');
      Directory(p.join(tmp.path, 'rtl')).createSync();
      File(
        p.join(tmp.path, 'rtl', 'top.sv'),
      ).writeAsStringSync('${lines.join('\r\n')}\r\n');
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    Map<String, dynamic> physicalOf(String sarif) {
      final run = ((jsonDecode(sarif) as Map)['runs'] as List).single as Map;
      final result = (run['results'] as List).single as Map;
      return ((result['locations'] as List).single as Map)['physicalLocation']
          as Map<String, dynamic>;
    }

    Violation at(String file) => Violation(
      engineId: 'fake',
      ruleId: 'fake/R',
      severity: Severity.warning,
      message: 'm',
      location: SourceLocation(file: file, line: 10, column: 6),
    );

    test('a readable source gets its region text and context', () {
      final physical = physicalOf(
        const HeadlessExportWriter().renderSarif(
          violations: [at(p.join(tmp.path, 'rtl', 'top.sv'))],
          projectRoot: tmp.path,
          runId: 'design',
        ),
      );
      expect(
        (physical['artifactLocation'] as Map)['uri'],
        'rtl/top.sv',
        reason: 'the path is still made relative',
      );
      expect((physical['region'] as Map)['snippet'], <String, dynamic>{
        'text': 'abcdefghij',
      });
      expect(physical['contextRegion'], <String, dynamic>{
        'startLine': 5,
        'endLine': 15,
        'snippet': <String, dynamic>{'text': lines.sublist(4, 15).join('\n')},
      });
    });

    test('a source that cannot be read gets no text', () {
      final physical = physicalOf(
        const HeadlessExportWriter().renderSarif(
          violations: [at(p.join(tmp.path, 'rtl', 'gone.sv'))],
          projectRoot: tmp.path,
          runId: 'design',
        ),
      );
      expect((physical['region'] as Map).containsKey('snippet'), isFalse);
      expect(physical.containsKey('contextRegion'), isFalse);
    });
  });
}
