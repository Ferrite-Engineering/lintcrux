// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_material/crux_material.dart';
import 'package:crux_theme/crux_theme.dart';
import 'package:lintcrux/core/theme/lintcrux_colors.dart';

/// Builders for the LintCrux themes: the brand seed and canvas colours over
/// `cruxThemeForDevice` (Crux Desktop on macOS, Windows, Linux and web; plain
/// Material 3 on iOS and Android).
///
/// Both light and dark themes are derived from a single brand seed
/// ([LintcruxColors.brandSeed], "lint blue" — matching the LintCrux
/// marketing website). Dark is the default — engineers stare at lint
/// dashboards for hours, and dark chrome is the engineering-tool
/// convention shared with WaveCrux, NetCrux, and SimCrux.
abstract final class LintcruxTheme {
  /// Light Material 3 theme.
  static ThemeData light() => _build(Brightness.light);

  /// Dark Material 3 theme — the LintCrux default.
  static ThemeData dark() => _build(Brightness.dark);

  /// High-contrast light theme, applied by [MaterialApp] when the OS
  /// "increase contrast" accessibility setting is on. Same brand seed as
  /// [light], through the suite's `cruxHighContrastColorScheme`.
  static ThemeData highContrastLight() =>
      _build(Brightness.light, highContrast: true);

  /// High-contrast dark theme, applied by [MaterialApp] when the OS
  /// "increase contrast" accessibility setting is on. Same brand seed as
  /// [dark], through the suite's `cruxHighContrastColorScheme`.
  static ThemeData highContrastDark() =>
      _build(Brightness.dark, highContrast: true);

  static ThemeData _build(Brightness brightness, {bool highContrast = false}) {
    // High contrast is the suite's one high-contrast scheme for the brand
    // seed: Material 3's maximum-contrast scheme (it keeps the brand hue
    // rather than swapping to a fixed palette) with fully opaque borders.
    final colorScheme = highContrast
        ? cruxHighContrastColorScheme(
            seedColor: LintcruxColors.brandSeed,
            brightness: brightness,
          )
        : ColorScheme.fromSeed(
            seedColor: LintcruxColors.brandSeed,
            brightness: brightness,
          );
    final canvas = brightness == Brightness.dark
        ? LintcruxColors.darkCanvasBackground
        : LintcruxColors.lightCanvasBackground;
    // Desktop hosts get the Crux Desktop component themes over the brand
    // scheme; iOS and Android keep the plain Material 3 theme below.
    final base = cruxThemeForDevice(
      colorScheme: colorScheme,
      highContrast: highContrast,
      mobile: () => ThemeData(
        useMaterial3: true,
        brightness: brightness,
        colorScheme: colorScheme,
        visualDensity: VisualDensity.adaptivePlatformDensity,
      ),
    );
    return base.copyWith(scaffoldBackgroundColor: canvas);
  }
}
