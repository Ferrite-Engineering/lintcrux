// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The violation store shows merged findings: the boundary the table, the
// headless run, `--json`, MCP, SARIF and the baseline gate all read. Each
// engine's slice is kept as the engine wrote it, so replacing or patching one
// engine re-derives the view without losing what another engine reported.

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/violation_store.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';

const String _top = '/p/rtl/top.sv';
const String _fifo = '/p/rtl/fifo.sv';

Violation _v(
  String engine,
  String rule, {
  String file = _top,
  int line = 10,
  String? key,
  Severity severity = Severity.warning,
}) => Violation(
  engineId: engine,
  ruleId: '$engine/$rule',
  severity: severity,
  message: '$rule at $line',
  location: SourceLocation(file: file, line: line, column: 1),
  raw: <String, dynamic>{'merge_key': ?key},
);

void main() {
  late InMemoryViolationStore store;
  setUp(() => store = InMemoryViolationStore());
  tearDown(() => store.dispose());

  final cdc = _v('cdc', 'CDC_UNSYNC', line: 12, key: 'crossing/reg:top.q');
  final ext = _v('checkrtl', 'cdc', line: 4, key: 'crossing/reg:top.q');
  final plain = _v('checkrtl', 'dft', line: 30);

  test('two engines reporting one key read as one finding', () {
    store
      ..replaceFromEngine('checkrtl', <Violation>[ext, plain])
      ..replaceFromEngine('cdc', <Violation>[cdc]);
    expect(store.count, 2);
    expect(store.all, hasLength(2));
    final merged = store.byEngineOf('cdc').single;
    expect(merged.raw['also_reported_by'], <String>['checkrtl']);
    expect(store.byEngineOf('checkrtl'), <Violation>[plain]);
    expect(store.bySeverity[Severity.warning], hasLength(2));
    expect(store.byRule.containsKey('checkrtl/cdc'), isFalse);
    expect(store.byFile[_top], hasLength(2));
    expect(store.engineIds, <String>{'cdc', 'checkrtl'});
  });

  test('the order the engines finish in does not change the answer', () {
    store
      ..replaceFromEngine('cdc', <Violation>[cdc])
      ..replaceFromEngine('checkrtl', <Violation>[ext, plain]);
    expect(store.count, 2);
    expect(
      store.byEngineOf('cdc').single.raw['also_reported_by'],
      <String>['checkrtl'],
    );
    expect(store.byEngineOf('checkrtl'), <Violation>[plain]);
  });

  test('clearing the kept engine shows the other engine finding again', () {
    store
      ..replaceFromEngine('checkrtl', <Violation>[ext, plain])
      ..replaceFromEngine('cdc', <Violation>[cdc])
      ..replaceFromEngine('cdc', const <Violation>[]);
    expect(store.count, 2);
    expect(
      store.byEngineOf('checkrtl'),
      unorderedEquals(<Violation>[ext, plain]),
    );
    expect(store.byEngineOf('cdc'), isEmpty);
    expect(store.engineIds, <String>{'checkrtl'});
  });

  test('clearing the dropped engine removes the annotation', () {
    store
      ..replaceFromEngine('checkrtl', <Violation>[ext])
      ..replaceFromEngine('cdc', <Violation>[cdc])
      ..replaceFromEngine('checkrtl', const <Violation>[]);
    expect(store.all, <Violation>[cdc]);
    expect(store.all.single.raw.containsKey('also_reported_by'), isFalse);
  });

  test('a filter on an engine finds the findings it also reported', () {
    store
      ..replaceFromEngine('checkrtl', <Violation>[ext, plain])
      ..replaceFromEngine('cdc', <Violation>[cdc]);
    final byCheckrtl = store.filter(
      const ViolationFilter(engineIds: <String>{'checkrtl'}),
    );
    expect(
      byCheckrtl.map((v) => v.ruleId),
      unorderedEquals(<String>['cdc/CDC_UNSYNC', 'checkrtl/dft']),
    );
    final bySeverityAndEngine = store.filter(
      const ViolationFilter(
        severities: <Severity>{Severity.warning},
        engineIds: <String>{'checkrtl'},
      ),
    );
    expect(bySeverityAndEngine, hasLength(2));
    final byCdc = store.filter(
      const ViolationFilter(engineIds: <String>{'cdc'}),
    );
    expect(byCdc.map((v) => v.ruleId), <String>['cdc/CDC_UNSYNC']);
    final both = store.filter(
      const ViolationFilter(engineIds: <String>{'cdc', 'checkrtl'}),
    );
    expect(both, hasLength(2), reason: 'a merged finding is listed once');
  });

  test('an incremental patch re-derives the merge for the changed file', () {
    final extFifo = _v(
      'checkrtl',
      'cdc',
      file: _fifo,
      line: 7,
      key: 'crossing/reg:top.f',
    );
    final cdcFifo = _v(
      'cdc',
      'CDC_UNSYNC',
      file: _fifo,
      line: 8,
      key: 'crossing/reg:top.f',
    );
    store
      ..replaceFromEngine('checkrtl', <Violation>[ext, extFifo])
      ..replaceFromEngine('cdc', <Violation>[cdc, cdcFifo]);
    expect(store.count, 2);
    // The cdc finding in fifo.sv is fixed; checkrtl's comes back on its own.
    store.replacePartialFromEngine('cdc', <String>{_fifo}, const <Violation>[]);
    expect(store.count, 2);
    expect(store.byEngineOf('checkrtl'), <Violation>[extFifo]);
    expect(
      store.byEngineOf('cdc').single.raw['also_reported_by'],
      <String>['checkrtl'],
    );
    // And when it is reported again, the two collapse again.
    store.replacePartialFromEngine(
      'cdc',
      <String>{_fifo},
      <Violation>[cdcFifo],
    );
    expect(store.count, 2);
    expect(store.byEngineOf('checkrtl'), isEmpty);
  });

  test('a streamed keyed finding merges as it arrives', () {
    store
      ..replaceFromEngine('cdc', <Violation>[cdc])
      ..addStreaming(ext)
      ..addStreaming(plain);
    expect(store.count, 2);
    expect(store.byEngineOf('checkrtl'), <Violation>[plain]);
  });

  test('without keys the store behaves exactly as before', () {
    final a = _v('verilator', 'WIDTH', line: 1);
    final b = _v('verible', 'x', line: 1);
    store
      ..replaceFromEngine('verilator', <Violation>[a])
      ..replaceFromEngine('verible', <Violation>[b]);
    expect(store.all, <Violation>[a, b]);
    expect(identical(store.byEngineOf('verilator').single, a), isTrue);
  });
}
