// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

@TestOn('browser')
library;

import 'dart:ui' show ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/app.dart';
import 'package:lintcrux/core/cli/cli_args.dart';
import 'package:lintcrux/core/cli/cli_args_provider.dart';
import 'package:lintcrux/core/theme/lintcrux_color_theme_bootstrap.dart';
import 'package:lintcrux/core/theme/lintcrux_theme_tokens.dart';
import 'package:lintcrux/features/eula/lintcrux_eula_overrides.dart';
import 'package:lintcrux/features/telemetry/lintcrux_telemetry_overrides.dart';
import 'package:lintcrux/features/web_viewer/screens/web_landing_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The browser viewer's first visit: the agreement, then the usage-statistics
/// disclosure, then the landing screen, with no error on the way.
///
/// Runs in a real browser (`tool/run_web_tests.sh`), because the web branch of
/// `bootstrap` and of `LintcruxApp` only exists when `kIsWeb` is true. The
/// scope carries exactly the overrides `bootstrap` installs on the web, over a
/// fresh browser profile (empty preferences): nothing is seeded, so both gates
/// mount the way they do for a first-time visitor.
///
/// Semantics are on, as they are when a screen reader or a browser automation
/// tool reads the page. Then the button just pressed holds the browser's
/// focus, and when its dialog goes the engine can report focus entering the
/// view while the frame's semantics are flushed, after the dialog was
/// deactivated and before it is unmounted. Flutter 3.47's web engine sent
/// that event with a forward direction, and the deployed 2.0.0 viewer logged
/// "Null check operator used on a null value" on answering the disclosure:
/// the View measured the closed dialog's focus nodes, whose render objects
/// were already detached. The test sends the same event at the same moment.
void main() {
  setUp(() {
    // As `bootstrap` does before it builds the scope.
    registerLintcruxThemeTokens();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    PackageInfo.setMockInitialValues(
      appName: 'lintcrux',
      packageName: 'com.ferrite.lintcrux',
      version: '0.0.0',
      buildNumber: '0',
      buildSignature: '',
    );
  });

  /// Pumps frames for [total] without waiting for the tree to settle: the
  /// landing screen keeps a progress indicator running while assets load.
  Future<void> pumpFor(WidgetTester tester, Duration total) async {
    const step = Duration(milliseconds: 50);
    for (var t = Duration.zero; t < total; t += step) {
      await tester.pump(step);
    }
  }

  testWidgets('a first visit reaches the landing screen without an error', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1600, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();

    // Every error the framework reports. Forwarded, so the binding still
    // records each one for takeException.
    final reported = <String>[];
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      reported.add(details.exceptionAsString());
      previous?.call(details);
    };
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            cliArgsProvider.overrideWithValue(CliArgs.empty),
            ...lintcruxPhase5Overrides(),
            ...lintcruxEulaOverrides,
            ...lintcruxTelemetryOverrides,
            lintcruxCruxColorThemeOverride,
          ],
          child: const LintcruxApp(),
        ),
      );
      await pumpFor(tester, const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('cruxEulaDialog')), findsOneWidget);

      // A browser has a mouse: it hovers before it clicks, and it is still
      // over the dialog's controls when the dialog goes away.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      final semanticsOwner =
          tester.binding.renderViews.single.owner!.semanticsOwner!;

      // Clicks [target]. With [closesDialog], the frame the release lands in
      // carries the engine's focus event, sent from inside its semantics
      // flush.
      Future<void> click(Finder target, {bool closesDialog = false}) async {
        final at = tester.getCenter(target);
        await mouse.moveTo(at);
        await tester.pump();
        await mouse.down(at);
        await tester.pump();
        var sent = false;
        void focusEntersView() {
          if (sent) return;
          sent = true;
          tester.binding.handleViewFocusChanged(
            ViewFocusEvent(
              viewId: tester.view.viewId,
              state: ViewFocusState.focused,
              direction: ViewFocusDirection.forward,
            ),
          );
        }

        if (closesDialog) semanticsOwner.addListener(focusEntersView);
        await mouse.up();
        // The press lands, the store writes, and the gate rebuilds without
        // its dialog a frame or two later.
        for (var i = 0; i < 5 && !sent; i++) {
          await tester.pump();
        }
        semanticsOwner.removeListener(focusEntersView);
        if (closesDialog) {
          expect(sent, isTrue, reason: 'the focus event was sent');
        }
      }

      await click(find.byKey(const Key('cruxEulaAcceptCheckbox')));
      await click(
        find.byKey(const Key('cruxEulaAcceptButton')),
        closesDialog: true,
      );
      expect(tester.takeException(), isNull);
      await pumpFor(tester, const Duration(seconds: 1));
      expect(
        reported,
        isEmpty,
        reason: 'no error reported after the agreement was accepted',
      );
      expect(find.byKey(const Key('cruxEulaDialog')), findsNothing);
      // Past the beta the disclosure follows the agreement.
      expect(find.byKey(const Key('telemetryConsentDialog')), findsOneWidget);

      await click(
        find.byKey(const Key('telemetryConsentContinueButton')),
        closesDialog: true,
      );
      expect(tester.takeException(), isNull);
      await pumpFor(tester, const Duration(seconds: 1));
      expect(
        reported,
        isEmpty,
        reason: 'no error reported after the disclosure was answered',
      );
      expect(find.byKey(const Key('telemetryConsentDialog')), findsNothing);
      expect(find.byType(WebLandingScreen), findsOneWidget);
    } finally {
      FlutterError.onError = previous;
      semantics.dispose();
    }
  });
}
