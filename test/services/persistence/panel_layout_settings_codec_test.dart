// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:crux_settings/crux_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/panel_layout_state.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_codec.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<PanelLayoutState> _loadStored(Object? stored) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    PanelLayoutSettingsCodec.prefsKey: ?stored,
  });
  final prefs = await SharedPreferences.getInstance();
  return await const PanelLayoutSettingsCodec().load(prefs);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('PanelLayoutSettingsCodec', () {
    test('defaults when nothing is stored', () async {
      expect(await _loadStored(null), const PanelLayoutState());
    });

    test('round-trips visibility and every size', () async {
      final prefs = await SharedPreferences.getInstance();
      const codec = PanelLayoutSettingsCodec();
      const layout = PanelLayoutState(
        ruleBrowserVisible: false,
        violationDetailsVisible: false,
        runLogVisible: false,
        ruleBrowserWidth: 312.5,
        violationDetailsWidth: 401,
        runLogHeight: 188,
      );
      await codec.save(prefs, layout);
      expect(await codec.load(prefs), layout);
    });

    test('reads the stored format, written out by hand', () async {
      // A literal written outside the codec: renaming a key in the codec
      // would silently orphan every layout saved by an earlier release.
      final loaded = await _loadStored(
        '{"ruleBrowserVisible":false,"violationDetailsVisible":false,'
        '"runLogVisible":false,"ruleBrowserWidth":301,'
        '"violationDetailsWidth":302,"runLogHeight":303}',
      );
      expect(
        loaded,
        const PanelLayoutState(
          ruleBrowserVisible: false,
          violationDetailsVisible: false,
          runLogVisible: false,
          ruleBrowserWidth: 301,
          violationDetailsWidth: 302,
          runLogHeight: 303,
        ),
      );
    });

    test('writes the keys the stored format names', () async {
      final prefs = await SharedPreferences.getInstance();
      await const PanelLayoutSettingsCodec().save(
        prefs,
        const PanelLayoutState(
          ruleBrowserVisible: false,
          violationDetailsVisible: false,
          runLogVisible: false,
          ruleBrowserWidth: 301,
          violationDetailsWidth: 302,
          runLogHeight: 303,
        ),
      );
      final decoded =
          jsonDecode(prefs.getString(PanelLayoutSettingsCodec.prefsKey)!)
              as Map<String, Object?>;
      expect(decoded, <String, Object?>{
        'ruleBrowserVisible': false,
        'violationDetailsVisible': false,
        'runLogVisible': false,
        'ruleBrowserWidth': 301,
        'violationDetailsWidth': 302,
        'runLogHeight': 303,
      });
    });

    test('an unset size stays unset across a round trip', () async {
      final prefs = await SharedPreferences.getInstance();
      const codec = PanelLayoutSettingsCodec();
      const layout = PanelLayoutState(ruleBrowserWidth: 300);
      await codec.save(prefs, layout);
      final loaded = await codec.load(prefs);
      expect(loaded.ruleBrowserWidth, 300);
      expect(loaded.violationDetailsWidth, isNull);
      expect(loaded.runLogHeight, isNull);
    });

    test('the cross-probe panel is session-only', () async {
      final prefs = await SharedPreferences.getInstance();
      const codec = PanelLayoutSettingsCodec();
      await codec.save(
        prefs,
        const PanelLayoutState(crossProbeVisible: true, runLogHeight: 150),
      );
      final loaded = await codec.load(prefs);
      expect(loaded.crossProbeVisible, isFalse);
      expect(loaded.runLogHeight, 150);
      expect(
        prefs.getString(PanelLayoutSettingsCodec.prefsKey),
        isNot(contains('crossProbe')),
      );
    });

    test('garbage reads as the defaults', () async {
      for (final stored in <Object>[
        '',
        'not json',
        '[1, 2, 3]',
        '"a string"',
        '42',
        'null',
        '{"ruleBrowserVisible":',
        3, // the wrong prefs type under the key
        true,
      ]) {
        expect(
          await _loadStored(stored),
          const PanelLayoutState(),
          reason: '$stored',
        );
      }
    });

    test('a field of the wrong type reads as that field default', () async {
      final loaded = await _loadStored(
        '{"ruleBrowserVisible":"no","violationDetailsVisible":false,'
        '"runLogVisible":0,"ruleBrowserWidth":"wide",'
        '"violationDetailsWidth":260,"runLogHeight":null}',
      );
      expect(loaded.ruleBrowserVisible, isTrue);
      expect(loaded.violationDetailsVisible, isFalse);
      expect(loaded.runLogVisible, isTrue);
      expect(loaded.ruleBrowserWidth, isNull);
      expect(loaded.violationDetailsWidth, 260);
      expect(loaded.runLogHeight, isNull);
    });

    test('sizes clamp to the pane bounds', () async {
      final loaded = await _loadStored(
        '{"ruleBrowserWidth":-30,"violationDetailsWidth":0,'
        '"runLogHeight":1e9}',
      );
      expect(loaded.ruleBrowserWidth, PanelLayoutSettingsCodec.minPaneSize);
      expect(
        loaded.violationDetailsWidth,
        PanelLayoutSettingsCodec.minPaneSize,
      );
      expect(loaded.runLogHeight, PanelLayoutSettingsCodec.maxPaneSize);
    });

    test('a size that is not a finite number reads as the default', () async {
      // `jsonDecode` rejects NaN and Infinity literals, so a hand-edited file
      // can only get them in as a number too large for a double.
      final loaded = await _loadStored(
        '{"ruleBrowserWidth":1e999,"runLogHeight":-1e999}',
      );
      expect(loaded.ruleBrowserWidth, isNull);
      expect(loaded.runLogHeight, isNull);
    });

    test('saving never writes a size outside the bounds', () async {
      final prefs = await SharedPreferences.getInstance();
      const codec = PanelLayoutSettingsCodec();
      await codec.save(
        prefs,
        const PanelLayoutState(
          ruleBrowserWidth: double.nan,
          runLogHeight: 1,
          violationDetailsWidth: double.infinity,
        ),
      );
      final loaded = await codec.load(prefs);
      expect(loaded.ruleBrowserWidth, isNull);
      expect(loaded.runLogHeight, PanelLayoutSettingsCodec.minPaneSize);
      expect(loaded.violationDetailsWidth, isNull);
    });
  });

  group('loadPanelLayout', () {
    test('reads the stored layout through the service', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PanelLayoutSettingsCodec.prefsKey:
            '{"runLogVisible":false,"runLogHeight":222}',
      });
      final prefs = await SharedPreferences.getInstance();
      final loaded = await loadPanelLayout(
        service: SettingsService<PanelLayoutState>(
          const PanelLayoutSettingsCodec(),
          prefsOverride: prefs,
        ),
      );
      expect(loaded.runLogVisible, isFalse);
      expect(loaded.runLogHeight, 222);
    });

    test('a failing store reads as the defaults', () async {
      final loaded = await loadPanelLayout(service: const _ThrowingService());
      expect(loaded, const PanelLayoutState());
    });
  });
}

class _ThrowingService extends SettingsService<PanelLayoutState> {
  const _ThrowingService() : super(const PanelLayoutSettingsCodec());

  @override
  Future<PanelLayoutState> load() => throw StateError('no prefs backend');
}
