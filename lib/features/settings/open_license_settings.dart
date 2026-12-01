// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_license/crux_license.dart' show kCruxLicenseCategoryId;
import 'package:flutter/widgets.dart';
import 'package:lintcrux/features/settings/screens/settings_screen.dart';

/// Opens Settings at the License category: the one route every surface that
/// points at the license takes (the status bar's EDU chip and the
/// license-expiry strip's action).
///
/// Tab-modal like every LintCrux Settings opening ([SettingsScreen.openAdaptive]),
/// because its Pro sections read the active tab.
Future<void> openLicenseSettings(BuildContext context) =>
    SettingsScreen.openAdaptive(
      context,
      initialCategoryId: kCruxLicenseCategoryId,
    );
