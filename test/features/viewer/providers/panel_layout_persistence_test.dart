// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_settings/crux_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/panel_layout_state.dart';
import 'package:lintcrux/features/viewer/providers/panel_layout_provider.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_codec.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A container the way `bootstrap` builds one: the layout the previous launch
/// stored is read first and handed to [launchPanelLayoutProvider].
Future<ProviderContainer> _launch(SharedPreferences prefs) async {
  final service = SettingsService<PanelLayoutState>(
    const PanelLayoutSettingsCodec(),
    prefsOverride: prefs,
  );
  final launched = await loadPanelLayout(service: service);
  return ProviderContainer(
    overrides: [
      panelLayoutSettingsServiceProvider.overrideWithValue(service),
      launchPanelLayoutProvider.overrideWithValue(launched),
    ],
  );
}

String? _stored(SharedPreferences prefs) =>
    prefs.getString(PanelLayoutSettingsCodec.prefsKey);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('panel layout across launches', () {
    test('sizes and visibility survive a restart', () async {
      final prefs = await SharedPreferences.getInstance();

      final first = await _launch(prefs);
      first.read(panelLayoutProvider.notifier)
        ..setRuleBrowserWidth(333)
        ..setViolationDetailsWidth(277)
        ..setRunLogHeight(145)
        ..setRunLogVisible(visible: false)
        ..setViolationDetailsVisible(visible: false);
      // Disposing the container flushes the pending write (tests and tab
      // teardown); a real quit relies on the debounce having fired.
      first.dispose();
      await Future<void>.delayed(Duration.zero);

      final second = await _launch(prefs);
      addTearDown(second.dispose);
      final layout = second.read(panelLayoutProvider);
      expect(layout.ruleBrowserWidth, 333);
      expect(layout.violationDetailsWidth, 277);
      expect(layout.runLogHeight, 145);
      expect(layout.runLogVisible, isFalse);
      expect(layout.violationDetailsVisible, isFalse);
      expect(layout.ruleBrowserVisible, isTrue);
    });

    test('a launch with nothing stored opens at the defaults', () async {
      final prefs = await SharedPreferences.getInstance();
      final container = await _launch(prefs);
      addTearDown(container.dispose);
      expect(container.read(panelLayoutProvider), const PanelLayoutState());
    });

    test('the cross-probe panel does not come back', () async {
      final prefs = await SharedPreferences.getInstance();
      final first = await _launch(prefs);
      first.read(panelLayoutProvider.notifier)
        ..setCrossProbeVisible(visible: true)
        ..setRunLogHeight(190);
      first.dispose();
      await Future<void>.delayed(Duration.zero);

      final second = await _launch(prefs);
      addTearDown(second.dispose);
      final layout = second.read(panelLayoutProvider);
      expect(layout.crossProbeVisible, isFalse);
      expect(layout.runLogHeight, 190);
    });

    test('toggling only the cross-probe panel writes nothing', () async {
      final prefs = await SharedPreferences.getInstance();
      final container = await _launch(prefs);
      container.read(panelLayoutProvider.notifier).toggleCrossProbe();
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(_stored(prefs), isNull);
    });

    test('a corrupt store opens at the defaults and is repaired by the next '
        'change', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PanelLayoutSettingsCodec.prefsKey: '{{{',
      });
      final prefs = await SharedPreferences.getInstance();
      final first = await _launch(prefs);
      expect(first.read(panelLayoutProvider), const PanelLayoutState());
      first.read(panelLayoutProvider.notifier).setRuleBrowserWidth(300);
      first.dispose();
      await Future<void>.delayed(Duration.zero);

      final second = await _launch(prefs);
      addTearDown(second.dispose);
      expect(second.read(panelLayoutProvider).ruleBrowserWidth, 300);
    });
  });

  group('panel layout write', () {
    testWidgets('a drag writes once, after it settles', (tester) async {
      final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
      final container = ProviderContainer(
        overrides: [
          panelLayoutSettingsServiceProvider.overrideWithValue(
            SettingsService<PanelLayoutState>(
              const PanelLayoutSettingsCodec(),
              prefsOverride: prefs,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(panelLayoutProvider.notifier);

      // One setter call per drag frame.
      for (var width = 250.0; width <= 350; width += 5) {
        notifier.setRuleBrowserWidth(width);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(_stored(prefs), isNull, reason: 'nothing while the drag runs');

      await tester.pump(kPanelLayoutPersistDebounce);
      expect(
        _stored(prefs),
        PanelLayoutSettingsCodec.encode(
          const PanelLayoutState(ruleBrowserWidth: 350),
        ),
      );
    });

    test('a failing store does not break the layout', () async {
      final container = ProviderContainer(
        overrides: [
          panelLayoutSettingsServiceProvider.overrideWithValue(
            const _ThrowingSaveService(),
          ),
        ],
      );
      container.read(panelLayoutProvider.notifier).setRunLogHeight(210);
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      // Reaching here without an uncaught async error is the assertion.
    });
  });
}

class _ThrowingSaveService extends SettingsService<PanelLayoutState> {
  const _ThrowingSaveService() : super(const PanelLayoutSettingsCodec());

  @override
  Future<void> save(PanelLayoutState settings) =>
      throw StateError('no prefs backend');
}
