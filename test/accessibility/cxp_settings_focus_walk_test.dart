// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// What a screen reader user hears in Settings > CXP Cross-Probe, asserted.
//
// The section is the suite's shared one, bound to LintCrux and wired with the
// directed cross-probe's foreground hand-off as the product's overrides wire it
// on a desktop, so the bring-forward switch is walked too. The transcript under
// `goldens/` is what the focus walk records, in text and independent of the
// renderer; a change in what is announced shows up as a diff there. Rewrite it
// with `flutter test --update-goldens test/accessibility/cxp_settings_focus_walk_test.dart`
// and read the diff before committing it.

import 'package:crux_a11y/crux_a11y_testing.dart';
import 'package:crux_cxp_ui/crux_cxp_ui.dart';
import 'package:crux_ide_layout/crux_ide_layout.dart' show CruxDesktopTokens;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/features/remote/providers/lintcrux_cxp_overrides.dart'
    show kLintcruxForegroundHandoff;
import 'package:lintcrux/features/settings/widgets/settings_remote_control_section.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/remote/cxp/lintcrux_cxp_binding.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets(
    'the CXP settings are one named Tab stop per control, in order',
    (tester) async {
      final handle = tester.ensureSemantics();
      tester.view
        ..physicalSize = const Size(1600, 1000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cruxCxpProductBindingProvider.overrideWithValue(
              kLintcruxCxpBinding,
            ),
            cruxCxpTransportAvailableProvider.overrideWithValue(false),
            cruxCxpLaunchSettingsProvider.overrideWithValue(
              const CruxCxpSettings(enabled: true, port: 54324),
            ),
            cruxCxpServerStatusProvider.overrideWithValue((
              running: true,
              port: 54324,
              problem: null,
            )),
            cruxCxpForegroundHandoffProvider.overrideWithValue(
              kLintcruxForegroundHandoff,
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(
              extensions: const <ThemeExtension<dynamic>>[CruxDesktopTokens()],
            ),
            localizationsDelegates: const [
              L10N.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: L10N.supportedLocales,
            home: const Scaffold(body: SettingsRemoteControlSection()),
          ),
        ),
      );
      await tester.pump();

      final walk = await walkFocus(tester);
      expectCleanFocusWalk(walk, context: 'Settings > CXP Cross-Probe');
      final lines = walk.stops.map((s) => s.line).toList();
      for (final named in const <String>[
        'Enable CXP server',
        'CXP port',
        'Request attention on cross-probe',
        'Broadcast selection automatically',
        'Bring the target forward on a directed cross-probe',
      ]) {
        expect(
          lines.any((line) => line.contains(named)),
          isTrue,
          reason: '"$named" is not a named Tab stop:\n${walk.transcript}',
        );
      }
      expectFocusWalkGolden(
        walk,
        'test/accessibility/goldens/settings_cxp.txt',
      );
      handle.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
