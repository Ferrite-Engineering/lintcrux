// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/services/engines/constraints/constraint_checks.dart';
import 'package:lintcrux/services/engines/constraints/constraint_parsers.dart';
import 'package:path/path.dart' as p;

// The clock fixtures of test/fixtures/constraints_clocks for the clock
// coverage tests: each recorded flattened netlist, each constraint text, and
// a short form of a finding to compare.

/// The fixture directory.
const String clockFixtureDir = 'test/fixtures/constraints_clocks';

/// Module [top] of the recorded flattened netlist `<top>.flat.json`.
Module flatModule(String top) => const YosysJsonParser()
    .parse(File(p.join(clockFixtureDir, '$top.flat.json')).readAsStringSync())
    .modules[top]!;

/// [text] read as the constraint file [name] of a project.
ParsedConstraintFile tclFile(String name, String text) {
  final format = ConstraintFormat.fromPath(name)!;
  return ParsedConstraintFile(
    path: p.join('/project', name),
    format: format,
    result: parseConstraintText(format, text),
  );
}

/// The text of fixture file [name].
String fixtureText(String name) =>
    File(p.join(clockFixtureDir, name)).readAsStringSync();

/// `rule|file|line` for each finding, sorted.
List<String> summarize(List<ConstraintFinding> findings) => [
  for (final f in findings) _summary(f),
]..sort();

String _summary(ConstraintFinding f) {
  final file = f.declaration?.file ?? p.basename(f.file ?? '');
  return '${f.ruleId}|$file|${f.declaration?.line ?? f.line}';
}
