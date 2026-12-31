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
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:lintcrux/services/engines/parallel_engine_runner.dart';
import 'package:lintcrux/services/engines/verilator/verilator_parser.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/lint_cache/cache_fingerprint.dart';
import 'package:lintcrux/services/lint_cache/cache_violation_codec.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';
import 'package:path/path.dart' as p;

// lintcrux#71: Pro's persistent lint cache keeps Verilator's parsed findings.
// An entry stored before the parser put a merge key on PROCASSINIT replays
// keyless findings, which would show q and cnt twice beside the netlist
// engine's. The Verilator parser revision in the cache key makes such an
// entry a miss. The findings are the recorded fixtures of
// procassinit_merge_test.dart (Verilator 5.052 output, Yosys netlist).

final String _fixture = p.absolute(
  'test/fixtures/systemverilog/netlist_initial_value',
);
final String _source = p.join(_fixture, 'plant.sv');

LintRunRequest _request() => LintRunRequest(
  sourceFiles: <String>[_source],
  binary: const EngineBinaryConfig(
    source: EngineBinarySource.system,
    path: '/usr/bin/verilator',
  ),
  language: HdlLanguage.systemVerilog,
  projectRoot: _fixture,
);

List<Violation> _verilator() => VerilatorParser(rootPath: _fixture).parse(
  File(p.join(_fixture, 'plant.verilator.txt')).readAsLinesSync(),
);

List<Violation> _netlist() {
  final scan = const InitialValueReader().readFile(
    File(p.join(_fixture, 'plant.proc.json')),
  );
  final engine = NetlistEngine();
  return <Violation>[
    for (final f in InitialValueRule.findings(scan))
      engine.initialValueViolation(
        f,
        YosysSpanPathResolver(_request()),
        SourceLocation(file: _source, line: 1, column: 1),
      ),
  ];
}

/// What an earlier LintCrux stored for Verilator on plant: the same
/// findings without a merge key, through the cache's own codec.
List<Violation> _preRevisionEntry() => CacheViolationCodec.decode(
  CacheViolationCodec.encode(<Violation>[
    for (final v in _verilator())
      v.copyWith(
        raw: <String, dynamic>{...v.raw}..remove(MergeKey.rawKey),
      ),
  ]),
);

/// A cache holding one Verilator entry, served for any lookup whose config
/// fingerprint is [servedFor].
class _OneEntryCache implements LintRunCacheService {
  _OneEntryCache(this.servedFor, this.entry);

  final String servedFor;
  final List<Violation> entry;
  int hits = 0;
  final StreamController<LintCacheInvalidationEvent> _ctrl =
      StreamController<LintCacheInvalidationEvent>.broadcast();

  @override
  Future<LintCacheEntry?> lookup(LintCacheKey key) async {
    if (key.engineId != 'verilator' || key.configFingerprint != servedFor) {
      return null;
    }
    hits++;
    final now = DateTime.now();
    return LintCacheEntry(
      key: key,
      violations: entry,
      createdAt: now,
      lastAccessedAt: now,
      runDurationMs: 1,
      filePath: _source,
    );
  }

  @override
  Future<void> store(LintCacheEntry entry) async {}

  @override
  Future<void> invalidate(LintCacheInvalidationEvent event) async {}

  @override
  Future<LintCacheStats> stats() async => const LintCacheStats(
    entryCount: 1,
    approximateBytes: 0,
    hitCount: 0,
    missCount: 0,
    invalidationCount: 0,
    oldestEntryAt: null,
    newestEntryAt: null,
    averageRunDurationMs: 0,
    estimatedTimeSavedMs: 0,
  );

  @override
  Future<void> clearAll() async {}

  @override
  Stream<LintCacheInvalidationEvent> get invalidations => _ctrl.stream;

  Future<void> shutdown() => _ctrl.close();
}

/// Replays fixed findings as an engine would.
class _ReplayEngine implements LintEngine {
  _ReplayEngine(this.id, this._violations);

  @override
  final String id;
  final List<Violation> _violations;
  int runCalls = 0;

  @override
  String get displayName => id;

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.systemVerilog},
  );

  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async => '5.052';

  @override
  Stream<Violation> run(LintRunRequest request) async* {
    runCalls++;
    yield* Stream<Violation>.fromIterable(_violations);
  }

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  void cancel() {}
}

Future<({List<Violation> shown, int verilatorRuns, int hits})> _run(
  String servedFor,
) async {
  final cache = _OneEntryCache(servedFor, _preRevisionEntry());
  addTearDown(cache.shutdown);
  final verilator = _ReplayEngine('verilator', _verilator());
  final netlist = _ReplayEngine('netlist', _netlist());
  final store = InMemoryViolationStore();
  final runner = ParallelEngineRunner(store, cache: cache);
  addTearDown(runner.dispose);
  await runner.runAll(<EngineRunPair>[
    EngineRunPair(engine: verilator, request: _request()),
    EngineRunPair(engine: netlist, request: _request()),
  ]);
  return (
    shown: store.all
        .where(
          (v) =>
              v.ruleId == 'netlist/initial-value' ||
              v.ruleId == 'verilator/PROCASSINIT',
        )
        .toList(),
    verilatorRuns: verilator.runCalls,
    hits: cache.hits,
  );
}

void main() {
  test('the pre-revision entry is keyless, as an earlier LintCrux stored '
      'it', () {
    final procassinit = _preRevisionEntry().where(
      (v) => v.ruleId == 'verilator/PROCASSINIT',
    );
    expect(procassinit, hasLength(2));
    expect(procassinit.map(MergeKey.of), everyElement(isNull));
  });

  test('a Verilator entry cached before the parser revision is a miss: '
      'plant shows three findings', () async {
    // Before the revision, Verilator's config fingerprint was the
    // engine-neutral one (cache_fingerprint_test.dart), so that is the key
    // the old entry sits under.
    final result = await _run(CacheFingerprint.configOf(_request()));
    expect(result.hits, 0);
    expect(result.verilatorRuns, 1);
    expect(result.shown, hasLength(3));
    expect(
      {for (final v in result.shown) v.raw['signal']: alsoReportedBy(v)},
      <String, List<String>>{
        'q': <String>['verilator'],
        'cnt': <String>['verilator'],
        'flag': <String>[],
      },
    );
  });

  test('oracle: had the key not changed, the stale entry would show q and '
      'cnt twice', () async {
    final result = await _run(
      CacheFingerprint.configOf(_request(), engineId: 'verilator'),
    );
    expect(result.hits, 1);
    expect(result.verilatorRuns, 0);
    expect(result.shown, hasLength(5));
  });
}
