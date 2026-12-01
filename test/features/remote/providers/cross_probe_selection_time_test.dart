// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/features/remote/providers/cross_probe_selection.dart';

const _violation = Violation(
  engineId: 'verilator',
  ruleId: 'verilator/UNUSEDSIGNAL',
  severity: Severity.warning,
  message: 'Signal cpu.alu.sum[7:0] is declared but unused',
  location: SourceLocation(file: '/abs/path/cpu.sv', line: 42, column: 5),
);

/// A lint finding names a place in the source, not a point in simulation
/// time, so the selection LintCrux sends for one carries no `time` (CXP
/// §9.3.3): a receiver keeps its own time cursor where it is.
void main() {
  test('a finding is sent with no time', () {
    final selection = crossProbeSelectionForViolation(_violation);
    expect(selection.time, isNull);
    expect(selection.metadata.keys, isNot(contains('crux.time_ps')));
  });
}
