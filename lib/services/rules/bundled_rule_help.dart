// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

/// The help-URL conventions of the bundled rule databases
/// (`lib/data/rules/<engineId>.json`), compiled in.
///
/// The desktop app resolves a rule's help link through `RuleDatabase`,
/// which reads the JSON from the Flutter asset bundle. The headless binary
/// has no asset bundle, and a SARIF rule descriptor without a `helpUri` is
/// an alert page with no "learn more". Every engine's database derives its
/// links by one rule: a per-engine URL pattern over the rule id. That rule
/// is small enough to carry here, so both surfaces point at the same page
/// for the same rule. `test/static/bundled_rule_help_test.dart` holds this
/// table equal to what the JSON yields, rule by rule.
Uri? bundledRuleHelpUri(String engineId, String localRuleId) {
  if (localRuleId.isEmpty) return null;
  final id = Uri.encodeComponent(localRuleId);
  return switch (engineId) {
    'verilator' => Uri.parse('https://verilator.org/warn/$id'),
    'ghdl' => Uri.parse(
      'https://ghdl.github.io/ghdl/using/InvokingGHDL.html'
      '#cmdoption-ghdl-warn-$id',
    ),
    'slang' => Uri.parse('https://sv-lang.com/warning-ref.html#$id'),
    // LintCrux's own note in svlint's namespace (`svlint.json` gives it a
    // `helpUrl`): svlint's manual has no page for it.
    'svlint' when localRuleId == 'parse-limitation' => Uri.parse(
      'https://docs.lintcrux.app/projects-and-engines/#svlint-parse-limitation',
    ),
    'svlint' => Uri.parse(
      'https://github.com/dalance/svlint/blob/master/MANUAL.md#$id',
    ),
    'verible' => Uri.parse(
      'https://chipsalliance.github.io/verible/lint.html#$id',
    ),
    'yosys' => Uri.parse(
      'https://yosyshq.readthedocs.io/projects/yosys/en/latest/cmd/check.html#$id',
    ),
    // First-party rules: the user documentation's rule table.
    'cdc' => Uri.parse('https://docs.lintcrux.app/cdc/#rules'),
    'constraints' => Uri.parse(
      'https://docs.lintcrux.app/pin-constraints/#$id',
    ),
    'checkrtl' => _checkrtlHelpUri(localRuleId),
    'netlist' => Uri.parse('https://docs.lintcrux.app/netlist-rules/#$id'),
    'liberty' => Uri.parse('https://docs.lintcrux.app/liberty/#$id'),
    'gatelevel' => Uri.parse('https://docs.lintcrux.app/gate-level/#$id'),
    _ => null,
  };
}

/// The rules LintCrux itself reports under the checkrtl engine: the run did
/// not happen, its summary, a waived crossing reported as reviewed, or
/// crossing intent that could not be passed to checkrtl. The plugin's
/// documents do not describe them.
const Set<String> _checkrtlLintCruxRules = <String>{
  'unsupported-sources',
  'bad-option',
  'elaboration-failed',
  'summary',
  'reviewed-crossing',
  'intent-not-passed',
};

/// The plugin's rule table at the commit the database was taken from. Its
/// rules are rows of one table under the heading "Rules", with no anchor of
/// their own, so every plugin rule links to that heading. LintCrux's own
/// rules link to the engine's section of the LintCrux documentation.
Uri _checkrtlHelpUri(String localRuleId) =>
    _checkrtlLintCruxRules.contains(localRuleId)
    ? Uri.parse('https://docs.lintcrux.app/projects-and-engines/#checkrtl')
    : Uri.parse(
        'https://github.com/chipsalliance/uhdm2rtlil/blob/'
        '8c22b051c01ec2b2c998ef508f7d88abe91a363b/src/plugins/checkrtl/docs/'
        'rules.md#rules',
      );
