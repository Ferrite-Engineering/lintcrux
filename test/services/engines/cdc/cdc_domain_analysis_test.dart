// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';

/// CDC engine, against the real EDU capstone design.
///
/// `cdc-soc-capstone` is LintCrux's CDC gate fixture and it is close to
/// ideal: a producer in `clk_a`, a consumer in `clk_b`, a `req` bit crossing
/// through a correct two-flop synchronizer, and an 8-bit `data` bus crossing
/// with nothing at all. One design containing both the safe and the unsafe
/// case is what makes the gate meaningful — a fixture with only the hazard
/// would pass a detector that flags everything.
///
/// The gates, restated as tests:
///   1. ingestion — the capstone parses
///   2. domains — the two domains are identified
///   3. crossings — `data` is flagged unsync-multi-bit and `req` is NOT
///      flagged
const _sources = <String>[
  'test/fixtures/verilog/cdc/soc_top.v',
  'test/fixtures/verilog/cdc/producer.v',
  'test/fixtures/verilog/cdc/consumer.v',
  'test/fixtures/verilog/cdc/sync2.v',
];

/// The capstone plus a top that uses the captured value downstream — the shape
/// that used to defeat synchronizer recognition. See `downstream_use.v`.
const _downstreamSources = <String>[
  ..._sources,
  'test/fixtures/verilog/cdc/downstream_use.v',
];

