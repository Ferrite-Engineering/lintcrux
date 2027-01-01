// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The svlint parse-limitation pass in ParallelEngineRunner.runAll, the one
// boundary the desktop app and the headless binary both run engines through,
// with the recorded output of real engines
// (test/fixtures/cross_engine/svlint_parse_limitation): a timed-out or
// cancelled engine does not count, the transformer chain applies to the
// note, and the lint cache keeps svlint's own output under an unchanged key.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/interfaces/lint_run_cache_service.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/engine_run_status.dart';
import 'package:lintcrux/domain/models/lint_cache_entry.dart';
import 'package:lintcrux/domain/models/lint_cache_invalidation_event.dart';
import 'package:lintcrux/domain/models/lint_cache_key.dart';
import 'package:lintcrux/domain/models/lint_cache_stats.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/parallel_engine_runner.dart';
import 'package:lintcrux/services/transformers/severity_override_transformer.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';

import '../../support/svlint_parse_limitation_fixture.dart';

class _MemoryCache implements LintRunCacheService {
  final Map<LintCacheKey, LintCacheEntry> entries =
      <LintCacheKey, LintCacheEntry>{};
  final StreamController<LintCacheInvalidationEvent> _ctrl =
      StreamController<LintCacheInvalidationEvent>.broadcast();

  @override
  Future<LintCacheEntry?> lookup(LintCacheKey key) async => entries[key];

  @override
  Future<void> store(LintCacheEntry entry) async {
    entries[entry.key] = entry;
  }

  @override
  Future<void> invalidate(LintCacheInvalidationEvent event) async {}

  @override
  Future<LintCacheStats> stats() async => LintCacheStats.empty;

  @override
  Future<void> clearAll() async => entries.clear();

  @override
  Stream<LintCacheInvalidationEvent> get invalidations => _ctrl.stream;
}

