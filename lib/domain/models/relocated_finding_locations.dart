// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

/// Findings LintCrux used to report under another identity, and the identity
/// an earlier release gave them.
///
/// A finding's rule id and file are part of its baseline fingerprint
/// (`BaselineFingerprint.forProject`), which bookmarks key on too. Two kinds
/// of Yosys finding changed identity in 2.1:
///
/// * **Moved.** LintCrux 2.0 had no source location for a Yosys logic loop or
///   an inferred latch, so it filed both under `<module:NAME>` (the first
///   `\NAME` the message quotes) or `<yosys>`. From 2.1 they sit at the RTL
///   line Yosys cites ([earlierFindingFile]).
/// * **Renamed.** 2.0 matched no rule to the `Found N problems in 'check
///   -assert'.` line that ends a check run with findings, so it derived the
///   id `yosys/found-problems-in-check` from the words; from 2.1 it is
///   `yosys/check-summary`. The rule alias table carries the rename for
///   waivers; this carries it for baselines and bookmarks.
///
/// Either change moves the fingerprint, and every such finding a 2.0 baseline
/// froze would count as new: a `--baseline` CI gate would fail on code nobody
/// changed. So a baseline match also tries the fingerprint the finding had in
/// 2.0 (`earlierBaselineFingerprintFor`), and so does a bookmark lookup.
///
/// The earlier identity is a pure function of the rule and the message,
/// because that is all 2.0 used to choose it. Matching on it therefore
/// matches exactly what 2.0 matched, no more: two loops in one module shared
/// one 2.0 fingerprint, and they share the earlier one here.
library;

/// The rules whose findings moved off a synthetic Yosys location in 2.1.
const Set<String> _relocatedYosysRules = <String>{
  'yosys/logic-loop',
  'yosys/latch-inferred',
};

/// The rule the check summary has from 2.1.
const String _checkSummaryRule = 'yosys/check-summary';

/// The id LintCrux 2.0's word heuristic gave the check summary (`Found`,
/// `problems`, `in`, `check`: the count is a number and is skipped).
const String _checkSummaryRuleIn20 = 'yosys/found-problems-in-check';

/// The `check -assert` summary 2.0 matched no rule to. The older `Found and
/// reported N problems.` wording was `yosys/check-summary` in 2.0 already.
const String _checkAssertSummary = "problems in 'check -assert'";

/// A Yosys design reference, `\NAME`. Exactly the pattern the 2.0 Yosys check
/// engine used to choose a finding's synthetic module location.
final RegExp _moduleReference = RegExp(r'\\([A-Za-z_]\w*)');

/// The synthetic file the 2.0 Yosys check engine gave a finding with
/// [message] that Yosys cited no source for.
String _syntheticFileIn20(String message) {
  final match = _moduleReference.firstMatch(message);
  return match != null ? '<module:${match.group(1)}>' : '<yosys>';
}

/// The synthetic file LintCrux 2.0 reported a [ruleId] finding with
/// [message] at, when that rule's findings have since moved to a source
/// location; otherwise `null`.
///
/// `<module:NAME>` for the first `\NAME` in [message], else `<yosys>`, as the
/// 2.0 Yosys check engine chose it.
String? earlierFindingFile(String ruleId, String message) {
  if (!_relocatedYosysRules.contains(ruleId)) return null;
  return _syntheticFileIn20(message);
}

/// The rule id and file LintCrux 2.0 reported a [ruleId] finding with
/// [message] under, when either has changed since; otherwise `null`.
///
/// A moved finding keeps its rule and takes its [earlierFindingFile]; the
/// renamed check summary keeps its file and takes its 2.0 id. The caller
/// compares the result with the finding's own file: a finding that is still
/// where 2.0 put it, under the rule 2.0 gave it, has no earlier identity.
({String ruleId, String file})? earlierFindingIdentity(
  String ruleId,
  String message,
) {
  final file = earlierFindingFile(ruleId, message);
  if (file != null) return (ruleId: ruleId, file: file);
  if (ruleId == _checkSummaryRule && message.contains(_checkAssertSummary)) {
    return (ruleId: _checkSummaryRuleIn20, file: _syntheticFileIn20(message));
  }
  return null;
}
