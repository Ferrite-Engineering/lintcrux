// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_settings/crux_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/domain/models/panel_layout_state.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_codec.dart';

/// The [SettingsService] that reads and writes the viewer's panel layout.
///
/// Override in tests with a `SettingsService(codec, prefsOverride: prefs)` so
/// the round trip runs against `SharedPreferences.setMockInitialValues` rather
/// than the platform plugin.
final Provider<SettingsService<PanelLayoutState>>
panelLayoutSettingsServiceProvider =
    Provider<SettingsService<PanelLayoutState>>(
      (_) => const SettingsService<PanelLayoutState>(
        PanelLayoutSettingsCodec(),
      ),
      name: 'panelLayoutSettingsServiceProvider',
    );

/// The panel layout persisted when this launch started.
///
/// `PanelLayoutNotifier.build` reads it **synchronously**, so the first frame
/// of the first tab draws its panes at the saved sizes rather than jumping to
/// them a moment later. `bootstrap` resolves [loadPanelLayout] once, before
/// `runApp`, and overrides this, in the web scope as well (browser storage
/// holds it); tests get the defaults with no storage call at all. The reasons the
/// value is a plain one rather than a future are in
/// `launchRestoreDecisionProvider`.
final Provider<PanelLayoutState> launchPanelLayoutProvider =
    Provider<PanelLayoutState>(
      (_) => PanelLayoutSettingsCodec.defaultValue,
      name: 'launchPanelLayoutProvider',
    );

/// Loads the persisted panel layout, or the defaults on any failure.
///
/// A failure means no preferences backend; opening with every pane at its
/// default size is the only safe reading of that.
///
/// [service] is injectable for tests; production passes nothing.
Future<PanelLayoutState> loadPanelLayout({
  SettingsService<PanelLayoutState>? service,
}) async {
  try {
    return await (service ??
            const SettingsService<PanelLayoutState>(
              PanelLayoutSettingsCodec(),
            ))
        .load();
  } on Object {
    return PanelLayoutSettingsCodec.defaultValue;
  }
}
