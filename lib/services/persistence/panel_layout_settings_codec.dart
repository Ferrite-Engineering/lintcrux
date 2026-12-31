// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:crux_settings/crux_settings.dart';
import 'package:lintcrux/domain/models/panel_layout_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// `SharedPreferences` codec for the viewer's panel layout
/// ([PanelLayoutState]): which of the rule browser, violation details and run
/// log panes are visible, and the rule browser width, violation details width
/// and run log height the user dragged them to.
///
/// A [SettingsCodec] over the single value, for the reason
/// `AutoUpdateCheckSettingsCodec` gives: open core persists settings field by
/// field. The value is one JSON object under [prefsKey].
///
/// **What is stored.** The three visibility flags and the three sizes. Not
/// [PanelLayoutState.crossProbeVisible]: the cross-probe panel is opened on
/// demand and a launch starts with it closed, whatever it was at quit. The
/// bottom dock's maximized flag lives in its own provider and is not stored
/// either.
///
/// **What is read.** A missing key, a value that is not a JSON object, or a
/// field of the wrong type reads as that field's default. A size is clamped to
/// [minPaneSize]..[maxPaneSize]; a size that is not a finite number reads as
/// the panes default (`null`). A stored layout can therefore never hide a pane
/// behind a zero-width sliver or push one off screen on a launch.
class PanelLayoutSettingsCodec implements SettingsCodec<PanelLayoutState> {
  /// Const constructor: the codec is stateless.
  const PanelLayoutSettingsCodec();

  /// `SharedPreferences` key holding the persisted layout.
  static const String prefsKey = 'settings.lintcrux.panelLayout';

  /// The value used when nothing has been persisted yet.
  static const PanelLayoutState defaultValue = PanelLayoutState();

  /// The smallest pane size, in logical pixels, a stored value may take.
  static const double minPaneSize = 48;

  /// The largest pane size, in logical pixels, a stored value may take. The
  /// layout's own fit clamp caps a pane at the window minus the centre floor,
  /// so this only bounds a corrupt value.
  static const double maxPaneSize = 4000;

  @override
  Future<PanelLayoutState> load(SharedPreferences prefs) async {
    final String? raw;
    try {
      raw = prefs.getString(prefsKey);
    } on Object {
      // A value of the wrong type under the key; see
      // `AutoUpdateCheckSettingsCodec.load`.
      return defaultValue;
    }
    if (raw == null) return defaultValue;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return defaultValue;
    }
    if (decoded is! Map<String, Object?>) return defaultValue;
    return PanelLayoutState(
      ruleBrowserVisible: _flag(decoded['ruleBrowserVisible']),
      violationDetailsVisible: _flag(decoded['violationDetailsVisible']),
      runLogVisible: _flag(decoded['runLogVisible']),
      ruleBrowserWidth: _size(decoded['ruleBrowserWidth']),
      violationDetailsWidth: _size(decoded['violationDetailsWidth']),
      runLogHeight: _size(decoded['runLogHeight']),
    );
  }

  @override
  Future<void> save(SharedPreferences prefs, PanelLayoutState settings) =>
      prefs.setString(prefsKey, encode(settings));

  /// The stored form of [settings]: the persisted fields only, with an unset
  /// size left out.
  static String encode(PanelLayoutState settings) => jsonEncode(
    <String, Object>{
      'ruleBrowserVisible': settings.ruleBrowserVisible,
      'violationDetailsVisible': settings.violationDetailsVisible,
      'runLogVisible': settings.runLogVisible,
      if (_size(settings.ruleBrowserWidth) case final double w)
        'ruleBrowserWidth': w,
      if (_size(settings.violationDetailsWidth) case final double w)
        'violationDetailsWidth': w,
      if (_size(settings.runLogHeight) case final double h) 'runLogHeight': h,
    },
  );

  /// A visibility flag: every pane is visible unless the store says `false`.
  static bool _flag(Object? stored) => stored is! bool || stored;

  /// A size in logical pixels, or null for "the panes default".
  static double? _size(Object? stored) {
    if (stored is! num) return null;
    final value = stored.toDouble();
    if (!value.isFinite) return null;
    return value.clamp(minPaneSize, maxPaneSize);
  }
}