void main() {
  late Directory tmp;
  late String root;
  late Map<String, String> src;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_parse_limit_runner_');
    root = tmp.path;
    src = copyParseLimitationSources(root);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  EngineRunPair pair(LintEngine engine, String caseName) => EngineRunPair(
    engine: engine,
    request: LintRunRequest(
      sourceFiles: <String>[src[kParseLimitationCases[caseName]!]!],
      language: HdlLanguage.systemVerilog,
      binary: const EngineBinaryConfig.system(),
    ),
  );

  RecordedEngine replay(String id, String caseName) => RecordedEngine(
    id,
    findings: (_) => recordedFindings(caseName, id, root),
  );

  Violation svlintIn(InMemoryViolationStore store) =>
      store.byEngineOf('svlint').single;

  test('a timed-out engine does not count', () async {
    final store = InMemoryViolationStore();
    final runner = ParallelEngineRunner(
      store,
      engineTimeout: const Duration(milliseconds: 100),
    );
    addTearDown(runner.dispose);
    await runner.runAll(<EngineRunPair>[
      pair(replay('svlint', 'inside_generate_if'), 'inside_generate_if'),
      pair(RecordedEngine('slang', hang: true), 'inside_generate_if'),
    ]);
    expect(runner.statusFor('slang')!.phase, EngineRunPhase.failed);
    expect(svlintIn(store).ruleId, 'svlint/parse_error');
    expect(svlintIn(store).severity, Severity.error);
  });

  test('a timed-out engine beside one that completed: only the completed '
      'one is named', () async {
    final store = InMemoryViolationStore();
    final runner = ParallelEngineRunner(
      store,
      engineTimeout: const Duration(milliseconds: 100),
    );
    addTearDown(runner.dispose);
    await runner.runAll(<EngineRunPair>[
      pair(replay('svlint', 'inside_generate_if'), 'inside_generate_if'),
      pair(RecordedEngine('slang', hang: true), 'inside_generate_if'),
      pair(replay('verible', 'inside_generate_if'), 'inside_generate_if'),
    ]);
    expect(svlintIn(store).ruleId, 'svlint/parse-limitation');
    expect(svlintIn(store).raw['parsed_by'], <String>['verible']);
  });

  test('a cancelled run rewrites nothing', () async {
    final store = InMemoryViolationStore();
    final runner = ParallelEngineRunner(store);
    addTearDown(runner.dispose);
    final slang = RecordedEngine('slang', hang: true);
    final done = runner.runAll(<EngineRunPair>[
      pair(replay('svlint', 'inside_generate_if'), 'inside_generate_if'),
      pair(replay('verilator', 'inside_generate_if'), 'inside_generate_if'),
      pair(slang, 'inside_generate_if'),
    ]);
    // Cancel once the engine has started and the others have finished, each
    // awaited as an event: a fixed delay loses the race on a loaded machine,
    // where cancelling before slang starts leaves its stream open forever.
    Future<void> completed(String id) async {
      if (runner.statusFor(id)?.phase == EngineRunPhase.completed) return;
      await runner.statusEvents.firstWhere(
        (s) => s.engineId == id && s.phase == EngineRunPhase.completed,
      );
    }

    await Future.wait<void>(<Future<void>>[
      slang.started,
      completed('svlint'),
      completed('verilator'),
    ]);
    runner.cancel();
    await done;
    expect(runner.statusFor('slang')!.phase, EngineRunPhase.cancelled);
    expect(svlintIn(store).ruleId, 'svlint/parse_error');
  });

  test(
    'a cancel that lands while the cache key is built starts no engine',
    () async {
      final store = InMemoryViolationStore();
      final runner = ParallelEngineRunner(store, cache: _MemoryCache());
      addTearDown(runner.dispose);
      final slang = RecordedEngine('slang', hang: true);
      // The run reaches its first await (the cache key) synchronously, so this
      // cancel finds no process to kill: the runner itself must not start one.
      final done = runner.runAll(<EngineRunPair>[
        pair(slang, 'inside_generate_if'),
      ]);
      runner.cancel();
      await done.timeout(const Duration(seconds: 10));
      expect(slang.requests, isEmpty);
      expect(runner.statusFor('slang')!.phase, EngineRunPhase.cancelled);
    },
  );

  test('a severity override on the note applies to it', () async {
    final store = InMemoryViolationStore();
    final runner = ParallelEngineRunner(
      store,
      transformer: const SeverityOverrideTransformer(<String, Severity>{
        'svlint/parse-limitation': Severity.warning,
      }),
    );
    addTearDown(runner.dispose);
    await runner.runAll(<EngineRunPair>[
      pair(replay('svlint', 'resetall_header'), 'resetall_header'),
      pair(replay('slang', 'resetall_header'), 'resetall_header'),
    ]);
    expect(svlintIn(store).ruleId, 'svlint/parse-limitation');
    expect(svlintIn(store).severity, Severity.warning);
    // svlint's status still counts the one finding it reported.
    expect(runner.statusFor('svlint')!.violationCount, 1);
  });

  test('the cache keeps svlint output as printed, under the same key, and a '
      'cache hit is rewritten too', () async {
    final alone = _MemoryCache();
    final r1 = ParallelEngineRunner(InMemoryViolationStore(), cache: alone);
    await r1.runAll(<EngineRunPair>[
      pair(replay('svlint', 'inside_generate_if'), 'inside_generate_if'),
    ]);
    await r1.dispose();

    final cache = _MemoryCache();
    final store = InMemoryViolationStore();
    final r2 = ParallelEngineRunner(store, cache: cache);
    await r2.runAll(<EngineRunPair>[
      pair(replay('svlint', 'inside_generate_if'), 'inside_generate_if'),
      pair(replay('slang', 'inside_generate_if'), 'inside_generate_if'),
    ]);
    await r2.dispose();
    expect(svlintIn(store).ruleId, 'svlint/parse-limitation');

    LintCacheEntry svlintEntry(_MemoryCache c) =>
        c.entries.values.singleWhere((e) => e.key.engineId == 'svlint');
    // Same key with and without the rewrite.
    expect(svlintEntry(cache).key, svlintEntry(alone).key);
    // The entry holds what svlint printed.
    expect(
      svlintEntry(cache).violations.single.ruleId,
      'svlint/parse_error',
    );

    // A third run is served from the cache, and still rewritten.
    final store3 = InMemoryViolationStore();
    final r3 = ParallelEngineRunner(store3, cache: cache);
    addTearDown(r3.dispose);
    await r3.runAll(<EngineRunPair>[
      pair(replay('svlint', 'inside_generate_if'), 'inside_generate_if'),
      pair(replay('slang', 'inside_generate_if'), 'inside_generate_if'),
    ]);
    expect(r3.cachedEngineIds, containsAll(<String>['svlint', 'slang']));
    expect(svlintIn(store3).ruleId, 'svlint/parse-limitation');
  });
}
