// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/domain/models/violation_table_state.dart';
import 'package:lintcrux/features/violations/providers/selected_violation_provider.dart';
import 'package:lintcrux/features/violations/providers/violation_table_provider.dart';
import 'package:lintcrux/features/violations/widgets/violation_table_row.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/plugins/violation_context_menu_provider.dart';

import '../../../support/wcag_contrast.dart';

// The violation row's selection cues under high contrast. The row's cells are
// the surface's text (`onSurface`); the high-contrast scheme turns the
// container colours the other way (light on dark, dark on light), so the
// standard build's opaque primary container (the inspected row) and
// secondary container (a checked row) under that text fall to about 2:1.
// Each cell must read at 7:1 or better, and at least as well as it does in
// the standard build of the same brightness.
//
// LOCALE_SWEEP_EXEMPT: colour ratios only, the same in every locale; the
// row's locale sweep is violation_table_row_test.dart's.

const _violation = Violation(
  engineId: 'verilator',
  ruleId: 'verilator/WIDTH',
  severity: Severity.warning,
  message: 'width mismatch',
  location: SourceLocation(file: '/x/y.sv', line: 3, column: 1),
);

const _cells = <String>[
  'verilator',
  'verilator/WIDTH',
  '/x/y.sv',
  '3',
  'width mismatch',
];

enum _Cue { inspected, checked, inspectedAndChecked }

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required bool highContrast,
  required _Cue cue,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        violationContextMenuEntriesProvider.overrideWithValue(
          const <ViolationContextMenuEntry>[],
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
          const Scaffold(
            body: Center(
              child: SizedBox(
                width: 900,
                child: ViolationTableRow(violation: _violation),
              ),
            ),
          ),
          brightness: brightness,
          highContrast: highContrast,
        ),
      ),
    ),
  );
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ViolationTableRow)),
  );
  if (cue != _Cue.checked) {
    container.read(selectedViolationProvider.notifier).select(_violation);
  }
  if (cue != _Cue.inspected) {
    container
        .read(violationTableStateProvider.notifier)
        .toggleSelection(ViolationTableState.idOf(_violation));
  }
  await tester.pumpAndSettle();
}

ColorScheme _scheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(ViolationTableRow))).colorScheme;

Map<String, double> _ratios(WidgetTester tester) {
  final surface = _scheme(tester).surface;
  return {
    for (final cell in _cells)
      cell: drawnTextContrast(tester, find.text(cell), base: surface),
  };
}

BoxDecoration _background(WidgetTester tester) =>
    tester
            .widget<DecoratedBox>(
              find.byKey(const ValueKey('violationRowBackground')),
            )
            .decoration
        as BoxDecoration;

void main() {
  for (final brightness in Brightness.values) {
    for (final cue in _Cue.values) {
      testWidgets('${cue.name} row, ${brightness.name}: every cell at least '
          '7:1 under high contrast and at least the standard build', (
        tester,
      ) async {
        await _pump(
          tester,
          brightness: brightness,
          highContrast: false,
          cue: cue,
        );
        final standard = _ratios(tester);

        await _pump(
          tester,
          brightness: brightness,
          highContrast: true,
          cue: cue,
        );
        final high = _ratios(tester);

        for (final cell in _cells) {
          expect(
            high[cell],
            greaterThanOrEqualTo(7),
            reason: '"$cell" under high contrast',
          );
          expect(
            high[cell],
            greaterThanOrEqualTo(standard[cell]!),
            reason: '"$cell" under high contrast against the standard build',
          );
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('inspected row, ${brightness.name}: under high contrast a '
        '2 px ring in the text colour marks it, at least 3:1 on the '
        'surface', (tester) async {
      await _pump(
        tester,
        brightness: brightness,
        highContrast: true,
        cue: _Cue.inspected,
      );
      final scheme = _scheme(tester);
      final border = _background(tester).border! as Border;
      expect(border.top.width, 2);
      expect(border.left.width, 2);
      expect(border.top.color, scheme.onSurface);
      expect(
        wcagContrast(border.top.color, scheme.surface),
        greaterThanOrEqualTo(3),
      );
    });
  }
}
