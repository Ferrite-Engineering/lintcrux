// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/cdc/cdc_clock_resolver.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';

// The domain analysis over Yosys's own netlists of cdc_pins.sv and
// cdc_reconv_bus.sv (PROVENANCE.md), from both frontends, read the way the
// engine reads them (CdcNetlistReader). The expected classes are the RTL's
// answers in PROVENANCE.md; a crossing is keyed by the line of the
// `always_ff` that writes its destination.

const _fixture = 'test/fixtures/verilog/cdc';

/// Open core's resolver, except that clock nets 2 and 4 are synchronous to
/// each other, as clocks a `cdc.yaml` declares in one group are.
class _TwoAndFourSynchronous extends LiteralCdcClockResolver {
  const _TwoAndFourSynchronous();

  @override
  bool isAsynchronous(CdcDomainQuery query) {
    final pair = <Object>{query.sourceKey, query.destKey};
    if (pair.length == 2 && pair.containsAll(<int>[2, 4])) return false;
    return super.isAsynchronous(query);
  }
}

CdcAnalysisResult _analyze(
  String name,
  String frontend, {
  CdcDomainAnalysis analysis = const CdcDomainAnalysis(),
}) => analysis.analyze(
  const CdcNetlistReader().readFile(File('$_fixture/$name.$frontend.json')),
);

/// Crossings by the line of their destination.
Map<int, List<CdcCrossing>> _byLine(CdcAnalysisResult result) {
  final out = <int, List<CdcCrossing>>{};
  for (final c in result.crossings) {
    final line = c.destSpan?.line;
    expect(line, isNotNull, reason: '$c has no position');
    (out[line!] ??= <CdcCrossing>[]).add(c);
  }
  return out;
}

