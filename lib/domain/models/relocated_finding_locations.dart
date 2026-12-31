// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

/// Findings LintCrux used to report at a synthetic location and now reports
/// at their source line, and where an earlier release put them.
///
/// A finding's file is part of its baseline fingerprint
/// (`BaselineFingerprint.forProject`). LintCrux 2.0 had no source location
/// for a Yosys logic loop or an inferred latch, so it filed both under
/// `<module:NAME>` (the first `\NAME` the message quotes) or `<yosys>`. From
/// 2.1 they sit at the RTL line Yosys cites, which moves their fingerprint,
/// and every such finding a 2.0 baseline froze would count as new: a
/// `--baseline` CI gate would fail on code nobody changed. So a baseline match
/// also tries the fingerprint the finding had in 2.0
/// (`earlierBaselineFingerprintFor`).
///
/// The earlier location is a pure function of the rule and the message,
/// because that is all 2.0 used to choose it. Matching on it therefore
/// matches exactly what 2.0 matched, no more: two loops in one module shared
/// one 2.0 fingerprint, and they share the earlier one here.
library;

/// The rules whose findings moved off a synthetic Yosys location in 2.1.
const Set<String> _relocatedYosysRules = <String>{
  'yosys/logic-loop',
  'yosys/latch-inferred',
};

/// A Yosys design reference, `\NAME`. Exactly the pattern the 2.0 Yosys check
/// engine used to choose a finding's synthetic module location.
final RegExp _moduleReference = RegExp(r'\\([A-Za-z_]\w*)');

/// The synthetic file LintCrux 2.0 reported a [ruleId] finding with
/// [message] at, when that rule's findings have since moved to a source
/// location; otherwise `null`.
///
/// `<module:NAME>` for the first `\NAME` in [message], else `<yosys>`, as the
/// 2.0 Yosys check engine chose it.
String? earlierFindingFile(String ruleId, String message) {
  if (!_relocatedYosysRules.contains(ruleId)) return null;
  final match = _moduleReference.firstMatch(message);
  return match != null ? '<module:${match.group(1)}>' : '<yosys>';
}
