// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The cross-engine finding merge as a pure function. Every expected value
// below is written by hand from the rules in `FindingMerge`'s documentation
// (one finding per key across engines, LintCrux's own engines kept first,
// the others named, the dropped location kept, the most severe severity, a
// waiver on either finding kept), never from the code's own output.

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/domain/models/waiver.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';

Violation _v(
  String engine,
  String rule, {
  String file = '/p/rtl/top.sv',
  int line = 10,
  String? key,
  Severity severity = Severity.warning,
  Waiver? suppression,
  List<SourceLocation> related = const <SourceLocation>[],
  Map<String, dynamic> raw = const <String, dynamic>{},
}) => Violation(
  engineId: engine,
  ruleId: '$engine/$rule',
  severity: severity,
  message: '$rule on line $line',
  location: SourceLocation(file: file, line: line, column: 1),
  relatedLocations: related,
  suppression: suppression,
  raw: <String, dynamic>{...raw, 'merge_key': ?key},
);

final Waiver _waiver = Waiver(
  id: 'pragma:/p/rtl/top.sv:9',
  ruleId: 'verilator/PROCASSINIT',
  filePath: '/p/rtl/top.sv',
  reason: 'known',
  author: 'source',
  createdAt: DateTime.utc(2026, 12, 29),
);