void main() {
  for (final frontend in <String>['yosys', 'slang']) {
    group('$frontend: cdc_pins.sv', () {
      late Map<int, List<CdcCrossing>> lines;
      late CdcAnalysisResult result;
      setUp(() {
        result = _analyze('cdc_pins', frontend);
        lines = _byLine(result);
      });

      test('the crossings are the nine cases and nothing else', () {
        expect(lines.keys.toSet(), <int>{23, 27, 32, 37, 41, 45, 49, 53, 57});
        expect(result.moduleName, 'cdc_pins');
        expect(result.reconvergences, isEmpty);
      });

      test('p1, p2, p3 and p9 are unsynchronized crossings', () {
        for (final line in <int>[23, 27, 32, 57]) {
          final c = lines[line]!.single;
          expect(c.syncKind, CdcSyncKind.none, reason: '$c');
          expect(c.mixedClocks, isEmpty);
        }
      });

      test('p4: logic mixing clk_a and clk_c, two crossings into r4', () {
        final p4 = lines[37]!;
        expect(p4.map((c) => c.netName).toSet(), <String>{'a', 'cq'});
        for (final c in p4) {
          expect(c.syncKind, CdcSyncKind.mixedDomainLogic, reason: '$c');
          expect(c.mixedClocks, <String>['clk_a', 'clk_c']);
          expect(c.captureLogic, CdcCaptureLogic.gates);
          expect(c.destName, 'r4');
          expect(c.isUnsafe, isTrue);
        }
      });

      test("p5: logic mixing clk_a with the flop's own clk_b", () {
        final c = lines[41]!.single;
        expect(c.syncKind, CdcSyncKind.mixedDomainLogic);
        expect(c.mixedClocks, <String>['clk_a', 'clk_b']);
      });

      test('p6: an inverter before a two-flop chain is logic before the '
          'synchronizer, not a synchronizer', () {
        final c = lines[45]!.single;
        expect(c.syncKind, CdcSyncKind.logicBeforeSync);
        expect(c.captureLogic, CdcCaptureLogic.inverter);
        expect(c.isUnsafe, isTrue);
        expect(c.isSynchronized, isTrue);
        expect(c.destName, 'r6');
      });

      test('p7: the marked synchronizer is safe and fully marked', () {
        final c = lines[49]!.single;
        expect(c.syncKind, CdcSyncKind.twoFlop);
        expect(c.captureLogic, CdcCaptureLogic.none);
        expect(c.unmarkedStages, isEmpty);
        expect(c.isUnsafe, isFalse);
      });

      test('p8: the unmarked synchronizer names both stages', () {
        final c = lines[53]!.single;
        expect(c.syncKind, CdcSyncKind.twoFlop);
        expect(c.unmarkedStages, <String>['s8a', 's8b']);
        expect(c.intentDeclared, isFalse);
      });

      test('a declared intent is carried on a synchronizer only', () {
        final asked = <String?>[];
        final declared = _analyze(
          'cdc_pins',
          frontend,
          analysis: CdcDomainAnalysis(
            declaredIntent:
                ({required sourceClock, required destClock, netName}) {
                  asked.add(netName);
                  return true;
                },
          ),
        );
        final byLine = _byLine(declared);
        expect(byLine[53]!.single.intentDeclared, isTrue);
        expect(byLine[23]!.single.intentDeclared, isFalse);
        // p6, p7 and p8 pass through a chain; nothing else is asked.
        expect(asked, hasLength(3));
      });
    });

    group('$frontend: cdc_reconv_bus.sv', () {
      late Map<int, List<CdcCrossing>> lines;
      late CdcAnalysisResult result;
      setUp(() {
        result = _analyze('cdc_reconv_bus', frontend);
        lines = _byLine(result);
      });

      test('b1 is a bus synchronized bit by bit, b2 a Gray pointer', () {
        expect(lines[24]!.single.syncKind, CdcSyncKind.perBitSyncBus);
        expect(lines[24]!.single.width, 4);
        expect(lines[29]!.single.syncKind, CdcSyncKind.grayCoded);
      });

      test('r1 and d1 are two-flop synchronizers', () {
        expect(
          lines[34]!.map((c) => c.syncKind).toList(),
          <CdcSyncKind>[CdcSyncKind.twoFlop, CdcSyncKind.twoFlop],
        );
        expect(lines[39]!.single.syncKind, CdcSyncKind.twoFlop);
      });

      test('r1 is the one reconvergence; d1 and the Gray bus are not', () {
        final r = result.reconvergences.single;
        expect(r.signals, <String>['x_a', 'y_a']);
        expect(r.destSpan?.line, 35);
        expect(r.destName, 'q[2]');
        expect(r.sourceClock, 'clk_a');
        expect(r.destClock, 'clk_b');
        expect(r.otherRegisterPaths, isEmpty);
        expect(r.relatedSpans.map((s) => s.line).toList(), <int>[34, 34]);
      });
    });
  }

  group('ASYNC_REG', () {
    test('any case, any value but false', () {
      bool marks(String key, String value) =>
          CdcDomainAnalysis.isAsyncRegAttribute(key, value);
      expect(marks('ASYNC_REG', 'TRUE'), isTrue);
      expect(marks('async_reg', 'true'), isTrue);
      expect(marks('ASYNC_REG', '00000000000000000000000000000001'), isTrue);
      expect(marks('ASYNC_REG', 'FALSE'), isFalse);
      expect(marks('ASYNC_REG', '00000000000000000000000000000000'), isFalse);
      expect(marks('ASYNC_REGISTER', 'TRUE'), isFalse);
      expect(marks('keep', 'TRUE'), isFalse);
    });

    test('the netlist reader keeps it on nets and nothing else', () {
      final model = const CdcNetlistReader().readFile(
        File('$_fixture/cdc_pins.yosys.json'),
      );
      final nets = model.topModule!.nets;
      expect(nets['s7a']!.attributes, <String, String>{'ASYNC_REG': 'TRUE'});
      expect(nets['s9']!.attributes, <String, String>{'ASYNC_REG': 'TRUE'});
      expect(nets['s8a']!.attributes, isEmpty);
      // slang writes `hdlname` beside it, which is dropped.
      final slang = const CdcNetlistReader().readFile(
        File('$_fixture/cdc_pins.slang.json'),
      );
      expect(slang.topModule!.nets['s7b']!.attributes, <String, String>{
        'ASYNC_REG': 'TRUE',
      });
      expect(slang.topModule!.nets['r1']!.attributes, isEmpty);
    });
  });

  group('mixing is between asynchronous domains, by hand', () {
    // `a` (clock net 2) and `c` (clock net 4) feed one gate in front of `r`
    // (clock net 3). With every clock asynchronous, that is mixed-domain
    // logic. With 2 and 4 declared synchronous to each other (as a Pro
    // `cdc.yaml` can), the gate mixes one domain, and `r` is two ordinary
    // crossings.
    NetlistModel gateOfTwo() {
      Cell cell(String type, Map<String, List<int>> pins) => Cell(
        name: type,
        type: type,
        parameters: const <String, String>{},
        attributes: const <String, String>{},
        portDirections: const <String, PortDirection>{},
        connections: <String, List<BitRef>>{
          for (final e in pins.entries)
            e.key: <BitRef>[for (final b in e.value) NetBit(b)],
        },
      );
      return NetlistModel(
        creator: 'hand-written',
        modules: <String, Module>{
          'top': Module(
            name: 'top',
            attributes: const <String, String>{'top': '1'},
            ports: const <String, Port>{},
            cells: <String, Cell>{
              'a': cell(r'$dff', <String, List<int>>{
                'CLK': <int>[2],
                'D': <int>[5],
                'Q': <int>[10],
              }),
              'c': cell(r'$dff', <String, List<int>>{
                'CLK': <int>[4],
                'D': <int>[6],
                'Q': <int>[11],
              }),
              'g': cell(r'$and', <String, List<int>>{
                'A': <int>[10],
                'B': <int>[11],
                'Y': <int>[12],
              }),
              'r': cell(r'$dff', <String, List<int>>{
                'CLK': <int>[3],
                'D': <int>[12],
                'Q': <int>[13],
              }),
            },
            nets: const <String, Net>{},
          ),
        },
      );
    }

    test('every clock asynchronous: mixed-domain logic', () {
      final kinds = const CdcDomainAnalysis()
          .analyze(gateOfTwo())
          .crossings
          .map((c) => c.syncKind)
          .toList();
      expect(kinds, <CdcSyncKind>[
        CdcSyncKind.mixedDomainLogic,
        CdcSyncKind.mixedDomainLogic,
      ]);
    });

    test('the two source clocks synchronous to each other: not mixing', () {
      final kinds = const CdcDomainAnalysis(
        clockResolver: _TwoAndFourSynchronous(),
      ).analyze(gateOfTwo()).crossings.map((c) => c.syncKind).toList();
      expect(kinds, <CdcSyncKind>[CdcSyncKind.none, CdcSyncKind.none]);
    });
  });

  group('reconvergence of one source synchronized bit by bit, by hand', () {
    // A two-bit source register whose bits are captured by separate
    // synchronizers (s0a -> s0b, s1a -> s1b), each one bit wide, and then
    // compared into one flop `q`. Named `ptr_gray`, the two crossings are
    // the bits of one Gray pointer and count as one signal; named `ptr_bin`,
    // they are two signals and their combination is a reconvergence.
    NetlistModel perBitInstances(String sourceName) {
      Cell cell(String type, Map<String, List<int>> pins) => Cell(
        name: type,
        type: type,
        parameters: const <String, String>{},
        attributes: const <String, String>{},
        portDirections: const <String, PortDirection>{},
        connections: <String, List<BitRef>>{
          for (final e in pins.entries)
            e.key: <BitRef>[for (final b in e.value) NetBit(b)],
        },
      );
      Net net(String name, List<int> bits) => Net(
        name: name,
        bits: <BitRef>[for (final b in bits) NetBit(b)],
        attributes: const <String, String>{},
      );
      Cell dff(int clk, List<int> d, List<int> q) => cell(
        r'$dff',
        <String, List<int>>{
          'CLK': <int>[clk],
          'D': d,
          'Q': q,
        },
      );
      return NetlistModel(
        creator: 'hand-written',
        modules: <String, Module>{
          'top': Module(
            name: 'top',
            attributes: const <String, String>{'top': '1'},
            ports: const <String, Port>{},
            cells: <String, Cell>{
              'src': dff(2, <int>[4, 5], <int>[10, 11]),
              's0a': dff(3, <int>[10], <int>[20]),
              's0b': dff(3, <int>[20], <int>[21]),
              's1a': dff(3, <int>[11], <int>[30]),
              's1b': dff(3, <int>[30], <int>[31]),
              'eq': cell(r'$eq', <String, List<int>>{
                'A': <int>[21, 31],
                'Y': <int>[40],
              }),
              'q': dff(3, <int>[40], <int>[41]),
            },
            nets: <String, Net>{
              sourceName: net(sourceName, <int>[10, 11]),
              'q': net('q', <int>[41]),
            },
          ),
        },
      );
    }

    test('the bits of a Gray pointer are one signal', () {
      final result = const CdcDomainAnalysis().analyze(
        perBitInstances('ptr_gray'),
      );
      expect(
        result.crossings.map((c) => c.syncKind).toSet(),
        <CdcSyncKind>{CdcSyncKind.grayCoded},
      );
      expect(result.reconvergences, isEmpty);
    });

    test('the bits of a binary bus are two signals', () {
      final result = const CdcDomainAnalysis().analyze(
        perBitInstances('ptr_bin'),
      );
      final r = result.reconvergences.single;
      expect(r.destRegisterPath, 'q');
      expect(r.destName, 'q');
      expect(r.signals, <String>['ptr_bin']);
    });
  });

  group('logic before a synchronizer, by hand', () {
    // A two-flop chain whose first stage takes `a` through [gate], built by
    // hand so the expected class is the netlist's meaning: one gate of the
    // given type between the source flop and the chain.
    NetlistModel chainBehind(String gate, {int inputs = 1}) {
      Cell cell(String type, Map<String, List<int>> pins) => Cell(
        name: type,
        type: type,
        parameters: const <String, String>{},
        attributes: const <String, String>{},
        portDirections: const <String, PortDirection>{},
        connections: <String, List<BitRef>>{
          for (final e in pins.entries)
            e.key: <BitRef>[for (final b in e.value) NetBit(b)],
        },
      );
      return NetlistModel(
        creator: 'hand-written',
        modules: <String, Module>{
          'top': Module(
            name: 'top',
            attributes: const <String, String>{'top': '1'},
            ports: const <String, Port>{
              'q': Port(
                name: 'q',
                direction: PortDirection.output,
                bits: <BitRef>[NetBit(14)],
              ),
            },
            cells: <String, Cell>{
              'a': cell(r'$dff', <String, List<int>>{
                'CLK': <int>[2],
                'D': <int>[4],
                'Q': <int>[10],
              }),
              'a2': cell(r'$dff', <String, List<int>>{
                'CLK': <int>[2],
                'D': <int>[5],
                'Q': <int>[11],
              }),
              'g': cell(gate, <String, List<int>>{
                'A': <int>[10],
                if (inputs == 2) 'B': <int>[11],
                'Y': <int>[12],
              }),
              's1': cell(r'$dff', <String, List<int>>{
                'CLK': <int>[3],
                'D': <int>[12],
                'Q': <int>[13],
              }),
              's2': cell(r'$dff', <String, List<int>>{
                'CLK': <int>[3],
                'D': <int>[13],
                'Q': <int>[14],
              }),
            },
            nets: const <String, Net>{},
          ),
        },
      );
    }

    CdcCrossing crossingFrom(NetlistModel model, String source) =>
        const CdcDomainAnalysis()
            .analyze(model)
            .crossings
            .singleWhere(
              (c) => c.sourceRegisterPath == source,
            );

    test(r'a $not is an inverter', () {
      final c = crossingFrom(chainBehind(r'$not'), 'a');
      expect(c.syncKind, CdcSyncKind.logicBeforeSync);
      expect(c.captureLogic, CdcCaptureLogic.inverter);
    });

    test(r'a one-bit $logic_not is an inverter', () {
      final c = crossingFrom(chainBehind(r'$logic_not'), 'a');
      expect(c.captureLogic, CdcCaptureLogic.inverter);
    });

    test('a gate of two same-domain inputs is logic, not mixing', () {
      final model = chainBehind(r'$and', inputs: 2);
      for (final source in <String>['a', 'a2']) {
        final c = crossingFrom(model, source);
        expect(c.syncKind, CdcSyncKind.logicBeforeSync, reason: '$c');
        expect(c.captureLogic, CdcCaptureLogic.gates);
        expect(c.mixedClocks, isEmpty);
      }
    });
  });

  group('ASYNC_REG on every counted stage, by hand', () {
    // `a` (clock net 2) crosses into a chain of [stages] dedicated flops
    // s1, s2, ... (clock net 3), the last driving an output port. The nets
    // named in [marked] carry ASYNC_REG.
    NetlistModel chainOf(int stages, {Set<String> marked = const {}}) =>
        _chain(stages, marked: marked);

    test('a two-flop chain is asked for its two stages, not a third flop', () {
      // The open-core classifier counts two stages whatever follows, so the
      // unmarked s3 behind a marked s1 and s2 was not a stage it counted.
      final c = const CdcDomainAnalysis()
          .analyze(chainOf(3, marked: <String>{'s1', 's2'}))
          .crossings
          .single;
      expect(c.syncKind, CdcSyncKind.twoFlop);
      expect(c.unmarkedStages, isEmpty);
    });

    test('a multi-flop chain is asked for every stage', () {
      final c = const CdcDomainAnalysis(
        classifier: _ChainsAreMultiFlop(),
      ).analyze(chainOf(3, marked: <String>{'s1', 's2'})).crossings.single;
      expect(c.syncKind, CdcSyncKind.multiFlop);
      expect(c.unmarkedStages, <String>['s3']);
    });

    test('a multi-flop chain marked throughout is clean', () {
      final c = const CdcDomainAnalysis(classifier: _ChainsAreMultiFlop())
          .analyze(chainOf(4, marked: <String>{'s1', 's2', 's3', 's4'}))
          .crossings
          .single;
      expect(c.unmarkedStages, isEmpty);
    });

    test('an unmarked multi-flop chain names every stage in order', () {
      final c = const CdcDomainAnalysis(
        classifier: _ChainsAreMultiFlop(),
      ).analyze(chainOf(4)).crossings.single;
      expect(c.unmarkedStages, <String>['s1', 's2', 's3', 's4']);
    });
  });

  group('a reconvergence walk a bound stops says so, by hand', () {
    bool notes(CdcAnalysisResult result) => result.diagnostics.any(
      (d) => d.startsWith('s1: ') && d.endsWith('was not followed'),
    );

    test('a chain of eight stages is walked to its end, silently', () {
      expect(notes(const CdcDomainAnalysis().analyze(_chain(8))), isFalse);
    });

    test('a chain past eight stages adds a note naming the synchronizer', () {
      final result = const CdcDomainAnalysis().analyze(_chain(9));
      expect(notes(result), isTrue, reason: '${result.diagnostics}');
      expect(
        result.diagnostics.where((d) => d.startsWith('s1: ')),
        hasLength(1),
      );
    });

    test('a cone of logic past the bit bound adds a note', () {
      final result = const CdcDomainAnalysis().analyze(
        _chain(2, inverters: 5000),
      );
      expect(notes(result), isTrue, reason: '${result.diagnostics}');
    });

    test('a cone of logic inside the bit bound is walked silently', () {
      final result = const CdcDomainAnalysis().analyze(
        _chain(2, inverters: 4000),
      );
      expect(notes(result), isFalse, reason: '${result.diagnostics}');
    });
  });
}

