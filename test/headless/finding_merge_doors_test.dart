// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// With findings that merge, the `lint` tool's `content[0]` text is still
// byte for byte what `lintcrux <project> --json` writes (contracts rule 3),
// and both carry the merged finding once, naming the other engine. The
// engines are the spec's Verilator plus a `cdc` engine that reports the
// signal `spare` in `rtl/fifo.sv`, which Verilator also reports with the
// same merge key; nothing here runs a process.

@TestOn('vm')
library;

import 'dart:convert';

import 'package:crux_mcp/crux_mcp.dart' hide HeadlessTelemetry;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/lintcrux_cli.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/headless/lint_document.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:path/path.dart' as p;

import 'support/spec_cases.dart';
import 'support/spec_engines.dart';

const String _key = 'unused/signal:fifo.spare';

List<Violation> _cdcFindings(String file) => switch (p.basename(file)) {
  'fifo.sv' => <Violation>[
    Violation(
      engineId: 'cdc',
      ruleId: 'cdc/UNUSED_SPARE',
      severity: Severity.warning,
      message: "Signal 'spare' is never read",
      location: SourceLocation(file: file, line: 6, column: 15),
      raw: const <String, dynamic>{'merge_key': _key},
    ),
  ],
  _ => const <Violation>[],
};

List<Violation> _verilatorFindings(String file) => <Violation>[
  for (final v in verilatorFindings(file))
    if (v.message == "Signal is not used: 'spare'")
      v.copyWith(raw: const <String, dynamic>{'merge_key': _key})
    else
      v,
];

void main() {
  final spec = SpecCases.load();
  tearDownAll(spec.dispose);
  final c = spec.cases.firstWhere((c) => c.golden == 'lint/completed.json');
  const program = McpProgram(name: 'lintcrux', version: '9.9.9');

  LintcruxCli cli() => LintcruxCli(
    registry: EngineRegistry(<LintEngine>[
      SpecEngine('verilator', '5.020', _verilatorFindings),
      SpecEngine('cdc', '1.0', _cdcFindings),
    ]),
    installSignalReaper: false,
    program: program,
    withheld: openCoreWithheld,
    mcpTelemetry: () => null,
  );

  test('the tool and the command line write the same bytes, merged', () async {
    final result = await spec.callTool(cli(), c);
    final toolText =
        ((result['content']! as List<Object?>).single!
                as Map<String, Object?>)['text']!
            as String;
    final (stdoutText, code) = await spec.runCommandLine(cli(), spec.argv(c));
    expect(stdoutText, toolText);
    expect(code, 0);

    final body =
        (jsonDecode(toolText) as Map<String, Object?>)['body']!
            as Map<String, Object?>;
    final findings = (body['findings']! as List<Object?>)
        .cast<Map<String, Object?>>();
    // Verilator's four findings and cdc's one, less the one they share.
    expect(body['total'], 4);
    final spare = findings
        .where((f) => (f['message']! as String).contains('spare'))
        .toList();
    expect(spare, hasLength(1));
    expect(spare.single['engineId'], 'cdc');
    final raw = spare.single['raw']! as Map<String, Object?>;
    expect(raw['also_reported_by'], <Object?>['verilator']);
    expect(raw['merge_key'], _key);
  });
}
