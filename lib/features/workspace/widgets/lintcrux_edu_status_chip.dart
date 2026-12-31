// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_license/crux_license.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_status_bar/crux_status_bar.dart';
import 'package:lintcrux/core/license/lintcrux_license_badge_strings.dart';
import 'package:lintcrux/features/settings/open_license_settings.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';

/// The status bar's statement that this copy runs on an educational licence:
/// the shared [CruxEduStatusChip] in the bar's type. The notice's words are
/// the suite's own, in the ambient locale (the chip reads them itself), and
/// the chip pads itself, so it is mounted bare.
///
/// Renders nothing unless `licenseStatusProvider` resolves to the
/// Educational tier, so every bar mounts it unconditionally, last in the
/// trailing slot (LintCrux's bar has no panel chevron to sit before), as
/// WaveCrux places its chip. The provider is read from the scope the bar is
/// mounted in: a tab's container for a tab's bar, the root for the empty
/// canvas's bar and the imported-report window. The Pro overlay overrides
/// it at the root with its licence service; per-tab containers are parented
/// to that root and do not override it, so every bar reads the same licence.
///
/// A click opens Settings at the License category, the destination of the
/// licence-expiry strip's action.
class LintcruxEduStatusChip extends StatelessWidget {
  /// Creates the chip.
  const LintcruxEduStatusChip({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10N.of(context);
    return CruxEduStatusChip(
      badgeStrings: LintCruxLicenseBadgeStrings(l10n),
      textStyle: CruxStatusBar.resolveTextStyle(context),
      onTap: () => unawaited(openLicenseSettings(context)),
    );
  }
}
