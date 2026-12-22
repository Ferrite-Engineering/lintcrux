// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/features/source_preview/widgets/source_preview_pane.dart';
import 'package:lintcrux/features/violations/providers/selected_violation_provider.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/source_preview/source_preview_provider.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';
import 'package:lintcrux/services/violations/violation_store_provider.dart';

/// [SourceReader] test double serving canned in-memory file content, or
/// simulating a missing file / a thrown read failure.
class _FakeSourceReader implements SourceReader {
  _FakeSourceReader(this._files, {this.throwFor, this.gate});

  final Map<String, List<String>> _files;
  final String? throwFor;
  final Completer<void>? gate;

  @override
  Future<List<String>?> readLines(String file) async {
    if (gate != null) await gate!.future;
    if (throwFor != null && file == throwFor) {
      throw const FileSystemExceptionStub();
    }
    return _files[file];
  }
}

/// Minimal stand-in exception — the service only cares that reading
/// failed, not the specific exception type of the fake.
class FileSystemExceptionStub implements Exception {
  const FileSystemExceptionStub();
  @override
  String toString() => 'FileSystemExceptionStub';
}

void main() {
  const violation = Violation(
    engineId: 'verilator',
    ruleId: 'verilator/UNUSEDSIGNAL',
    severity: Severity.warning,
    message: 'unused signal foo',
    location: SourceLocation(file: '/p/a.sv', line: 5, column: 3),
  );

  Widget wrap(
    Widget child, {
    Locale locale = const Locale('en'),
    List<Override> overrides = const [],
    List<Violation> storeViolations = const [violation],
  }) {
    final store = InMemoryViolationStore()
      ..replaceFromEngine('verilator', storeViolations);
    addTearDown(store.dispose);
    return ProviderScope(
      overrides: [
        violationStoreProvider.overrideWithValue(store),
        ...overrides,
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: const [
          L10N.delegate,
          cruxMaterialLocalizationsDelegate,
          GlobalWidgetsLocalizations.delegate,
          cruxCupertinoLocalizationsDelegate,
        ],
        supportedLocales: L10N.supportedLocales,
        home: Scaffold(body: child),
      ),
    );
  }

  L10N l10nOf(WidgetTester tester) =>
      L10N.of(tester.element(find.byType(SourcePreviewPane)));

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(SourcePreviewPane)));

  Future<void> selectViolation(WidgetTester tester, [Violation v = violation]) {
    containerOf(tester).read(selectedViolationProvider.notifier).select(v);
    return tester.pump();
  }

  Override readerOverride(
    Map<String, List<String>> files, {
    String? throwFor,
    Completer<void>? gate,
    int contextLines = 3,
  }) => sourcePreviewServiceProvider.overrideWithValue(
    SourcePreviewService(
      reader: _FakeSourceReader(files, throwFor: throwFor, gate: gate),
      contextLines: contextLines,
    ),
  );

  group('SourcePreviewPane', () {
    testWidgets('renders the empty state when no violation is selected', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const SourcePreviewPane()));
      await tester.pumpAndSettle();
      expect(find.text(l10nOf(tester).sourcePreviewEmpty), findsOneWidget);
    });

    testWidgets(
      'shows the loading spinner while the source window is being read',
      (tester) async {
        final gate = Completer<void>();
        await tester.pumpWidget(
          wrap(
            const SourcePreviewPane(),
            overrides: [readerOverride({}, gate: gate)],
          ),
        );
        await tester.pumpAndSettle();
        await selectViolation(tester);
        // One pump (not settle) so the read is still pending on the gate.
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        gate.complete();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'renders the file-missing empty state (with the file path) when '
      'the file cannot be read',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const SourcePreviewPane(),
            overrides: [readerOverride({})], // no entry for '/p/a.sv'
          ),
        );
        await tester.pumpAndSettle();
        await selectViolation(tester);
        await tester.pumpAndSettle();

        expect(
          find.text(l10nOf(tester).sourcePreviewFileMissing('/p/a.sv')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders the error branch text when the underlying read throws',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const SourcePreviewPane(),
            overrides: [
              // windowAround only catches FileSystemException; a
              // generic thrown error propagates to the FutureProvider
              // as an AsyncError, exercising the `error:` branch.
              sourcePreviewServiceProvider.overrideWithValue(
                _ThrowingSourcePreviewService(),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await selectViolation(tester);
        await tester.pumpAndSettle();

        expect(
          find.textContaining('boom'),
          findsOneWidget,
          reason: 'the error text should surface the exception message',
        );
      },
    );

    testWidgets(
      'renders the source listing with gutter line numbers and the '
      'primary highlight on the violation line',
      (tester) async {
        final lines = List<String>.generate(20, (i) => 'line ${i + 1}');
        await tester.pumpWidget(
          wrap(
            const SourcePreviewPane(),
            overrides: [
              readerOverride({'/p/a.sv': lines}),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await selectViolation(tester);
        await tester.pumpAndSettle();

        // Header shows the file path.
        expect(find.text('/p/a.sv'), findsOneWidget);
        // Window is violation.location.line=5 +/- 3 => lines 2..8.
        expect(find.text('line 2'), findsOneWidget);
        expect(find.text('line 5'), findsOneWidget);
        expect(find.text('line 8'), findsOneWidget);
        expect(find.text('line 1'), findsNothing);
        expect(find.text('line 9'), findsNothing);
        // Gutter line-number labels are rendered as their own Text widgets.
        expect(find.text('5'), findsOneWidget);
      },
    );

    testWidgets(
      'highlights related-location lines that fall inside the window',
      (tester) async {
        final lines = List<String>.generate(20, (i) => 'line ${i + 1}');
        final withRelated = violation.copyWith(
          relatedLocations: const [
            SourceLocation(file: '/p/a.sv', line: 6, column: 1),
            // Outside the window (line 5 +/- 3 => 2..8) — must not throw
            // and must not be counted as a related highlight.
            SourceLocation(file: '/p/a.sv', line: 19, column: 1),
            // Different file — never highlighted here.
            SourceLocation(file: '/p/other.sv', line: 6, column: 1),
          ],
        );
        await tester.pumpWidget(
          wrap(
            const SourcePreviewPane(),
            overrides: [
              readerOverride({'/p/a.sv': lines}),
            ],
            storeViolations: [withRelated],
          ),
        );
        await tester.pumpAndSettle();
        await selectViolation(tester, withRelated);
        await tester.pumpAndSettle();

        expect(find.text('line 6'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('SourcePreviewPane in a short pane', () {
    // The window starts ten lines above the finding, so with the default
    // ten lines of context the finding sits about 160 px down a listing that
    // a short pane shows only the top of.
    final lines = List<String>.generate(60, (i) => 'line ${i + 1}');
    Violation at(int line) => violation.copyWith(
      location: SourceLocation(file: '/p/a.sv', line: line, column: 1),
    );

    Future<void> pumpShortPane(
      WidgetTester tester, {
      required List<Violation> violations,
      double height = 140,
    }) async {
      await tester.pumpWidget(
        wrap(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(height: height, child: const SourcePreviewPane()),
          ),
          overrides: [
            readerOverride({'/p/a.sv': lines}, contextLines: 10),
          ],
          storeViolations: violations,
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Whether the whole row for [lineNumber] sits inside the listing's
    /// viewport.
    bool isOnScreen(WidgetTester tester, int lineNumber) {
      final viewport = tester.getRect(find.byType(Scrollable).first);
      final row = tester.getRect(find.text('line $lineNumber'));
      return row.top >= viewport.top && row.bottom <= viewport.bottom;
    }

    testWidgets("keeps the finding's own line visible", (tester) async {
      final finding = at(30);
      await pumpShortPane(tester, violations: [finding]);
      await selectViolation(tester, finding);
      await tester.pumpAndSettle();

      expect(find.text('line 30'), findsOneWidget);
      expect(
        isOnScreen(tester, 30),
        isTrue,
        reason: 'the highlighted line must be inside the visible preview',
      );
    });

    testWidgets('sits near the middle, with context above and below', (
      tester,
    ) async {
      final finding = at(30);
      await pumpShortPane(tester, violations: [finding]);
      await selectViolation(tester, finding);
      await tester.pumpAndSettle();

      final viewport = tester.getRect(find.byType(Scrollable).first);
      final row = tester.getRect(find.text('line 30'));
      expect(
        (row.center.dy - viewport.center.dy).abs(),
        lessThan(row.height),
        reason: 'the finding is centred in the viewport',
      );
      expect(isOnScreen(tester, 29), isTrue, reason: 'a line above shows');
      expect(isOnScreen(tester, 31), isTrue, reason: 'a line below shows');
    });

    testWidgets('follows the selection to the next finding', (tester) async {
      final first = at(15);
      final second = at(45);
      await pumpShortPane(tester, violations: [first, second]);
      await selectViolation(tester, first);
      await tester.pumpAndSettle();
      expect(isOnScreen(tester, 15), isTrue);

      await selectViolation(tester, second);
      await tester.pumpAndSettle();
      expect(isOnScreen(tester, 45), isTrue);
    });

    testWidgets('still shows a finding near the top of the file', (
      tester,
    ) async {
      final finding = at(2);
      await pumpShortPane(tester, violations: [finding]);
      await selectViolation(tester, finding);
      await tester.pumpAndSettle();

      expect(isOnScreen(tester, 2), isTrue);
    });

    testWidgets('a pane tall enough for the whole window needs no scrolling', (
      tester,
    ) async {
      final finding = at(30);
      await pumpShortPane(tester, violations: [finding], height: 600);
      await selectViolation(tester, finding);
      await tester.pumpAndSettle();

      expect(isOnScreen(tester, 20), isTrue, reason: 'first line of window');
      expect(isOnScreen(tester, 30), isTrue);
      expect(isOnScreen(tester, 40), isTrue, reason: 'last line of window');
    });
  });

  group('SourcePreviewPane locale sweep', () {
    for (final locale in const [
      Locale('en'),
      Locale('zh', 'CN'),
      Locale('zh'),
      Locale('ja'),
      Locale('ko'),
    ]) {
      testWidgets('renders empty and populated states in $locale', (
        tester,
      ) async {
        final lines = List<String>.generate(10, (i) => 'line ${i + 1}');
        await tester.pumpWidget(
          wrap(
            const SourcePreviewPane(),
            locale: locale,
            overrides: [
              readerOverride({'/p/a.sv': lines}),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10nOf(tester).sourcePreviewEmpty), findsOneWidget);

        await selectViolation(tester);
        await tester.pumpAndSettle();
        expect(find.text('/p/a.sv'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'failed for $locale');
      });
    }
  });
}

/// [SourcePreviewService] double whose [windowAround] always throws a
/// plain (non-[FileSystemException]) error, exercising the
/// [SourcePreviewPane] `error:` branch of `AsyncValue.when` — the
/// production reader only ever swallows [FileSystemException] into a
/// `null`/empty window, so a generic throw is the only way to reach
/// that branch from a widget test.
class _ThrowingSourcePreviewService implements SourcePreviewService {
  @override
  Future<SourceWindow> windowAround({
    required String file,
    required int line,
    Set<int> relatedLineSet = const <int>{},
  }) {
    throw StateError('boom');
  }

  @override
  SourceReader get reader => throw UnimplementedError();

  @override
  int get contextLines => throw UnimplementedError();
}