void main() {
  group('MergeKey grammar', () {
    test('accepts the documented forms', () {
      for (final key in <String>[
        'crossing/reg:top.u_rx.sync_q',
        'reset/reg:top.q',
        'init/signal:top.counter',
        'gen/clock:clk_div',
        // A Verilog escaped identifier, as Yosys writes it after flatten.
        r'init/signal:top.\u_core.state[3]',
      ]) {
        expect(MergeKey.isValid(key), isTrue, reason: key);
      }
    });

    test('refuses everything else', () {
      for (final key in <String>[
        '',
        'reg:top.q', // no topic
        'Crossing/reg:top.q', // topic not lower case
        'crossing/wire:top.q', // unknown kind
        'crossing/reg:q', // no module part
        'crossing/reg:.q',
        'crossing/reg:top.',
        'crossing/reg:top.a b', // whitespace
        'crossing/clock:',
      ]) {
        expect(MergeKey.isValid(key), isFalse, reason: key);
      }
    });

    test('the builders write the grammar and refuse a bad name', () {
      expect(
        MergeKey.register('crossing', 'top', 'u_rx.sync_q'),
        'crossing/reg:top.u_rx.sync_q',
      );
      expect(
        MergeKey.signal('init', 'top', 'counter'),
        'init/signal:top.counter',
      );
      expect(MergeKey.clock('gen', 'clk_div'), 'gen/clock:clk_div');
      expect(
        () => MergeKey.register('crossing', 'top', ''),
        throwsArgumentError,
      );
      expect(() => MergeKey.clock('Gen', 'clk'), throwsArgumentError);
    });

    test('a key is read from raw, or from a SARIF result properties', () {
      expect(
        MergeKey.of(_v('cdc', 'X', key: 'crossing/reg:top.q')),
        'crossing/reg:top.q',
      );
      expect(
        MergeKey.of(
          _v(
            'cdc',
            'X',
            raw: <String, dynamic>{
              'properties': <String, dynamic>{
                'merge_key': 'crossing/reg:top.q',
              },
            },
          ),
        ),
        'crossing/reg:top.q',
      );
      expect(MergeKey.of(_v('cdc', 'X', key: 'not a key')), isNull);
      expect(MergeKey.of(_v('cdc', 'X')), isNull);
    });
  });

  group('precedence', () {
    test("LintCrux's own engines first, in order, then the others by id", () {
      final ids = <String>[
        'verilator',
        'slang',
        'constraints',
        'checkrtl',
        'cdc',
      ]..sort(FindingMerge.compareEngines);
      expect(ids, <String>[
        'cdc',
        'constraints',
        'checkrtl',
        'slang',
        'verilator',
      ]);
    });
  });

  group('merge', () {
    test('two engines, one key: one finding, both engines named', () {
      final cdc = _v('cdc', 'CDC_UNSYNC', line: 12, key: 'crossing/reg:top.q');
      final ext = _v('checkrtl', 'cdc', line: 4, key: 'crossing/reg:top.q');
      final out = FindingMerge.merge(<Violation>[ext, cdc]);
      expect(out, hasLength(1));
      final kept = out.single;
      expect(kept.engineId, 'cdc');
      expect(kept.ruleId, 'cdc/CDC_UNSYNC');
      expect(kept.message, 'CDC_UNSYNC on line 12');
      expect(kept.location.line, 12);
      expect(kept.raw['also_reported_by'], <String>['checkrtl']);
      expect(kept.raw['merge_key'], 'crossing/reg:top.q');
      expect(
        kept.relatedLocations,
        <SourceLocation>[
          const SourceLocation(file: '/p/rtl/top.sv', line: 4, column: 1),
        ],
      );
      expect(alsoReportedBy(kept), <String>['checkrtl']);
      expect(reportingEngines(kept), <String>['cdc', 'checkrtl']);
    });

    test('the same key twice from one engine stays two findings', () {
      final a = _v(
        'verilator',
        'PROCASSINIT',
        line: 3,
        key: 'init/signal:top.a',
      );
      final b = _v(
        'verilator',
        'PROCASSINIT',
        line: 9,
        key: 'init/signal:top.a',
      );
      final out = FindingMerge.merge(<Violation>[a, b]);
      expect(out, <Violation>[a, b]);
      expect(out.every((v) => !v.raw.containsKey('also_reported_by')), isTrue);
    });

    test(
      'the kept engine reporting a key twice keeps both, each annotated',
      () {
        final a = _v('cdc', 'CDC_UNSYNC', line: 3, key: 'crossing/reg:top.q');
        final b = _v('cdc', 'CDC_UNSYNC', line: 9, key: 'crossing/reg:top.q');
        final c = _v('slang', 'x', line: 20, key: 'crossing/reg:top.q');
        final out = FindingMerge.merge(<Violation>[a, c, b]);
        expect(out.map((v) => v.location.line), <int>[3, 9]);
        for (final v in out) {
          expect(v.raw['also_reported_by'], <String>['slang']);
          expect(v.relatedLocations.single.line, 20);
        }
      },
    );

    test('a finding without a key, or with a bad one, is untouched', () {
      final a = _v('cdc', 'CDC_UNSYNC', line: 3);
      final b = _v('verilator', 'PROCASSINIT', line: 3);
      final c = _v('slang', 'x', line: 3, key: 'crossing/reg:q');
      final d = _v('verible', 'x', line: 3, key: 'crossing/reg:q');
      final input = <Violation>[a, b, c, d];
      expect(identical(FindingMerge.merge(input), input), isTrue);
    });

    test('different keys never merge, however close', () {
      final input = <Violation>[
        _v('cdc', 'A', key: 'crossing/reg:top.q'),
        _v('slang', 'A', key: 'crossing/reg:top.Q'),
        _v('verible', 'A', key: 'crossing/reg:top.q1'),
        _v('verilator', 'A', key: 'reset/reg:top.q'),
      ];
      expect(FindingMerge.merge(input), hasLength(4));
    });

    test('three engines: the first-party one kept, the others in order', () {
      final out = FindingMerge.merge(<Violation>[
        _v('verilator', 'PROCASSINIT', line: 5, key: 'init/signal:top.r'),
        _v('constraints', 'INIT', line: 6, key: 'init/signal:top.r'),
        _v('checkrtl', 'init', line: 7, key: 'init/signal:top.r'),
      ]);
      expect(out.single.engineId, 'constraints');
      expect(out.single.raw['also_reported_by'], <String>[
        'checkrtl',
        'verilator',
      ]);
      expect(out.single.relatedLocations.map((l) => l.line), <int>[7, 5]);
    });

    test('external engines only: the first by id is kept', () {
      final out = FindingMerge.merge(<Violation>[
        _v('verilator', 'PROCASSINIT', key: 'init/signal:top.r'),
        _v('slang', 'init', key: 'init/signal:top.r'),
      ]);
      expect(out.single.engineId, 'slang');
      expect(out.single.raw['also_reported_by'], <String>['verilator']);
    });

    test('the most severe severity of the group is kept', () {
      final out = FindingMerge.merge(<Violation>[
        _v('cdc', 'A', key: 'crossing/reg:top.q', severity: Severity.note),
        _v('slang', 'A', key: 'crossing/reg:top.q', severity: Severity.error),
      ]);
      expect(out.single.severity, Severity.error);
      expect(out.single.engineId, 'cdc');
    });

    test('a waiver on the dropped finding suppresses the merged one', () {
      final out = FindingMerge.merge(<Violation>[
        _v('cdc', 'A', key: 'init/signal:top.r'),
        _v(
          'verilator',
          'PROCASSINIT',
          key: 'init/signal:top.r',
          suppression: _waiver,
        ),
      ]);
      expect(out.single.engineId, 'cdc');
      expect(out.single.suppression, _waiver);
      expect(out.single.isSuppressed, isTrue);
    });

    test('a waiver on the kept finding stays', () {
      final out = FindingMerge.merge(<Violation>[
        _v('cdc', 'A', key: 'init/signal:top.r', suppression: _waiver),
        _v('verilator', 'PROCASSINIT', key: 'init/signal:top.r'),
      ]);
      expect(out.single.suppression, _waiver);
    });

    test('the same location is not listed twice', () {
      final out = FindingMerge.merge(<Violation>[
        _v('cdc', 'A', line: 7, key: 'init/signal:top.r'),
        _v('verilator', 'B', line: 7, key: 'init/signal:top.r'),
      ]);
      expect(out.single.relatedLocations, isEmpty);
    });

    test('merging a merged list changes nothing', () {
      final once = FindingMerge.merge(<Violation>[
        _v('cdc', 'A', line: 1, key: 'init/signal:top.r'),
        _v('verilator', 'B', line: 2, key: 'init/signal:top.r'),
        _v('verible', 'C', line: 3),
      ]);
      final twice = FindingMerge.merge(once);
      expect(twice, once);
      expect(twice.first.raw['also_reported_by'], <String>['verilator']);
    });

    test('order is kept: a kept finding stays where it was', () {
      final out = FindingMerge.merge(<Violation>[
        _v('verible', 'first', line: 1),
        _v('verilator', 'B', line: 2, key: 'init/signal:top.r'),
        _v('verible', 'middle', line: 3),
        _v('cdc', 'A', line: 4, key: 'init/signal:top.r'),
        _v('verible', 'last', line: 5),
      ]);
      expect(out.map((v) => v.location.line), <int>[1, 3, 4, 5]);
    });
  });
}
