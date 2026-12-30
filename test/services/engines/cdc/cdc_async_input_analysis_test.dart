// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_netlist/crux_netlist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/services/engines/cdc/cdc_clock_resolver.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/cdc/cdc_input_declarations.dart';
import 'package:lintcrux/services/engines/constraints/constraint_parsers.dart';

// How the domain analysis treats top-level inputs (#66), on netlists built by
// hand so each expectation is the netlist's own meaning: one clock on net 1
// (port `clk`), flops written as Yosys's `$dff` and `$adff`.

Cell _cell(String type, Map<String, List<int>> pins) => Cell(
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

Cell _dff(int d, int q, {int clk = 1}) => _cell(r'$dff', <String, List<int>>{
  'CLK': <int>[clk],
  'D': <int>[d],
  'Q': <int>[q],
});

/// A module `top` with the input ports [inputs] (name to bits), the clock
/// port `clk` on net 1, an output `q` on net 99, and [cells]. [offsets] gives
/// an input's declared least significant index (`[2:1]` is offset 1).
NetlistModel _design(
  Map<String, List<int>> inputs,
  Map<String, Cell> cells, {
  Map<String, int> offsets = const <String, int>{},
}) => NetlistModel(
  creator: 'hand-written',
  modules: <String, Module>{
    'top': Module(
      name: 'top',
      attributes: const <String, String>{'top': '1'},
      ports: <String, Port>{
        'clk': const Port(
          name: 'clk',
          direction: PortDirection.input,
          bits: <BitRef>[NetBit(1)],
        ),
        for (final MapEntry(key: name, value: bits) in inputs.entries)
          name: Port(
            name: name,
            direction: PortDirection.input,
            bits: <BitRef>[for (final b in bits) NetBit(b)],
          ),
        'q': const Port(
          name: 'q',
          direction: PortDirection.output,
          bits: <BitRef>[NetBit(99)],
        ),
      },
      nets: <String, Net>{
        for (final MapEntry(key: name, value: bits) in inputs.entries)
          name: Net(
            name: name,
            bits: <BitRef>[for (final b in bits) NetBit(b)],
            attributes: const <String, String>{},
            offset: offsets[name] ?? 0,
          ),
      },
      cells: cells,
    ),
  },
);

CdcAnalysisResult _analyze(
  NetlistModel design, [
  CdcInputDeclarations declarations = CdcInputDeclarations.none,
]) => const CdcDomainAnalysis()
    .withInputDeclarations(declarations)
    .analyze(design);

Map<String, CdcInputHandling> _handling(CdcAnalysisResult r) =>
    <String, CdcInputHandling>{for (final i in r.inputs) i.name: i.handling};

/// `g[1:0]` on nets 10 and 11, each bit synchronized by two flops (20 -> 30,
/// 21 -> 31), the two synchronized bits combined by an AND into flop `r`
/// (net 40), which drives the output.
NetlistModel _gpioBank() => _design(
  <String, List<int>>{
    'g': <int>[10, 11],
  },
  <String, Cell>{
    's0a': _dff(10, 20),
    's0b': _dff(20, 30),
    's1a': _dff(11, 21),
    's1b': _dff(21, 31),
    'and': _cell(r'$and', <String, List<int>>{
      'A': <int>[30],
      'B': <int>[31],
      'Y': <int>[32],
    }),
    'r': _dff(32, 99),
  },
);

void main() {
  group('inferred from a synchronizer', () {
    test('each bit of a port synchronized bit by bit is its own source: two '
        'protected crossings, no per-bit bus and no reconvergence', () {
      final result = _analyze(_gpioBank());
      expect(_handling(result), <String, CdcInputHandling>{
        'g': CdcInputHandling.inferred,
      });
      expect(result.crossings, hasLength(2));
      for (final c in result.crossings) {
        expect(c.syncKind, CdcSyncKind.twoFlop, reason: '$c');
        expect(c.width, 1);
        expect(c.destClock, 'clk');
      }
      expect(result.crossings.map((c) => c.sourceClock).toSet(), <String>{
        'async:g[0]',
        'async:g[1]',
      });
      expect(result.reconvergences, isEmpty);
      expect(result.domains.map((d) => d.clockName), <String>['clk']);
    });

    test('a synchronous input registered twice through a dedicated pipeline '
        'is inferred, and its crossing is a protected chain', () {
      final result = _analyze(
        _design(
          <String, List<int>>{
            'x': <int>[10],
          },
          <String, Cell>{
            'x_q': _dff(10, 20),
            'x_qq': _dff(20, 30),
            'use': _cell(r'$not', <String, List<int>>{
              'A': <int>[30],
              'Y': <int>[99],
            }),
          },
        ),
      );
      expect(_handling(result)['x'], CdcInputHandling.inferred);
      expect(result.crossings.single.syncKind, CdcSyncKind.twoFlop);
      expect(result.crossings.single.isUnsafe, isFalse);
    });

    // A flop `st <= ~st` of the clock: state for the samplers below.
    Map<String, Cell> state() => <String, Cell>{
      'st_inv': _cell(r'$not', <String, List<int>>{
        'A': <int>[51],
        'Y': <int>[50],
      }),
      'st': _dff(50, 51),
    };

    test('a synchronous input delayed twice and also sampled by a flop in '
        'use is synchronous: no crossing, as in 2.0', () {
      // `x_d1 <= x; x_d2 <= x_d1; r <= x & st;`
      final result = _analyze(
        _design(
          <String, List<int>>{
            'x': <int>[10],
          },
          <String, Cell>{
            ...state(),
            'x_d1': _dff(10, 20),
            'x_d2': _dff(20, 30),
            'and': _cell(r'$and', <String, List<int>>{
              'A': <int>[10],
              'B': <int>[51],
              'Y': <int>[40],
            }),
            'r': _dff(40, 99),
          },
        ),
      );
      expect(_handling(result)['x'], CdcInputHandling.assumed);
      expect(result.crossings, isEmpty);
    });

    test('an input delayed twice that also drives an enable is '
        'synchronous', () {
      // `x_d1 <= x; x_d2 <= x_d1; if (x) acc <= ~acc;`
      final result = _analyze(
        _design(
          <String, List<int>>{
            'x': <int>[10],
          },
          <String, Cell>{
            'x_d1': _dff(10, 20),
            'x_d2': _dff(20, 30),
            'acc_inv': _cell(r'$not', <String, List<int>>{
              'A': <int>[61],
              'Y': <int>[62],
            }),
            'acc_en': _cell(r'$mux', <String, List<int>>{
              'A': <int>[61],
              'B': <int>[62],
              'S': <int>[10],
              'Y': <int>[60],
            }),
            'acc': _dff(60, 61),
          },
        ),
      );
      expect(_handling(result)['x'], CdcInputHandling.assumed);
      expect(result.crossings, isEmpty);
    });

    test('a port with one bit synchronized and another sampled by a flop in '
        'use is synchronous, every bit of it', () {
      // `d0_a <= d[0]; d0_b <= d0_a; r <= d[1] & st;`
      final result = _analyze(
        _design(
          <String, List<int>>{
            'd': <int>[10, 11],
          },
          <String, Cell>{
            ...state(),
            'd0_a': _dff(10, 20),
            'd0_b': _dff(20, 30),
            'and': _cell(r'$and', <String, List<int>>{
              'A': <int>[11],
              'B': <int>[51],
              'Y': <int>[40],
            }),
            'r': _dff(40, 99),
          },
        ),
      );
      expect(_handling(result)['d'], CdcInputHandling.assumed);
      expect(result.crossings, isEmpty);
    });

    test('an input registered once into a flop in use is synchronous, and '
        'one clock domain still says so', () {
      final result = _analyze(
        _design(
          <String, List<int>>{
            'x': <int>[10],
          },
          <String, Cell>{
            'x_q': _dff(10, 20),
            'use': _cell(r'$not', <String, List<int>>{
              'A': <int>[20],
              'Y': <int>[99],
            }),
          },
        ),
      );
      expect(_handling(result)['x'], CdcInputHandling.assumed);
      expect(result.crossings, isEmpty);
      expect(result.diagnostics, <String>[
        'only 1 clock domain(s) found, so no crossings are possible',
      ]);
    });

    test('a clock port and a port that reaches only an asynchronous reset '
        'are not sampled inputs', () {
      final result = _analyze(
        _design(
          <String, List<int>>{
            'rst_n': <int>[5],
            'x': <int>[10],
          },
          <String, Cell>{
            'x_q': _cell(r'$adff', <String, List<int>>{
              'CLK': <int>[1],
              'ARST': <int>[5],
              'D': <int>[10],
              'Q': <int>[99],
            }),
          },
        ),
      );
      expect(result.inputs.map((i) => i.name), <String>['x']);
    });
  });

  group('declared', () {
    NetlistModel bus() => _design(
      <String, List<int>>{
        'd': <int>[10, 11],
      },
      <String, Cell>{
        'r': _cell(r'$dff', <String, List<int>>{
          'CLK': <int>[1],
          'D': <int>[10, 11],
          'Q': <int>[20, 21],
        }),
        'use': _cell(r'$xor', <String, List<int>>{
          'A': <int>[20],
          'B': <int>[21],
          'Y': <int>[99],
        }),
      },
    );

    test('an unsynchronized asynchronous bus is one single-bit crossing per '
        'bit', () {
      final result = _analyze(
        bus(),
        const CdcInputDeclarations(
          asynchronous: <CdcInputPattern>[CdcInputPattern('d')],
        ),
      );
      expect(_handling(result)['d'], CdcInputHandling.declared);
      expect(result.crossings, hasLength(2));
      for (final c in result.crossings) {
        expect(c.syncKind, CdcSyncKind.none);
        expect(c.width, 1);
        expect(c.netName, 'd');
      }
    });

    test('a glob declares every port it matches', () {
      final result = _analyze(
        bus(),
        const CdcInputDeclarations(
          asynchronous: <CdcInputPattern>[CdcInputPattern('*')],
        ),
      );
      expect(_handling(result)['d'], CdcInputHandling.declared);
      expect(const CdcInputPattern('rx_?').matches('rx_a'), isTrue);
      expect(const CdcInputPattern('rx_?').matches('rx_ab'), isFalse);
      expect(const CdcInputPattern('r.x').matches('rax'), isFalse);
    });

    test('every bit given a delay one by one declares the port synchronous; '
        'some bits do not', () {
      final every = _analyze(
        _gpioBank(),
        const CdcInputDeclarations(
          synchronousBits: <String, Set<String>>{
            'g': <String>{'0', '1'},
          },
        ),
      );
      expect(_handling(every)['g'], CdcInputHandling.constraint);
      expect(every.crossings, isEmpty);

      final some = _analyze(
        _gpioBank(),
        const CdcInputDeclarations(
          synchronousBits: <String, Set<String>>{
            'g': <String>{'1'},
          },
        ),
      );
      expect(_handling(some)['g'], CdcInputHandling.inferred);

      // `g[1:0]` has no bit 2: two indexes listed, one of them in range.
      final outOfRange = _analyze(
        _gpioBank(),
        const CdcInputDeclarations(
          synchronousBits: <String, Set<String>>{
            'g': <String>{'1', '2'},
          },
        ),
      );
      expect(_handling(outOfRange)['g'], CdcInputHandling.inferred);
    });

    test("the indexes counted are the port's declared ones", () {
      // The same bank declared `g[2:1]`: bits 1 and 2 are the whole port,
      // bit 0 is not one of its bits.
      NetlistModel bank() {
        final base = _gpioBank().modules['top']!;
        return _design(
          <String, List<int>>{
            'g': <int>[10, 11],
          },
          base.cells,
          offsets: const <String, int>{'g': 1},
        );
      }

      CdcInputHandling declared(Set<String> indexes) => _handling(
        _analyze(
          bank(),
          CdcInputDeclarations(
            synchronousBits: <String, Set<String>>{'g': indexes},
          ),
        ),
      )['g']!;
      expect(declared(<String>{'1', '2'}), CdcInputHandling.constraint);
      expect(declared(<String>{'0', '1'}), CdcInputHandling.inferred);

      const d = CdcInputDeclarations(
        synchronousBits: <String, Set<String>>{
          'din': <String>{'1', '2', '3', '4', '5', '6', '7', '8'},
        },
      );
      expect(d.declaresSynchronous('din', 8), isFalse);
      expect(
        d.declaresSynchronous('din', 8, positionOf: (i) => i - 1),
        isTrue,
      );
    });
  });

  group('the clock resolvers', () {
    CdcDomainQuery query(Object a, Object b) => CdcDomainQuery(
      sourceKey: a,
      destKey: b,
      module: const Module(
        name: 'top',
        attributes: <String, String>{},
        ports: <String, Port>{},
        cells: <String, Cell>{},
        nets: <String, Net>{},
      ),
      netNames: const <int, String>{},
    );

    test('an asynchronous input is asynchronous to a clock and to another '
        'input, and not to itself', () {
      const resolver = LiteralCdcClockResolver();
      const rx = CdcAsyncInputDomain('rx');
      expect(resolver.isAsynchronous(query(rx, 7)), isTrue);
      expect(resolver.isAsynchronous(query(7, rx)), isTrue);
      expect(
        resolver.isAsynchronous(query(rx, const CdcAsyncInputDomain('g', 0))),
        isTrue,
      );
      expect(
        resolver.isAsynchronous(query(rx, const CdcAsyncInputDomain('rx'))),
        isFalse,
      );
      expect(CdcClockResolver.isAsynchronousInput(query(3, 7)), isNull);
      expect(rx.name, 'async:rx');
      expect(const CdcAsyncInputDomain('g', 3).name, 'async:g[3]');
      expect(resolver.domainNameFor(rx, const <int, String>{}), 'async:rx');
    });
  });

  group('set_input_delay in a constraint file', () {
    CdcInputDeclarations read(String xdc) => synchronousInputsFromDelays(
      parseConstraintText(ConstraintFormat.xdc, xdc).ioDelays,
      origin: 'board.xdc',
    );

    test('names, globs, [*], every index and all_inputs', () {
      final d = read(
        'set_input_delay -clock clk 1 [get_ports rx]\n'
        'set_input_delay -clock clk 1 [get_ports {din[*]}]\n'
        'set_input_delay -clock clk 1 [get_ports {sel[0] sel[1]}]\n'
        'set_input_delay -clock clk 1 [get_ports gpio_*]\n',
      );
      expect(d.synchronous.map((p) => p.pattern), <String>[
        'rx',
        'din',
        'gpio_*',
      ]);
      expect(d.synchronousBits, <String, Set<String>>{
        'sel': <String>{'0', '1'},
      });
      expect(d.declaresSynchronous('sel', 2), isTrue);
      expect(d.declaresSynchronous('sel', 3), isFalse);
      expect(d.declaresSynchronous('gpio_a', 1), isTrue);

      expect(
        read(
          'set_input_delay -clock clk 1 [all_inputs]\n',
        ).synchronous.map((p) => p.pattern),
        <String>['*'],
      );
    });

    test('no -clock, an output delay, or pins declare nothing', () {
      final d = read(
        'set_input_delay 1 [get_ports rx]\n'
        'set_output_delay -clock clk 1 [get_ports tx]\n'
        'set_input_delay -clock clk 1 [get_pins u/D]\n',
      );
      expect(d.declaresAny, isFalse);
    });
  });

  group('the project option', () {
    test('a list of names declares them; anything else is a note', () {
      final d = asyncInputsFromOptions(<String, Object?>{
        kCdcAsyncInputsOption: <Object?>['rx', 3, ''],
      });
      expect(d.asynchronous.map((p) => p.pattern), <String>['rx']);
      expect(d.notes, hasLength(2));
      expect(
        asyncInputsFromOptions(const <String, Object?>{}).declaresAny,
        isFalse,
      );
    });
  });

  group('the summary sentence', () {
    test('counts, reasons and grammar', () {
      expect(
        CdcEngine.inputSummarySentence(const <CdcInputPort>[
          CdcInputPort('en', CdcInputHandling.declared),
          CdcInputPort('rx', CdcInputHandling.inferred),
          CdcInputPort('din', CdcInputHandling.constraint),
          CdcInputPort('rst', CdcInputHandling.assumed),
        ]),
        'Top-level inputs: 2 asynchronous (`en`, declared; `rx`, inferred '
        'from a synchronizer), 2 treated as synchronous to the flops that '
        'sample them (1 by set_input_delay). Declare an asynchronous input '
        'with the cdc asyncInputs option or --cdc-async-input.',
      );
      expect(
        CdcEngine.inputSummarySentence(const <CdcInputPort>[
          CdcInputPort('rst', CdcInputHandling.assumed),
        ]),
        startsWith(
          'Top-level inputs: 0 asynchronous, 1 treated as synchronous to the '
          'flops that sample it. ',
        ),
      );
      final many = <CdcInputPort>[
        for (var i = 0; i < 12; i++)
          CdcInputPort('p$i', CdcInputHandling.declared),
      ];
      expect(
        CdcEngine.inputSummarySentence(many),
        contains('`p9` and 2 more, declared'),
      );
    });
  });
}
