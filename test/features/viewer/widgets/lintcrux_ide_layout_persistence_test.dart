// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0
//
// LOCALE_SWEEP_EXEMPT: persistence test; the panes are empty boxes and it
// asserts sizes and stored values, not any label.

import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_settings/crux_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/panel_layout_state.dart';
import 'package:lintcrux/features/viewer/providers/panel_layout_provider.dart';
import 'package:lintcrux/features/viewer/widgets/lintcrux_ide_layout.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_codec.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_provider.dart';
import 'package:panes/panes.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _harness(SharedPreferences prefs, {PanelLayoutState? launched}) {
  return ProviderScope(
    overrides: [
      panelLayoutSettingsServiceProvider.overrideWithValue(
        SettingsService<PanelLayoutState>(
          const PanelLayoutSettingsCodec(),
          prefsOverride: prefs,
        ),
      ),
      if (launched != null)
        launchPanelLayoutProvider.overrideWithValue(launched),
    ],
    child: MaterialApp(
      localizationsDelegates: const [
        L10N.delegate,
        cruxMaterialLocalizationsDelegate,
        GlobalWidgetsLocalizations.delegate,
        cruxCupertinoLocalizationsDelegate,
      ],
      supportedLocales: L10N.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 1400,
          height: 800,
          child: LintcruxIdeLayout(
            ruleBrowserBuilder: (context, _) => const SizedBox.expand(),
            violationsBuilder: (context, _) => const SizedBox.expand(),
            violationDetailsBuilder: (context, _) => const SizedBox.expand(),
            runLogBuilder: (context, _) => const SizedBox.expand(),
          ),
        ),
      ),
    ),
  );
}

Future<PanelLayoutState> _stored(SharedPreferences prefs) =>
    // Decode through the codec itself; the codec test that loads a
    // hand-written literal pins the format.
    const PanelLayoutSettingsCodec().load(prefs);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  testWidgets('dragging the rule browser divider persists its width', (
    tester,
  ) async {
    final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
    await tester.pumpWidget(_harness(prefs));
    await tester.pumpAndSettle();
    expect(prefs.getString(PanelLayoutSettingsCodec.prefsKey), isNull);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(LintcruxIdeLayout)),
    );
    expect(container.read(panelLayoutProvider).ruleBrowserWidth, isNull);

    // A splitter drag reaches the layout as one controller size update per
    // frame; drive the live controller the way the gesture does.
    final controller = tester
        .widget<IdeLayout>(find.byType(IdeLayout))
        .controller;
    for (var width = 280.0; width <= 340; width += 10) {
      controller.rootController.updateSize(
        IdePane.left.id,
        PaneSize.pixel(width),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      container.read(panelLayoutProvider).ruleBrowserWidth,
      340,
      reason: 'the drag reached the notifier',
    );
    expect(
      prefs.getString(PanelLayoutSettingsCodec.prefsKey),
      isNull,
      reason: 'nothing is written while the drag runs',
    );

    await tester.pump(kPanelLayoutPersistDebounce);
    await tester.pump();

    final saved = await _stored(prefs);
    expect(saved.ruleBrowserWidth, 340);
  });

  testWidgets('a layout from the previous launch is what the panes draw', (
    tester,
  ) async {
    final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
    await tester.pumpWidget(
      _harness(
        prefs,
        launched: const PanelLayoutState(
          ruleBrowserWidth: 333,
          runLogVisible: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(LintcruxIdeLayout)),
    );
    expect(container.read(panelLayoutProvider).ruleBrowserWidth, 333);
    expect(container.read(panelLayoutProvider).runLogVisible, isFalse);
    final layout = tester.widget<IdeLayout>(find.byType(IdeLayout));
    expect(
      layout.controller.rootController.isVisible(IdePane.left.id),
      isTrue,
    );
    expect(
      layout.controller.centerController.isVisible(IdePane.bottom.id),
      isFalse,
    );
  });
}
