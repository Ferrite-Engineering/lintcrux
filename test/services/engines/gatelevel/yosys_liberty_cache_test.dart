// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/interfaces/lint_run_cache_service.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/lint_cache_entry.dart';
import 'package:lintcrux/domain/models/lint_cache_invalidation_event.dart';
import 'package:lintcrux/domain/models/lint_cache_key.dart';
import 'package:lintcrux/domain/models/lint_cache_stats.dart';
import 'package:lintcrux/services/engines/parallel_engine_runner.dart';
import 'package:lintcrux/services/engines/yosys/yosys_check_engine.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';
import 'package:path/path.dart' as p;

import 'gate_level_fixture_support.dart';

// The yosys engine reads the run's Liberty files, so its cache key must cover
// them (README, "The yosys engine's cache key"). With the cache on and a live
// Yosys: an edit to the .lib that turns INV's Y from an input into an output
// changes what `check` reports, and a run without the file is never replayed
// to a run with it.

class _MemoryCache implements LintRunCacheService {
  final Map<LintCacheKey, LintCacheEntry> _entries = {};
  int hits = 0;
  final StreamController<LintCacheInvalidationEvent> _ctrl =
      StreamController<LintCacheInvalidationEvent>.broadcast();

  @override
  Future<LintCacheEntry?> lookup(LintCacheKey key) async {
    final hit = _entries[key];
    if (hit != null) hits++;
    return hit;
  }

  @override
  Future<void> store(LintCacheEntry entry) async => _entries[entry.key] = entry;

  @override
  Future<void> invalidate(LintCacheInvalidationEvent event) async {}

  @override
  Future<LintCacheStats> stats() async => LintCacheStats(
    entryCount: _entries.length,
    approximateBytes: 0,
    hitCount: hits,
    missCount: 0,
    invalidationCount: 0,
    oldestEntryAt: null,
    newestEntryAt: null,
    averageRunDurationMs: 0,
    estimatedTimeSavedMs: 0,
  );

  @override
  Future<void> clearAll() async => _entries.clear();

  @override
  Stream<LintCacheInvalidationEvent> get invalidations => _ctrl.stream;

  Future<void> shutdown() => _ctrl.close();
}

void main() {
  final yosys = _yosysOnPath() ? false : 'yosys not on PATH';
  late Directory dir;
  late _MemoryCache cache;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('yosys_liberty_cache_');
    File(gateLevelFixture('multi.v')).copySync(p.join(dir.path, 'multi.v'));
    cache = _MemoryCache();
  });
  tearDown(() async {
    await cache.shutdown();
    dir.deleteSync(recursive: true);
  });

  LintRunRequest request({String? liberty}) => LintRunRequest(
    sourceFiles: <String>[p.join(dir.path, 'multi.v')],
    binary: const EngineBinaryConfig.system(),
    language: HdlLanguage.verilog,
    topModule: 'top',
    projectRoot: dir.path,
    libertyGroups: <String, List<String>>{
      if (liberty != null) 'default': <String>[liberty],
    },
  );

  /// The yosys rule ids one cached run reports.
  Future<Set<String>> run(LintRunRequest request) async {
    final store = InMemoryViolationStore();
    final runner = ParallelEngineRunner(store, cache: cache);
    addTearDown(runner.dispose);
    await runner.runAll(<EngineRunPair>[
      EngineRunPair(engine: YosysCheckEngine(), request: request),
    ]);
    return <String>{for (final v in store.all) v.ruleId};
  }

  test('editing the .lib in place is never answered from the cache', () async {
    final lib = File(p.join(dir.path, 'cells.lib'))
      ..writeAsStringSync(
        File(gateLevelFixture('cells_bad.lib')).readAsStringSync(),
      );
    final before = await run(request(liberty: lib.path));
    expect(before, contains('yosys/undriven-wire'));
    expect(before, isNot(contains('yosys/multiple-drivers')));

    // Y becomes an output: two drivers on w_multi, nothing undriven.
    lib.writeAsStringSync(
      lib.readAsStringSync().replaceFirst(
        'pin (Y) { direction : input ; }',
        'pin (Y) { direction : output ; }',
      ),
    );
    final after = await run(request(liberty: lib.path));
    expect(cache.hits, 0, reason: 'a stale replay would report step 1');
    expect(after, contains('yosys/multiple-drivers'));
    expect(after, isNot(contains('yosys/undriven-wire')));

    // The same files again: now the cache answers.
    expect(await run(request(liberty: lib.path)), after);
    expect(cache.hits, 1);
  }, skip: yosys);

  test(
    'a run without the Liberty file is not replayed to a run with it',
    () async {
      final lib = File(p.join(dir.path, 'cells.lib'))
        ..writeAsStringSync(
          File(gateLevelFixture('cells.lib')).readAsStringSync(),
        );
      final without = await run(request());
      expect(without, isNot(contains('yosys/multiple-drivers')));
      final withLib = await run(request(liberty: lib.path));
      expect(cache.hits, 0);
      expect(withLib, contains('yosys/multiple-drivers'));
    },
    skip: yosys,
  );
}

bool _yosysOnPath() {
  final pathVar = Platform.environment['PATH'] ?? '';
  final exe = Platform.isWindows ? 'yosys.exe' : 'yosys';
  for (final d in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (d.isEmpty) continue;
    if (File('$d${Platform.pathSeparator}$exe').existsSync()) return true;
  }
  return false;
}
