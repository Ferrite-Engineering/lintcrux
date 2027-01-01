// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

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

import '../../../support/wcag_contrast.dart';

// The source preview's cues under high contrast: the finding's own line
// (primary container in the standard build), a related line (secondary
// container) and the "excerpt from the report" strip (secondary container at
// part alpha). The lines' text is the surface's (`onSurface`, gutter
// `onSurfaceVariant`); the high-contrast scheme turns the container colours
// the other way, so those fills under that text lose contrast. Each text
// must read at 7:1 or better, and at least as well as in the standard build
// of the same brightness.
//
// LOCALE_SWEEP_EXEMPT: colour ratios only, the same in every locale; the
// pane's locale sweep is source_preview_pane_test.dart's.

class _Reader implements SourceReader {
  const _Reader(this._files);

  final Map<String, List<String>> _files;

  @override
  Future<List<String>?> readLines(String file) async => _files[file];
}

const _finding = Violation(
  engineId: 'verilator',
  ruleId: 'verilator/UNUSEDSIGNAL',
  severity: Severity.warning,
  message: 'unused signal foo',
  location: SourceLocation(file: '/p/a.sv', line: 5, column: 3),
  relatedLocations: [SourceLocation(file: '/p/a.sv', line: 6, column: 1)],
);

/// The same finding read from a report whose file is gone: the pane shows
/// the report's excerpt under the strip.
const _fromReport = Violation(
  engineId: 'verilator',
  ruleId: 'verilator/UNUSEDSIGNAL',
  severity: Severity.warning,
  message: 'unused signal foo',
  location: SourceLocation(
    file: '/p/gone.sv',
    line: 5,
    column: 3,
    contextRegion: SourceContextRegion(
      startLine: 3,
      endLine: 7,
      snippet: 'line 3\nline 4\nline 5\nline 6\nline 7',
    ),
  ),
);

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required bool highContrast,
  required Violation violation,
}) async {
  final store = InMemoryViolationStore()
    ..replaceFromEngine('verilator', [violation]);
  addTearDown(store.dispose);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: <Override>[
        violationStoreProvider.overrideWithValue(store),
        sourcePreviewServiceProvider.overrideWithValue(
          SourcePreviewService(
            reader: _Reader({
              '/p/a.sv': List<String>.generate(20, (i) => 'line ${i + 1}'),
            }),
          ),
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          L10N.delegate,
          cruxMaterialLocalizationsDelegate,
          GlobalWidgetsLocalizations.delegate,
          cruxCupertinoLocalizationsDelegate,
        ],
        supportedLocales: L10N.supportedLocales,
        home: withLintcruxContrast(
          const Scaffold(body: SourcePreviewPane()),
          brightness: brightness,
          highContrast: highContrast,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  ProviderScope.containerOf(
    tester.element(find.byType(SourcePreviewPane)),
  ).read(selectedViolationProvider.notifier).select(violation);
  await tester.pumpAndSettle();
}

ColorScheme _scheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(SourcePreviewPane))).colorScheme;

double _ratio(WidgetTester tester, String text) => drawnTextContrast(
  tester,
  find.text(text),
  base: _scheme(tester).surface,
);

void main() {
  // Line 5 is the finding's own line, line 6 a related one; the gutter shows
  // their numbers.
  const lineTexts = <String>['line 5', '5', 'line 6', '6'];

  for (final brightness in Brightness.values) {
    testWidgets('finding and related lines, ${brightness.name}: text at least '
        '7:1 under high contrast and at least the standard build', (
      tester,
    ) async {
      await _pump(
        tester,
        brightness: brightness,
        highContrast: false,
        violation: _finding,
      );
      final standard = {for (final t in lineTexts) t: _ratio(tester, t)};

      await _pump(
        tester,
        brightness: brightness,
        highContrast: true,
        violation: _finding,
      );
      for (final t in lineTexts) {
        final high = _ratio(tester, t);
        expect(high, greaterThanOrEqualTo(7), reason: '"$t"');
        expect(
          high,
          greaterThanOrEqualTo(standard[t]!),
          reason: '"$t" against the standard build',
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('finding and related lines, ${brightness.name}: under high '
        'contrast each keeps a cue, a ring round the finding and a bar '
        'beside the related line', (tester) async {
      await _pump(
        tester,
        brightness: brightness,
        highContrast: true,
        violation: _finding,
      );
      final scheme = _scheme(tester);
      Border borderOf(String line) {
        final row = find
            .ancestor(of: find.text(line), matching: find.byType(Container))
            .first;
        final decoration =
            tester.widget<Container>(row).foregroundDecoration!
                as BoxDecoration;
        return decoration.border! as Border;
      }

      final finding = borderOf('line 5');
      expect(finding.top.width, 2);
      expect(finding.bottom.width, 2);
      final related = borderOf('line 6');
      expect(related.left.width, greaterThanOrEqualTo(2));
      expect(related.top, BorderSide.none);
      for (final side in [finding.top, related.left]) {
        expect(
          wcagContrast(side.color, scheme.surface),
          greaterThanOrEqualTo(3),
        );
      }
    });

    testWidgets('the report excerpt strip, ${brightness.name}: its label at '
        'least 7:1 under high contrast and at least the standard build', (
      tester,
    ) async {
      await _pump(
        tester,
        brightness: brightness,
        highContrast: false,
        violation: _fromReport,
      );
      final label = L10N
          .of(
            tester.element(find.byType(SourcePreviewPane)),
          )
          .sourcePreviewFromReport;
      final standard = _ratio(tester, label);

      await _pump(
        tester,
        brightness: brightness,
        highContrast: true,
        violation: _fromReport,
      );
      final high = _ratio(tester, label);
      expect(high, greaterThanOrEqualTo(7));
      expect(high, greaterThanOrEqualTo(standard));
      expect(tester.takeException(), isNull);
    });
  }
}