/// Open core's classifier, except that every clean chain is a
/// [CdcSyncKind.multiFlop] chain, as the Pro classifier answers for three
/// stages or more.
class _ChainsAreMultiFlop extends BasicCdcSyncClassifier {
  const _ChainsAreMultiFlop();

  @override
  CdcSyncKind classify(CdcClassificationContext context) {
    final kind = super.classify(context);
    return kind == CdcSyncKind.twoFlop ? CdcSyncKind.multiFlop : kind;
  }
}

/// `a` (clock net 2) crossing into a chain of [stages] dedicated flops `s1`,
/// `s2`, ... (clock net 3), each with a net of its name; those in [marked]
/// carry ASYNC_REG. The last stage drives an output port, through a series of
/// [inverters] when there are any.
NetlistModel _chain(
  int stages, {
  Set<String> marked = const <String>{},
  int inverters = 0,
}) {
  Cell cell(String type, Map<String, List<int>> pins) => Cell(
    name: type,
    type: type,
    parameters: const <String, String>{},
    attributes: const <String, String>{},
    portDirections: const <String, PortDirection>{},
    connections: <String, List<BitRef>>{
      for (final e in pins.entries)
        e.key: <BitRef>[for (final b in e.value) NetBit(b)],
    },
  );
  // Net bits: a's Q is 10; stage i's Q is 100 + i; inverter j's output is
  // 1000 + j.
  final cells = <String, Cell>{
    'a': cell(r'$dff', <String, List<int>>{
      'CLK': <int>[2],
      'D': <int>[4],
      'Q': <int>[10],
    }),
    for (var i = 1; i <= stages; i++)
      's$i': cell(r'$dff', <String, List<int>>{
        'CLK': <int>[3],
        'D': <int>[if (i == 1) 10 else 100 + i - 1],
        'Q': <int>[100 + i],
      }),
    for (var j = 0; j < inverters; j++)
      'n$j': cell(r'$not', <String, List<int>>{
        'A': <int>[if (j == 0) 100 + stages else 1000 + j - 1],
        'Y': <int>[1000 + j],
      }),
  };
  final out = inverters == 0 ? 100 + stages : 1000 + inverters - 1;
  return NetlistModel(
    creator: 'hand-written',
    modules: <String, Module>{
      'top': Module(
        name: 'top',
        attributes: const <String, String>{'top': '1'},
        ports: <String, Port>{
          'q': Port(
            name: 'q',
            direction: PortDirection.output,
            bits: <BitRef>[NetBit(out)],
          ),
        },
        cells: cells,
        nets: <String, Net>{
          for (var i = 1; i <= stages; i++)
            's$i': Net(
              name: 's$i',
              bits: <BitRef>[NetBit(100 + i)],
              attributes: marked.contains('s$i')
                  ? const <String, String>{'ASYNC_REG': 'TRUE'}
                  : const <String, String>{},
            ),
        },
      ),
    },
  );
}