void main() {
  const analysis = CdcDomainAnalysis();
  late bool yosysAvailable;

  setUpAll(() async {
    final probe = await YosysAvailabilityService(
      runner: const DefaultProcessRunner(),
    ).probe();
    yosysAvailable = probe.isAvailable;
  });

  Future<NetlistModel?> elaborate({
    List<String> sources = _sources,
    String topModule = 'soc_top',
  }) async {
    final result = await YosysRunner().run(
      YosysRunRequest(
        sources: <YosysSourceFile>[
          for (final path in sources) YosysSourceFile(path),
        ],
        topModule: topModule,
        // `flatten` is required, not cosmetic: without it every module is its
        // own scope and a crossing between two instances is invisible. `opt` is
        // deliberately NOT run — it folds the very structure CDC reads.
        extraCommands: const <String>['flatten'],
      ),
    );
    if (result is! YosysRunSuccess) {
      fail(
        'yosys elaboration of the capstone failed: '
        '${result is YosysRunFailure ? result.stderr : result}',
      );
    }
    return const YosysJsonParser().parse(result.rawJson);
  }

  Future<CdcAnalysisResult> run() async =>
      analysis.analyze((await elaborate())!);

  Future<CdcAnalysisResult> runDownstream() async => analysis.analyze(
    (await elaborate(
      sources: _downstreamSources,
      topModule: 'downstream_use',
    ))!,
  );

  group('ingestion', () {
    test('the capstone elaborates and parses', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final model = await elaborate();
      expect(model, isNotNull);
      expect(model!.topModule, isNotNull);
      expect(model.topModule!.cells, isNotEmpty);
    });
  });

  group('clock inference and domain partitioning', () {
    test('exactly two clock domains are found', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final result = await run();
      expect(
        result.domains,
        hasLength(2),
        reason:
            'clk_a and clk_b; got '
            '${result.domains.map((d) => d.clockName).toList()}',
      );
      expect(
        result.domains.map((d) => d.clockName).toSet(),
        containsAll(<String>['clk_a', 'clk_b']),
      );
    });

    test('every register lands in exactly one domain', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final result = await run();
      final all = <String>[];
      for (final d in result.domains) {
        all.addAll(d.registerPaths);
      }
      expect(
        all.toSet(),
        hasLength(all.length),
        reason: 'a register in two domains would double-count every crossing',
      );
    });
  });

  group('crossing enumeration and classification', () {
    test('the unsynchronized data bus is flagged as multi-bit', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final result = await run();
      final unsafeMultiBit = result.crossings
          .where((c) => c.isUnsafe && c.width > 1)
          .toList();
      expect(
        unsafeMultiBit,
        isNotEmpty,
        reason:
            'the 8-bit data bus crosses clk_a -> clk_b with no synchronizer; '
            'crossings found: ${result.crossings}',
      );
      // Width matters: eight findings of one bit would be the wrong answer to
      // the right question. Incoherence is a property of the bus, not the bit.
      expect(unsafeMultiBit.first.width, greaterThan(1));
      expect(unsafeMultiBit.first.syncKind, CdcSyncKind.none);
    });

    test('the two-flop synchronized req is NOT flagged', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      // The half of the gate that decides whether the engine is usable. A CDC
      // tool that cannot see a correct synchronizer flags every well-designed
      // crossing, and an engineer told their correct code is broken uninstalls
      // it. Crying wolf is worse than silence here.
      final result = await run();
      final safe = result.crossings.where(
        (c) => c.syncKind == CdcSyncKind.twoFlop,
      );
      expect(
        safe,
        isNotEmpty,
        reason:
            'the req bit crosses through sync2 and must be recognised as '
            'protected; crossings: ${result.crossings}',
      );
      expect(safe.every((c) => c.width == 1), isTrue);
    });

    test('crossings carry both clock names for the report', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final result = await run();
      expect(result.crossings, isNotEmpty);
      for (final c in result.crossings) {
        expect(c.sourceClock, isNotEmpty);
        expect(c.destClock, isNotEmpty);
        expect(
          c.sourceClock,
          isNot(c.destClock),
          reason: 'a same-domain pair is not a crossing and must not be listed',
        );
      }
    });
  });

  group('a captured value in use is not a synchronizer', () {
    // Both assertions here failed before the dedication check landed, and they
    // failed in the worst possible direction: the hazard was reported as
    // protected. The trigger is not exotic — it is registering a value you just
    // captured, which nearly every real design does somewhere downstream of a
    // crossing. A CDC tool that goes quiet when the design gets more realistic
    // is worse than one that was never installed.
    test(
      'a downstream flop does not make an unsynchronized bus safe',
      () async {
        if (!yosysAvailable) {
          markTestSkipped('yosys not on PATH');
          return;
        }
        final result = await runDownstream();
        final busCrossings = result.crossings
            .where((c) => c.width > 1)
            .toList();
        expect(
          busCrossings,
          isNotEmpty,
          reason: 'the data bus still crosses; crossings: ${result.crossings}',
        );
        expect(
          busCrossings.every((c) => c.isUnsafe),
          isTrue,
          reason:
              'nothing was added between the domains, so the bus is exactly as '
              'unprotected as it is in soc_top; got '
              '${busCrossings.map((c) => c.syncKind).toList()}',
        );
        expect(
          busCrossings.map((c) => c.syncKind),
          everyElement(CdcSyncKind.none),
          reason:
              'reporting twoFlop here is a false clean, and reporting '
              'comboInSync replaces "no synchronizer" with a milder finding',
        );
      },
    );

    test('the real synchronizer is still recognised alongside it', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      // The other half: a fix that stopped recognising sync2 would pass the
      // test above by crying wolf on everything.
      final result = await runDownstream();
      final safe = result.crossings.where(
        (c) => c.syncKind == CdcSyncKind.twoFlop,
      );
      expect(
        safe,
        isNotEmpty,
        reason:
            'req still crosses through sync2, whose meta stage feeds nothing '
            'but ff; crossings: ${result.crossings}',
      );
      expect(safe.every((c) => c.width == 1), isTrue);
    });
  });

  group('synchronizer shapes (issue #59)', () {
    // The netlists are Yosys's own output for the two fixtures, from both
    // frontends (PROVENANCE.md), so these run with no Yosys installed. The
    // expected table is derived from the RTL, line by line, in PROVENANCE.md;
    // a crossing is keyed by the line of the `always_ff` that writes its
    // destination.
    const holes = 'test/fixtures/verilog/cdc/cdc_holes';
    const negatives = 'test/fixtures/verilog/cdc/cdc_sync_negatives';

    Map<int, CdcCrossing> byLine(String fixture) {
      final model = const YosysJsonParser().parse(
        File(fixture).readAsStringSync(),
      );
      final result = analysis.analyze(model);
      expect(result.domains, hasLength(2), reason: '${result.domains}');
      final out = <int, CdcCrossing>{};
      for (final c in result.crossings) {
        final line = c.destSpan?.line;
        expect(line, isNotNull, reason: '$c has no position');
        expect(out.containsKey(line), isFalse, reason: 'two at line $line');
        out[line!] = c;
      }
      return out;
    }

    // cdc_holes.sv, one case per line: the synchronizers are protected, the
    // unsynchronized flops are single-bit crossings of `a`.
    const holesTable = <(int, String, CdcSyncKind)>[
      (14, 'case 0, the plain two-flop chain', CdcSyncKind.twoFlop),
      // The first stage feeds the second through the second's reset
      // multiplexer.
      (18, 'case 1, the chain with a synchronous reset', CdcSyncKind.twoFlop),
      // Bit 0 of the register feeds only its bit 1.
      (24, 'case 2, the vector shift', CdcSyncKind.twoFlop),
      (28, 'case 3, the vector shift with a reset', CdcSyncKind.twoFlop),
      // `a[4]` behind an enable and a reset: two multiplexers deep.
      (33, 'case 4, enable and reset, no synchronizer', CdcSyncKind.none),
      (38, 'case 5, enable, no synchronizer', CdcSyncKind.none),
    ];

    for (final frontend in <String>['yosys', 'slang']) {
      for (final (line, what, kind) in holesTable) {
        test('$frontend: line $line, $what, is ${kind.name}, one bit wide', () {
          final crossings = byLine('$holes.$frontend.json');
          final c = crossings[line];
          expect(c, isNotNull, reason: 'no crossing at line $line: $crossings');
          expect(c!.syncKind, kind, reason: '$c');
          expect(c.isUnsafe, kind == CdcSyncKind.none, reason: '$c');
          // Line 28's two destination bits do not make `a[3]` a two-bit bus.
          expect(c.width, 1, reason: '$c');
          expect(c.netName, 'a', reason: '$c');
        });
      }

      test('$frontend: cdc_holes.sv has no other crossing', () {
        expect(byLine('$holes.$frontend.json').keys.toSet(), <int>{
          for (final (line, _, _) in holesTable) line,
        });
      });

      test('$frontend: a stage in use, or a crossing on a reset or an '
          'enable, stays an unsynchronized crossing', () {
        final crossings = byLine('$negatives.$frontend.json');
        // 18: `n0a` also feeds `n0use`. 25: `v1[0]` also feeds `q[2]`.
        // 29: `a[2]` is `n2`'s reset. 34: `a[3]` is `n3`'s enable.
        expect(crossings.keys.toSet(), <int>{18, 25, 29, 34});
        for (final c in crossings.values) {
          expect(c.syncKind, CdcSyncKind.none, reason: '$c');
          expect(c.width, 1, reason: '$c');
        }
      });
    }

    test('the netlist fixtures are the ones PROVENANCE.md describes', () {
      for (final name in <String>[
        '$holes.sv',
        '$holes.yosys.json',
        '$holes.slang.json',
        '$negatives.sv',
        '$negatives.yosys.json',
        '$negatives.slang.json',
      ]) {
        final text = File(name).readAsStringSync();
        // Scrubbed to base names: no machine's directory in a public fixture.
        expect(text, isNot(contains('/Users/')), reason: name);
        expect(text, isNot(contains(r':\')), reason: name);
      }
    });
  });

  group('findings name the net a reader would recognise', () {
    test(
      'the crossing carries the source net name, not a generated one',
      () async {
        if (!yosysAvailable) {
          markTestSkipped('yosys not on PATH');
          return;
        }
        // The name used to be read off the destination register's D bit, which
        // after `proc` is the output of the reset mux that pass just built. Its
        // only name is `$`-prefixed, so it was discarded and every crossing in a
        // design written with a reset — that is, every real design — reported as
        // "An unnamed 8-bit bus".
        final result = await run();
        final bus = result.crossings.firstWhere((c) => c.width > 1);
        expect(
          bus.netName,
          'data',
          reason: 'crossings: ${result.crossings}, name: ${bus.netName}',
        );
      },
    );
  });

  group('reviewed crossings', () {
    // The seam the Pro overlay's `cdc.yaml` `waive:` rules answer through. It
    // is asserted here, against the open-core analysis with a hand-written
    // hook, because the overlay's rules once parsed and validated cleanly and
    // then changed nothing: the lookup existed and nothing called it. A test
    // that fails when the hook has no effect is what keeps that from
    // recurring.
    test('a reviewed crossing becomes a safe, reasoned crossing', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      const reason = 'written once at boot, before clk_b leaves reset';
      final asked = <String>[];
      final reviewed = CdcDomainAnalysis(
        reviewedCrossing:
            ({required sourceClock, required destClock, netName}) {
              asked.add('$sourceClock>$destClock:$netName');
              return sourceClock == 'clk_a' &&
                      destClock == 'clk_b' &&
                      netName == 'data'
                  ? reason
                  : null;
            },
      );
      final result = reviewed.analyze((await elaborate())!);

      final bus = result.crossings.singleWhere((c) => c.width > 1);
      expect(bus.syncKind, CdcSyncKind.reviewed);
      expect(bus.reviewReason, reason);
      expect(
        bus.isUnsafe,
        isFalse,
        reason: 'an accepted crossing is not a hazard to report',
      );
      expect(
        result.crossings.where((c) => c.isUnsafe),
        isEmpty,
        reason: 'the bus was the only unprotected crossing in the capstone',
      );
      // The hook is a question about unprotected crossings only: the
      // two-flop `req` keeps its structural answer and is never asked about.
      expect(asked, <String>['clk_a>clk_b:data']);
      expect(
        result.crossings.where((c) => c.syncKind == CdcSyncKind.twoFlop),
        isNotEmpty,
      );
    });

    test('a hook that accepts nothing changes nothing', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final declined = CdcDomainAnalysis(
        reviewedCrossing:
            ({required sourceClock, required destClock, netName}) => null,
      );
      final result = declined.analyze((await elaborate())!);
      final bus = result.crossings.singleWhere((c) => c.width > 1);
      expect(bus.syncKind, CdcSyncKind.none);
      expect(bus.reviewReason, isNull);
      expect(bus.isUnsafe, isTrue);
    });

    test('the kind is safe and the reason travels through copyWith', () {
      const crossing = CdcCrossing(
        sourceRegisterPath: 'a',
        destRegisterPath: 'b',
        sourceClock: 'clk_a',
        destClock: 'clk_b',
        width: 8,
        syncKind: CdcSyncKind.none,
        netName: 'data',
      );
      expect(crossing.isUnsafe, isTrue);
      final reviewed = crossing.copyWith(
        syncKind: CdcSyncKind.reviewed,
        reviewReason: 'accepted',
      );
      expect(reviewed.isUnsafe, isFalse);
      expect(reviewed.reviewReason, 'accepted');
      expect(reviewed.netName, 'data');
      expect(reviewed.width, 8);
    });
  });

  group('the netlist shape the yosys-slang frontend writes', () {
    // The capstone's structure as yosys-slang writes it after `flatten`: an
    // asynchronous reset makes every flop an `$aldff` (async load of a
    // constant) rather than an `$adff`, and every value that passes through
    // an instance port goes through a `$buf`. Built by hand so the expected
    // answer is the RTL's meaning, not the output of the code under test:
    // `req` crosses clk_a -> clk_b through a private two-flop chain, a 4-bit
    // `data` bus crosses with nothing in between.
    Map<String, Object?> cell(
      String type,
      Map<String, List<Object>> connections,
    ) => <String, Object?>{
      'hide_name': 0,
      'type': type,
      'parameters': <String, Object?>{},
      'attributes': <String, Object?>{},
      'port_directions': <String, Object?>{
        for (final port in connections.keys)
          port: port == 'Q' || port == 'Y' ? 'output' : 'input',
      },
      'connections': connections,
    };
    Map<String, Object?> aldff(int clk, List<Object> d, List<Object> q) =>
        cell(r'$aldff', <String, List<Object>>{
          'CLK': <Object>[clk],
          'ALOAD': <Object>[4],
          'AD': <Object>[for (final _ in q) '0'],
          'D': d,
          'Q': q,
        });
    Map<String, Object?> buf(List<Object> a, List<Object> y) =>
        cell(r'$buf', <String, List<Object>>{'A': a, 'Y': y});
    Map<String, Object?> port(String direction, List<Object> bits) =>
        <String, Object?>{'direction': direction, 'bits': bits};
    Map<String, Object?> net(List<Object> bits) => <String, Object?>{
      'hide_name': 0,
      'bits': bits,
      'attributes': <String, Object?>{},
    };

    NetlistModel slangShaped() => const YosysJsonParser().parse(
      jsonEncode(<String, Object?>{
        'creator': 'hand-written',
        'modules': <String, Object?>{
          'soc_top': <String, Object?>{
            'attributes': <String, Object?>{'top': '1'},
            'ports': <String, Object?>{
              'clk_a': port('input', <Object>[2]),
              'clk_b': port('input', <Object>[3]),
              'rst_n': port('input', <Object>[4]),
              'req_in': port('input', <Object>[5]),
              'd_in': port('input', <Object>[40, 41, 42, 43]),
              'req_out': port('output', <Object>[15]),
              'captured': port('output', <Object>[50, 51, 52, 53]),
            },
            'cells': <String, Object?>{
              'u_prod.req': aldff(2, <Object>[5], <Object>[10]),
              'u_prod.data': aldff(
                2,
                <Object>[40, 41, 42, 43],
                <Object>[20, 21, 22, 23],
              ),
              r'$buf$req': buf(<Object>[10], <Object>[11]),
              'u_sync.s1': aldff(3, <Object>[11], <Object>[12]),
              r'$buf$s1': buf(<Object>[12], <Object>[13]),
              'u_sync.s2': aldff(3, <Object>[13], <Object>[14]),
              r'$buf$s2': buf(<Object>[14], <Object>[15]),
              r'$buf$data': buf(
                <Object>[20, 21, 22, 23],
                <Object>[30, 31, 32, 33],
              ),
              'u_cons.captured': aldff(
                3,
                <Object>[30, 31, 32, 33],
                <Object>[50, 51, 52, 53],
              ),
            },
            'netnames': <String, Object?>{
              'clk_a': net(<Object>[2]),
              'clk_b': net(<Object>[3]),
              'req': net(<Object>[10]),
              'u_sync.d': net(<Object>[11]),
              'data': net(<Object>[20, 21, 22, 23]),
              'u_cons.data_bus': net(<Object>[30, 31, 32, 33]),
            },
          },
        },
      }),
    );

    test('async-load flops are registers in their clock domains', () {
      final result = analysis.analyze(slangShaped(), topModuleName: 'soc_top');
      expect(
        result.domains.map((d) => d.clockName).toSet(),
        <String>{'clk_a', 'clk_b'},
        reason: 'an \$aldff is a flop on CLK; got ${result.diagnostics}',
      );
    });

    test('the bus is an unsynchronized 4-bit crossing, named data', () {
      final result = analysis.analyze(slangShaped(), topModuleName: 'soc_top');
      final bus = result.crossings.singleWhere(
        (c) => c.destRegisterPath == 'u_cons.captured',
      );
      expect(bus.width, 4);
      expect(bus.syncKind, CdcSyncKind.none);
      expect(bus.isUnsafe, isTrue);
      expect(bus.netName, 'data');
    });

    test('req through buffered synchronizer stages is a two-flop chain', () {
      // The buffers are wires. Kept, they are the only reader of the first
      // stage, and a correct synchronizer reports as unprotected.
      final result = analysis.analyze(slangShaped(), topModuleName: 'soc_top');
      final req = result.crossings.singleWhere(
        (c) => c.destRegisterPath == 'u_sync.s1',
      );
      expect(req.width, 1);
      expect(req.syncKind, CdcSyncKind.twoFlop);
      expect(req.isUnsafe, isFalse);
    });

    test('a module with no buffer is returned unchanged', () {
      final model = slangShaped();
      final module = model.modules['soc_top']!;
      final once = CdcDomainAnalysis.withoutBuffers(module);
      expect(once.cells.values.where((c) => c.type == r'$buf'), isEmpty);
      expect(identical(CdcDomainAnalysis.withoutBuffers(once), once), isTrue);
    });

    test('a loop of buffers ends instead of spinning', () {
      final looped = Module(
        name: 'loop',
        attributes: const <String, String>{},
        ports: const <String, Port>{},
        cells: <String, Cell>{
          'b1': Cell.fromJson('b1', buf(<Object>[7], <Object>[8])),
          'b2': Cell.fromJson('b2', buf(<Object>[8], <Object>[7])),
        },
        nets: const <String, Net>{},
      );
      expect(CdcDomainAnalysis.withoutBuffers(looped).cells, isEmpty);
    });
  });

  group('bounded by design', () {
    test('a single-domain design reports no crossings, and says why', () {
      // Silence and "nothing to analyse" look identical to a user. A design
      // that elaborated to one clock when they expected two should learn that
      // from the tool rather than from a blank report.
      const empty = NetlistModel(creator: 'test', modules: <String, Module>{});
      final result = analysis.analyze(empty);
      expect(result.crossings, isEmpty);
      expect(result.diagnostics, isNotEmpty);
    });
  });
}
