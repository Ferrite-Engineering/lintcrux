// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/services/engines/engine_run_context.dart';
import 'package:path/path.dart' as p;

/// The rule set svlint runs with when a project has no `.svlint.toml`.
///
/// With no configuration at all svlint enables every rule it has, including
/// rules that contradict each other or SystemVerilog itself
/// (`keyword_forbidden_logic` against `keyword_forbidden_always_ff`,
/// `re_forbidden_*` whose default pattern rejects almost every name,
/// `prefix_module` against `uppercamelcase_module`, `eventlist_or` against
/// `eventlist_comma_always_ff`, and so on). No code can satisfy them, and a
/// clean design came back with hundreds of warnings.
///
/// The default is svlint's own `simsynth` ruleset, the functional one: the
/// constructs on which a simulator and a synthesis tool can disagree
/// (blocking assignments in `always_ff`, a `case` without `default`, an
/// `always` with no edge, and the like). It carries no naming, layout or
/// header rule. It is the text of `simsynth.toml` shipped in the svlint
/// release archive (`bin/simsynth.toml`, v0.9.3), reproduced here so the
/// engine does not depend on where an install keeps it.
///
/// A project's own `.svlint.toml`, an `--config` argument, or the
/// `SVLINT_CONFIG` environment variable replaces this set entirely.
const String kSvlintDefaultRuleset = '''
[option]

[textrules]

[syntaxrules]
blocking_assignment_in_always_ff = true
blocking_assignment_in_always_latch = true
non_blocking_assignment_in_always_comb = true
case_default = true
enum_with_type = true
function_with_automatic = true
keyword_forbidden_priority = true
keyword_forbidden_unique = true
keyword_forbidden_unique0 = true
general_always_no_edge = true
operator_case_equality = true
procedural_continuous_assignment = true
''';

/// Whether svlint will find a configuration without being handed one:
/// `SVLINT_CONFIG`, a `--config` or `-c` among the extra arguments, or a
/// `.svlint.toml` in a directory above [root], which svlint searches upward
/// for. The engine adds [kSvlintDefaultRuleset] only when this is false and
/// the project root has no `.svlint.toml` and no `configPath` is set.
bool svlintSuppliesOwnConfig(LintRunRequest request, String root) {
  final env = Platform.environment['SVLINT_CONFIG'];
  if (env != null && env.isNotEmpty) return true;
  final extra = <String>[
    ...request.binary.extraArgs,
    ...engineStringListOption(request, kExtraOptionsKey),
  ];
  for (final a in extra) {
    if (a == '-c' || a == '--config' || a.startsWith('--config=')) {
      return true;
    }
  }
  if (root.isEmpty) return false;
  var dir = p.dirname(p.absolute(root));
  while (true) {
    if (File(p.join(dir, '.svlint.toml')).existsSync()) return true;
    final parent = p.dirname(dir);
    if (parent == dir) return false;
    dir = parent;
  }
}

/// The name of the ruleset [kSvlintDefaultRuleset] reproduces, for messages
/// and documentation.
const String kSvlintDefaultRulesetName = 'simsynth';
