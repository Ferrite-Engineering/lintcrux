// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/constraints/constraint_design.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';

// The design objects an SDC or XDC query is judged against, and the loop
// finder. The netlist below is the shape Yosys 0.70 writes for this RTL after
// `read_verilog; hierarchy -check -top top; proc; write_json` (captured by
// hand from a real run, src attributes shortened):
//
//   module sub(input clk, input [1:0] d, output reg [1:0] q);
//     always @(posedge clk) q <= d;
//   endmodule
//   module top(input clk, input en, input [1:0] din, output [1:0] dout,
//              output y);
//     wire a, b;
//     assign a = en & b;   // line 7
//     assign b = ~a;       // line 8
//     assign y = b;
//     sub u_sub(.clk(clk), .d(din), .q(dout));
//     BUFGMUX u_mux(.I0(clk), .I1(en), .S(en), .O());  // a black box
//   endmodule
//
// The BUFGMUX instance is added by hand as Yosys keeps a cell of a type no
// module defines (`hierarchy` without `-check`).

Map<String, Object?> _netlist() => {
  'modules': {
    'sub': {
      'ports': {
        'clk': {
          'direction': 'input',
          'bits': [2],
        },
        'd': {
          'direction': 'input',
          'bits': [3, 4],
        },
        'q': {
          'direction': 'output',
          'bits': [5, 6],
        },
      },
      'cells': {
        r'$procdff$4': {
          'hide_name': 1,
          'type': r'$dff',
          'port_directions': {'CLK': 'input', 'D': 'input', 'Q': 'output'},
          'connections': {
            'CLK': [2],
            'D': [3, 4],
            'Q': [5, 6],
          },
        },
      },
      'netnames': {
        r'$0\q[1:0]': {
          'hide_name': 1,
          'bits': [3, 4],
        },
        'clk': {
          'hide_name': 0,
          'bits': [2],
        },
        'd': {
          'hide_name': 0,
          'bits': [3, 4],
        },
        'q': {
          'hide_name': 0,
          'bits': [5, 6],
        },
      },
    },
    'top': {
      'attributes': {'top': '00000000000000000000000000000001'},
      'ports': {
        'clk': {
          'direction': 'input',
          'bits': [2],
        },
        'en': {
          'direction': 'input',
          'bits': [3],
        },
        'din': {
          'direction': 'input',
          'bits': [4, 5],
        },
        'dout': {
          'direction': 'output',
          'bits': [6, 7],
        },
        'y': {
          'direction': 'output',
          'bits': [8],
        },
      },
      'cells': {
        r'$and$top.v:7$2': {
          'hide_name': 1,
          'type': r'$and',
          'attributes': {'src': 'top.v:7.14-7.20'},
          'port_directions': {'A': 'input', 'B': 'input', 'Y': 'output'},
          'connections': {
            'A': [3],
            'B': [8],
            'Y': [9],
          },
        },
        r'$not$top.v:8$3': {
          'hide_name': 1,
          'type': r'$not',
          'attributes': {'src': 'top.v:8.14-8.16'},
          'port_directions': {'A': 'input', 'Y': 'output'},
          'connections': {
            'A': [9],
            'Y': [8],
          },
        },
        'u_sub': {
          'hide_name': 0,
          'type': 'sub',
          'port_directions': {'clk': 'input', 'd': 'input', 'q': 'output'},
          'connections': {
            'clk': [2],
            'd': [4, 5],
            'q': [6, 7],
          },
        },
        'u_mux': {
          'hide_name': 0,
          'type': 'BUFGMUX',
          'connections': {
            'I0': [2],
            'I1': [3],
            'S': [3],
            'O': [10],
          },
        },
      },
      'netnames': {
        r'$and$top.v:7$2_Y': {
          'hide_name': 1,
          'bits': [9],
        },
        'a': {
          'hide_name': 0,
          'bits': [9],
          'attributes': {'src': 'top.v:6.8-6.9'},
        },
        'b': {
          'hide_name': 0,
          'bits': [8],
          'attributes': {'src': 'top.v:6.11-6.12'},
        },
        'clk': {
          'hide_name': 0,
          'bits': [2],
        },
        'din': {
          'hide_name': 0,
          'bits': [4, 5],
        },
        'dout': {
          'hide_name': 0,
          'bits': [6, 7],
        },
        'en': {
          'hide_name': 0,
          'bits': [3],
        },
        'y': {
          'hide_name': 0,
          'bits': [8],
        },
      },
    },
  },
};

