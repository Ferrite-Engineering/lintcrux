// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// LOCALE_SWEEP_EXEMPT: layout regression test (the bottom region's height
// with the dock maximized and restored); finds the button by key, asserts no
// localized copy.
import 'package:crux_cxp/crux_cxp.dart';
import 'package:crux_cxp_ui/crux_cxp_ui.dart';
import 'package:crux_material/crux_material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/features/viewer/providers/bottom_dock_maximized_provider.dart';
import 'package:lintcrux/features/viewer/providers/panel_layout_provider.dart';
import 'package:lintcrux/features/viewer/widgets/lintcrux_ide_layout.dart';
import 'package:lintcrux/features/workspace/widgets/lintcrux_docks.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/remote/cxp/lintcrux_cxp_binding.dart';

import '../../../support/telemetry_test_store.dart';

/// The bottom dock's maximize button, which only WaveCrux's bottom dock had:
/// it raises the dock to the window's height (less the center floor), and a
/// second press, a divider drag or a collapse restores the stored height.
void main() {
  testWidgets('maximize raises the bottom dock and restore brings it back', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1400, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...telemetryDeclinedOverrides(),
          cruxCxpProductBindingProvider.overrideWithValue(kLintcruxCxpBinding),
          cruxCxpPeersProvider.overrideWithValue(const <PeerIdentity>[]),
          cruxCxpServerStatusProvider.overrideWithValue((
            running: false,
            port: null,
            problem: null,
          )),
          cruxCxpUnreachablePeersProvider.overrideWith(
            (_) => Stream<List<CxpDialFailure>>.value(const <CxpDialFailure>[]),
          ),
          cruxCxpRuntimeProvider.overrideWith((_) async => null),
        ],
        child: MaterialApp(
          localizationsDelegates: L10N.localizationsDelegates,
          supportedLocales: L10N.supportedLocales,
          home: Scaffold(
            body: SizedBox.expand(
              child: Consumer(
                builder: (context, ref, _) {
                  container = ProviderScope.containerOf(context);
                  return LintcruxIdeLayout(
                    ruleBrowserBuilder: (_, _) => const SizedBox(),
                    violationsBuilder: (_, _) => const SizedBox(),
                    violationDetailsBuilder: (_, _) => const SizedBox(),
                    runLogBuilder: (_, _) => const LintcruxBottomDock(),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    container
        .read(panelLayoutProvider.notifier)
        .setRunLogVisible(visible: true);
    await tester.pump();
    await tester.pump();

    double dockHeight() =>
        tester.getSize(find.byType(LintcruxBottomDock)).height;
    final normal = dockHeight();
    final button = find.byKey(const ValueKey('cruxDockMaximize'));
    expect(button, findsOneWidget);

    await tester.tap(button);
    await tester.pump();
    await tester.pump();
    expect(container.read(bottomDockMaximizedProvider), isTrue);
    // The window less the center floor: far more than the stored height.
    expect(dockHeight(), greaterThan(normal * 2));

    await tester.tap(button);
    await tester.pump();
    await tester.pump();
    expect(container.read(bottomDockMaximizedProvider), isFalse);
    expect(dockHeight(), closeTo(normal, 1));
    expect(tester.takeException(), isNull);
  });
}
