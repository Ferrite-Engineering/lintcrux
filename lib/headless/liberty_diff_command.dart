// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

/// `lintcrux liberty-diff <old> <new> [--json] [--fail-on-change]`: what
/// changed between two releases of a Liberty library.
///
/// Two files, or two directories whose Liberty files are paired by name. The
/// changes are library units first, then cells removed and added, then for
/// each cell in both its pins, power pins, functions (by truth table),
/// `dont_use`, area (as written) and leakage (in watts, after each file's
/// `leakage_power_unit`). The answer is `completed` whether or not anything
/// changed; with `--fail-on-change` a change is `failed_gate`. A file that
/// cannot be read is `input_error`.
library;

import 'package:args/args.dart';
import 'package:crux_liberty/crux_liberty.dart';
import 'package:crux_mcp/crux_mcp.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart'
    show LibertyPlace;
import 'package:lintcrux/services/liberty/liberty_diff.dart';

/// The command's name.
const String kLibertyDiffCommand = 'liberty-diff';

/// The flag that makes a change fail the gate.
const String kFailOnChangeFlag = 'fail-on-change';

/// What `lintcrux liberty-diff --help` prints above the options.
const String kLibertyDiffUsage =
    'What changed between two releases of a Liberty library: units, cells '
    'added and removed, and in each cell its pins, pg_pins, functions (by '
    'truth table), dont_use, area and leakage (in watts).\n\n'
    'Usage: lintcrux liberty-diff <old> <new> [--json] [--fail-on-change]\n\n'
    '<old> and <new> are two Liberty files (.lib, .lib.gz, .liberty, '
    '.liberty.gz), or two directories whose Liberty files are paired by file '
    'name (subdirectories are not searched); a file with no partner is '
    'reported. Exits 0 whether or not anything changed, 1 with '
    '--fail-on-change when something did, 65 when a file cannot be read or '
    'neither directory holds a Liberty file, 64 for a usage error.';

/// The parser of the command's options.
ArgParser libertyDiffParser() => ArgParser()
  ..addFlag('json', negatable: false, help: 'Write the JSON document.')
  ..addFlag(
    kFailOnChangeFlag,
    negatable: false,
    help: 'Exit 1 (failed_gate) when anything changed.',
  )
  ..addFlag('help', abbr: 'h', negatable: false, help: 'This text.');

/// The document `lintcrux liberty-diff <args>` answers.
///
/// [diff] computes the result and exists so a test can run a deliberately
/// broken variant; every caller leaves it at [diffLibertyPaths].
McpDocument libertyDiffDocument({
  required McpProgram program,
  required List<String> args,
  LibertyDiffResult Function(String oldPath, String newPath) diff =
      diffLibertyPaths,
}) {
  final ArgResults parsed;
  try {
    parsed = libertyDiffParser().parse(args);
  } on FormatException catch (e) {
    return McpDocument.usage(
      tool: program,
      command: kLibertyDiffCommand,
      message: e.message,
    );
  }
  if (parsed.rest.length != 2) {
    return McpDocument.usage(
      tool: program,
      command: kLibertyDiffCommand,
      message:
          '`liberty-diff` takes two operands, the old and the new Liberty '
          'file or directory.',
    );
  }
  final oldPath = parsed.rest[0];
  final newPath = parsed.rest[1];
  final LibertyDiffResult result;
  try {
    result = diff(oldPath, newPath);
  } on LibertyDiffInputException catch (e) {
    if (e.usage) {
      return McpDocument.usage(
        tool: program,
        command: kLibertyDiffCommand,
        message: e.message,
      );
    }
    return _inputError(program, e.message, code: e.code);
  } on LibertyParseException catch (e) {
    return _inputError(
      program,
      '${e.description}. It cannot be read as Liberty, so nothing was '
      'compared.',
    );
  }
  final changed = result.total > 0;
  final gate = parsed[kFailOnChangeFlag] == true && changed;
  return McpDocument(
    tool: program,
    command: kLibertyDiffCommand,
    outcome: gate ? McpOutcome.failedGate : McpOutcome.completed,
    body: <String, Object?>{
      'old': oldPath,
      'new': newPath,
      'pairs': <Object?>[
        for (final pair in result.pairs)
          <String, Object?>{
            'old': pair.oldPath,
            'new': pair.newPath,
            'changes': <Object?>[
              for (final change in pair.changes) _changeJson(change),
            ],
            'total': pair.changes.length,
          },
      ],
      'unpaired': <Object?>[
        for (final u in result.unpaired)
          <String, Object?>{
            'file': u.name,
            'only_in': u.onlyInOld ? 'old' : 'new',
            'path': u.path,
          },
      ],
      'total': result.total,
      'changed': changed,
    },
    diagnostics: <McpDiagnostic>[
      if (gate)
        McpDiagnostic.error(
          'liberty_diff.changed',
          '${_count(result.total)} between the two releases, and '
              '--fail-on-change was given.',
        ),
    ],
  );
}

McpDocument _inputError(
  McpProgram program,
  String message, {
  String code = 'liberty_diff.unreadable',
}) => McpDocument(
  tool: program,
  command: kLibertyDiffCommand,
  outcome: McpOutcome.inputError,
  diagnostics: <McpDiagnostic>[McpDiagnostic.error(code, message)],
);

Map<String, Object?> _location(LibertyPlace? place) => <String, Object?>{
  'file': place?.file,
  'line': place?.line,
  'column': null,
};

Map<String, Object?> _changeJson(LibertyChange c) => <String, Object?>{
  'kind': c.kind.wireName,
  'cell': c.cell,
  'pin': c.pin,
  'attribute': c.attribute,
  'old': c.oldText,
  'new': c.newText,
  'old_value': c.oldValue,
  'new_value': c.newValue,
  'unit': c.unit,
  'relative_change': c.relativeChange,
  'old_location': c.oldAt == null ? null : _location(c.oldAt),
  'new_location': c.newAt == null ? null : _location(c.newAt),
  'text': c.text,
};

String _count(int n) => switch (n) {
  0 => 'no changes',
  1 => '1 change',
  _ => '$n changes',
};

/// The text `lintcrux liberty-diff` writes without `--json`, from the
/// document's body: a header per pair, one line per change, the unpaired
/// files, and the count.
List<String> describeLibertyDiff(Map<String, Object?> body) {
  final lines = <String>[];
  for (final pair
      in (body['pairs']! as List<Object?>).cast<Map<String, Object?>>()) {
    lines.add('${pair['old']} -> ${pair['new']}');
    for (final change
        in (pair['changes']! as List<Object?>).cast<Map<String, Object?>>()) {
      lines.add('  ${change['text']}');
    }
  }
  for (final u
      in (body['unpaired']! as List<Object?>).cast<Map<String, Object?>>()) {
    lines.add('${u['file']}: only in the ${u['only_in']} directory');
  }
  lines.add(_count(body['total']! as int));
  return lines;
}
