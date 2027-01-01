// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The recorded engine output of
// test/fixtures/cross_engine/svlint_parse_limitation/ (see its PROVENANCE.md),
// read through the real parsers, and a fake engine that replays it.

import 'dart:async';
import 'dart:io';

import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/slang/slang_parser.dart';
import 'package:lintcrux/services/engines/svlint/svlint_parser.dart';
import 'package:lintcrux/services/engines/verible/verible_parser.dart';
import 'package:lintcrux/services/engines/verilator/verilator_parser.dart';
import 'package:path/path.dart' as p;

/// The fixture directory, relative to the package root.
const String kParseLimitationFixture =
    'test/fixtures/cross_engine/svlint_parse_limitation';

/// The recorded cases and the source file each one is about.
const Map<String, String> kParseLimitationCases = <String, String>{
  'resetall_header': 'm.sv',
  'inside_generate_if': 't.sv',
  'syntax_error': 'b.sv',
};

/// The four engines the fixture recorded.
const List<String> kRecordedEngineIds = <String>[
  'svlint',
  'verilator',
  'slang',
  'verible',
];

/// Copies the fixture's sources into [root] and returns their paths by file
/// name.
Map<String, String> copyParseLimitationSources(String root) {
  final out = <String, String>{};
  for (final name in kParseLimitationCases.values) {
    final target = p.join(root, name);
    File(p.join(kParseLimitationFixture, 'sources', name)).copySync(target);
    out[name] = target;
  }
  return out;
}

/// The lines [engineId] printed for [caseName], with `@ROOT@` replaced by
/// [root].
List<String> recordedLines(String caseName, String engineId, String root) {
  final text = File(
    p.join(kParseLimitationFixture, 'recorded', caseName, '$engineId.txt'),
  ).readAsStringSync();
  if (text.isEmpty) return const <String>[];
  final lines = text.replaceAll('@ROOT@', root).split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  return lines;
}

/// What [engineId]'s real parser reads from its recorded output for
/// [caseName], the way the engine adapter calls it.
List<Violation> recordedFindings(
  String caseName,
  String engineId,
  String root,
) {
  final lines = recordedLines(caseName, engineId, root);
  return switch (engineId) {
    'svlint' => SvlintParser(rootPath: root).parse(lines),
    'verilator' => VerilatorParser(rootPath: root).parse(lines),
    'slang' => SlangParser(rootPath: root).parseJsonLines(lines),
    'verible' => VeribleParser(rootPath: root).parseText(lines),
    _ => throw ArgumentError.value(engineId, 'engineId', 'not recorded'),
  };
}

/// A [LintEngine] that replays recorded findings.
///
/// [findings] answers for the request the engine was given. [failure], when
/// set, is thrown instead, the way an engine adapter fails a run. [hang]
/// makes the run never finish, for the watchdog.
class RecordedEngine implements LintEngine {
  /// Creates a [RecordedEngine].
  RecordedEngine(
    this.id, {
    List<Violation> Function(LintRunRequest request)? findings,
    this.failure,
    this.hang = false,
  }) : _findings = findings ?? ((_) => const <Violation>[]);

  @override
  final String id;

  final List<Violation> Function(LintRunRequest request) _findings;

  /// Thrown by [run] instead of reporting anything.
  final Object? failure;

  /// Whether [run] never finishes.
  final bool hang;

  /// The requests [run] received.
  final List<LintRunRequest> requests = <LintRunRequest>[];

  StreamController<Violation>? _hung;
  final Completer<void> _started = Completer<void>();

  /// Completes when [run] is first called. A test that cancels a hanging
  /// engine waits on this, not on the clock: [cancel] before [run] closes
  /// nothing, and the stream [run] then creates never ends.
  Future<void> get started => _started.future;

  @override
  String get displayName => id;

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.systemVerilog, HdlLanguage.verilog},
  );

  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async => '1.0';

  @override
  Stream<Violation> run(LintRunRequest request) {
    requests.add(request);
    if (!_started.isCompleted) _started.complete();
    if (hang) {
      return (_hung = StreamController<Violation>()).stream;
    }
    final error = failure;
    if (error != null) return Stream<Violation>.error(error);
    return Stream<Violation>.fromIterable(_findings(request));
  }

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  void cancel() {
    unawaited(_hung?.close());
  }
}
