// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show File, FileSystemException;

import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/test_mode_pin.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/engines/constraints/constraint_parsers.dart';

/// The test pins one run holds at a constant, port name to 0 or 1: what the
/// cdc engine treats as constants and what the checkrtl engine is handed as
/// `-testmode <port>=<value>`, so the two answer the same design.
///
/// Two sources, the second over the first:
///
/// 1. `set_case_analysis 0|1|zero|one` in the run's SDC and XDC files
///    ([LintRunRequest.constraintFiles]) on a port named plainly
///    (`[get_ports test_mode]`, or the bare name), as Vivado and the SDC tools
///    read it. A pattern with a wildcard, a regular expression, a pin, a net,
///    a bit of a port, or a value such as `rising` holds nothing here;
/// 2. [LintRunRequest.testModePins]: the project's `testModePins`, with
///    `--test-mode` on top.
///
/// A constraint file that cannot be read adds nothing: the constraints
/// engine reports it.
Map<String, int> heldTestPinsFor(LintRunRequest request) {
  final held = <String, int>{};
  for (final path in request.constraintFiles) {
    final format = ConstraintFormat.fromPath(path);
    if (format == null || !format.isTcl) continue;
    final String text;
    try {
      text = File(path).readAsStringSync();
    } on FileSystemException {
      continue;
    }
    held.addAll(caseAnalysisPins(parseConstraintText(format, text)));
  }
  for (final MapEntry(key: name, :value) in request.testModePins.entries) {
    if (testModePinProblem(name, value) == null) held[name] = value;
  }
  return held;
}

/// The ports [parsed] holds with `set_case_analysis`, in file order (a later
/// command on the same port wins), as [heldTestPinsFor] reads them.
Map<String, int> caseAnalysisPins(ConstraintParseResult parsed) {
  final held = <String, int>{};
  for (final analysis in parsed.caseAnalyses) {
    final value = switch (analysis.value.trim().toLowerCase()) {
      '0' || 'zero' || "1'b0" => 0,
      '1' || 'one' || "1'b1" => 1,
      _ => null,
    };
    if (value == null) continue;
    if (analysis.objects.removed.isNotEmpty) continue;
    for (final query in analysis.objects.queries) {
      final kind = query.kind;
      if (kind != null && kind != ConstraintObjectKind.port) continue;
      if (query.regexp || query.ofObjects != null || query.filter != null) {
        continue;
      }
      for (final pattern in query.patterns) {
        if (kTestModePinNamePattern.hasMatch(pattern)) held[pattern] = value;
      }
    }
  }
  return held;
}