const _ports = <ElaboratedPort>[
  ElaboratedPort(name: 'clk', direction: 'input', width: 1),
  ElaboratedPort(name: 'en', direction: 'input', width: 1),
  ElaboratedPort(name: 'din', direction: 'input', width: 2),
  ElaboratedPort(name: 'dout', direction: 'output', width: 2),
  ElaboratedPort(name: 'y', direction: 'output', width: 1),
];

bool _m(
  String pattern,
  String name, {
  bool hier = false,
  bool regexp = false,
  bool nocase = false,
}) => matchObjectName(
  pattern,
  name,
  hierarchical: hier,
  regexp: regexp,
  nocase: nocase,
);

ObjectQuery _query(
  ConstraintObjectKind kind,
  List<String> patterns, {
  bool hier = false,
  String? filter,
  String scope = '',
  ObjectList? of,
}) => ObjectQuery(
  command: 'get_${kind.name}s',
  kind: kind,
  line: 1,
  column: 1,
  patterns: patterns,
  hierarchical: hier,
  filter: filter,
  scope: scope,
  ofObjects: of,
);

void main() {
  late ConstraintDesign design;
  setUp(
    () => design = ConstraintDesign.fromNetlist(_netlist(), 'top', _ports)!,
  );

  group('object names', () {
    test('cells: instances, black boxes and registers, by Vivado names', () {
      expect(design.cells, {
        'u_sub',
        'u_mux',
        // q is driven by a $dff: its bits become q_reg[0] and q_reg[1].
        'u_sub/q_reg[0]',
        'u_sub/q_reg[1]',
      });
      expect(design.complete, isTrue);
    });

    test('nets: named nets at every level, each vector bit on its own', () {
      expect(
        design.nets,
        containsAll(<String>[
          'a',
          'b',
          'y',
          'din',
          'din[0]',
          'din[1]',
          'u_sub/q',
          'u_sub/q[1]',
          'u_sub/clk',
        ]),
      );
      // Yosys's own names are not the design's.
      expect(design.nets.where((n) => n.contains(r'$')), isEmpty);
    });

    test("pins: module ports of an instance, a black box's connections, "
        'and every common flip-flop pin of a register', () {
      expect(
        design.pins,
        containsAll(<String>[
          'u_sub/clk',
          'u_sub/d',
          'u_sub/d[0]',
          'u_mux/I0',
          'u_mux/O',
          'u_sub/q_reg[0]/C',
          'u_sub/q_reg[1]/D',
        ]),
      );
      expect(design.pins, isNot(contains('u_sub/q_reg[0]/X')));
    });

    test('ports: each port and each bit, with its Vivado direction', () {
      expect(design.portNames['din[1]'], 'IN');
      expect(design.portNames['dout'], 'OUT');
      expect(design.portNames.containsKey('din[2]'), isFalse);
    });

    test('a design past the bound is not judged by name at all', () {
      final small = ConstraintDesign.fromNetlist(
        _netlist(),
        'top',
        _ports,
        limit: 5,
      )!;
      expect(small.complete, isFalse);
      expect(
        judgeDesignQuery(_query(ConstraintObjectKind.net, ['nope']), small),
        isA<NotJudged>(),
      );
    });

    test('an unknown top falls back to the module Yosys marked top; a '
        'document with no module gives no design', () {
      expect(
        ConstraintDesign.fromNetlist(_netlist(), 'other', _ports),
        isNotNull,
      );
      expect(
        ConstraintDesign.fromNetlist(
          {'modules': <String, Object?>{}},
          'x',
          _ports,
        ),
        isNull,
      );
    });
  });

  group('name matching', () {
    test('a literal matches itself only, brackets literal', () {
      expect(_m('led[0]', 'led[0]'), isTrue);
      expect(_m('led[0]', 'led0'), isFalse);
      expect(_m('led', 'led[0]'), isFalse);
    });

    test('without -hierarchical, * and ? stop at the hierarchy separator', () {
      expect(_m('*', 'u_sub'), isTrue);
      expect(_m('*', 'u_sub/q_reg[0]'), isFalse);
      expect(_m('u_sub/*', 'u_sub/q_reg[0]'), isTrue);
      expect(_m('u_su?', 'u_sub'), isTrue);
      expect(_m('u_su?', 'u_su/'), isFalse);
    });

    test('with -hierarchical, a name matches at any level', () {
      expect(_m('q_reg[0]', 'u_sub/q_reg[0]', hier: true), isTrue);
      expect(_m('*q_reg*', 'u_sub/q_reg[0]', hier: true), isTrue);
      expect(_m('sub/q_reg[0]', 'u_sub/q_reg[0]', hier: true), isFalse);
    });

    test('-regexp and -nocase', () {
      expect(_m(r'q_reg\[\d\]', 'q_reg[1]', regexp: true), isTrue);
      expect(_m('Q_REG*', 'q_reg[1]', nocase: true), isTrue);
      expect(_m('Q_REG*', 'q_reg[1]'), isFalse);
    });

    test('a backslash makes the next character literal', () {
      expect(_m(r'led\[1\]', 'led[1]'), isTrue);
      expect(_m(r'a\*', 'a*'), isTrue);
      expect(_m(r'a\*', 'ab'), isFalse);
    });
  });

  group('judging a net, cell or pin query', () {
    List<String> unmatched(ObjectQuery q) =>
        (judgeDesignQuery(q, design) as Judged).unmatched;

    test('a name that is there, and one that is not', () {
      expect(
        unmatched(_query(ConstraintObjectKind.net, ['a', 'missing'])),
        ['missing'],
      );
      expect(
        unmatched(_query(ConstraintObjectKind.cell, ['q_reg[0]'])),
        ['q_reg[0]'],
        reason: 'without -hierarchical, a cell inside u_sub is not at the top',
      );
      expect(
        unmatched(_query(ConstraintObjectKind.cell, ['q_reg[0]'], hier: true)),
        isEmpty,
      );
      expect(
        unmatched(_query(ConstraintObjectKind.pin, ['u_mux/S', 'u_mux/CE'])),
        ['u_mux/CE'],
      );
    });

    test('names a synthesis tool adds are accepted', () {
      expect(
        unmatched(
          _query(ConstraintObjectKind.cell, [
            'clk_IBUF_BUFG_inst',
            'u_sub/q_reg[0]_rep',
            'u_sub/q_reg[0]_i_1',
          ]),
        ),
        isEmpty,
      );
      expect(
        unmatched(_query(ConstraintObjectKind.net, ['clk_IBUF'])),
        isEmpty,
      );
    });

    test('current_instance scopes the names', () {
      expect(
        unmatched(
          _query(ConstraintObjectKind.cell, ['q_reg[1]'], scope: 'u_sub'),
        ),
        isEmpty,
      );
      expect(
        unmatched(_query(ConstraintObjectKind.cell, ['u_mux'], scope: 'u_sub')),
        ['u_mux'],
      );
    });

    test('-filter on NAME is judged; other properties are not', () {
      expect(
        unmatched(
          _query(ConstraintObjectKind.cell, [], filter: 'NAME =~ *mux*'),
        ),
        isEmpty,
      );
      expect(
        unmatched(
          _query(ConstraintObjectKind.cell, [], filter: 'NAME == nothing'),
        ),
        ['*'],
      );
      expect(
        judgeDesignQuery(
          _query(ConstraintObjectKind.cell, [], filter: 'IS_SEQUENTIAL'),
          design,
        ),
        isA<NotJudged>(),
      );
      expect(
        judgeDesignQuery(
          _query(ConstraintObjectKind.cell, [], filter: 'REF_NAME == FDRE'),
          design,
        ),
        isA<NotJudged>(),
      );
    });

    test('-of_objects is not judged by name', () {
      expect(
        judgeDesignQuery(
          _query(
            ConstraintObjectKind.pin,
            ['*'],
            of: const ObjectList(),
          ),
          design,
        ),
        isA<NotJudged>(),
      );
    });

    test('a regular expression that does not compile is not judged', () {
      const q = ObjectQuery(
        command: 'get_nets',
        kind: ConstraintObjectKind.net,
        line: 1,
        column: 1,
        patterns: ['a(('],
        regexp: true,
      );
      expect(judgeDesignQuery(q, design), isA<NotJudged>());
    });
  });

  group('filters', () {
    test('comparisons, && || ! and parentheses', () {
      final f = ObjectFilter.parse(
        '!(NAME =~ clk*) && (DIRECTION == in || DIRECTION == "INOUT")',
        const {'NAME', 'DIRECTION'},
      )!;
      expect(f.accepts({'NAME': 'din', 'DIRECTION': 'IN'}), isTrue);
      expect(f.accepts({'NAME': 'clk', 'DIRECTION': 'IN'}), isFalse);
      expect(f.accepts({'NAME': 'dout', 'DIRECTION': 'OUT'}), isFalse);
    });

    test('anything else does not parse', () {
      expect(ObjectFilter.parse('NAME ==', const {'NAME'}), isNull);
      expect(ObjectFilter.parse('(NAME == a', const {'NAME'}), isNull);
      expect(ObjectFilter.parse('IS_PRIMITIVE', const {'NAME'}), isNull);
    });
  });

  group('combinational loops', () {
    test('the loop through a and b is found, named and located', () {
      final loop = findCombinationalLoops(_netlist()).single;
      expect(loop.module, 'top');
      // b and y are one net (bit 8); a is bit 9.
      expect(loop.nets, ['a', 'b', 'y']);
      expect(loop.cellTypes, [r'$and', r'$not']);
      expect(loop.span!.file, 'top.v');
      expect(loop.span!.line, 7);
    });

    test('a register in the path is not a loop', () {
      // sub's q feeds back to d through a $dff only.
      final doc = _netlist();
      (doc['modules']! as Map<String, Object?>).remove('top');
      expect(findCombinationalLoops(doc), isEmpty);
    });

    Map<String, Object?> oneCell(
      String type,
      Map<String, List<int>> inputs,
      List<int> y,
    ) => {
      'modules': {
        'm': {
          'cells': {
            r'$c': {
              'type': type,
              'port_directions': {
                for (final p in inputs.keys) p: 'input',
                'Y': 'output',
              },
              'connections': {...inputs, 'Y': y},
            },
          },
          'netnames': {
            'w': {
              'bits': <int>{...y, for (final v in inputs.values) ...v}.toList(),
            },
          },
        },
      },
    };

    test('a bitwise cell joins bit to bit, so a shifted feedback is no '
        'loop', () {
      // y[1] = ~y[0], y[0] = ~x: bit 11 feeds bit 12 only.
      expect(
        findCombinationalLoops(
          oneCell(
            r'$not',
            {
              'A': [10, 11],
            },
            [11, 12],
          ),
        ),
        isEmpty,
      );
      // A bit that feeds itself is a loop.
      expect(
        findCombinationalLoops(
          oneCell(
            r'$not',
            {
              'A': [10, 11],
            },
            [12, 11],
          ),
        ),
        hasLength(1),
      );
    });

    test('an adder joins each bit to it and the bits above', () {
      // s[1] depends on a[0], a[1]; a[1] wired to s[0] makes no loop...
      expect(
        findCombinationalLoops(
          oneCell(
            r'$add',
            {
              'A': [20, 21],
              'B': [30, 31],
            },
            [21, 22],
          ),
        ),
        isEmpty,
      );
      // ...but s[1] wired back to a[0] does.
      expect(
        findCombinationalLoops(
          oneCell(
            r'$add',
            {
              'A': [22, 21],
              'B': [30, 31],
            },
            [21, 22],
          ),
        ),
        hasLength(1),
      );
    });

    test('a multiplexer select joins every output bit', () {
      expect(
        findCombinationalLoops(
          oneCell(
            r'$mux',
            {
              'A': [40, 41],
              'B': [42, 43],
              'S': [45],
            },
            [44, 45],
          ),
        ),
        hasLength(1),
      );
    });

    test('a cell of a type LintCrux does not know breaks the path', () {
      expect(
        findCombinationalLoops(
          oneCell(
            r'$memrd',
            {
              'ADDR': [50],
            },
            [50],
          ),
        ),
        isEmpty,
      );
    });
  });
}
