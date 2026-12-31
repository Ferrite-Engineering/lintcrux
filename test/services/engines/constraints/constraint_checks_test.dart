// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/constraints/constraint_checks.dart';
import 'package:lintcrux/services/engines/constraints/constraint_design.dart';
import 'package:lintcrux/services/engines/constraints/constraint_parsers.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';

// The six checks over hand-built ports and hand-written constraint text.

const _clk = ElaboratedPort(name: 'clk', direction: 'input', width: 1);
const _btn = ElaboratedPort(name: 'btn', direction: 'input', width: 1);
// [3:0]
const _led = ElaboratedPort(name: 'led', direction: 'output', width: 4);

ParsedConstraintFile _file(
  String text, {
  String path = '/p/pins.pcf',
  ConstraintFormat format = ConstraintFormat.pcf,
}) => ParsedConstraintFile(
  path: path,
  format: format,
  result: parseConstraintText(format, text),
);

List<ConstraintFinding> _check(
  List<ElaboratedPort> ports,
  List<ParsedConstraintFile> files,
) => checkConstraints(ports: ports, files: files, topModule: 'top');

List<String> _rules(List<ConstraintFinding> findings) => [
  for (final f in findings) '${f.ruleId}@${f.line}',
];

const _allPlaced =
    'set_io clk 1\nset_io btn 2\n'
    'set_io led[0] 3\nset_io led[1] 4\nset_io led[2] 5\nset_io led[3] 6\n';

void main() {
  test('a complete, consistent file has no finding', () {
    expect(_check([_clk, _btn, _led], [_file(_allPlaced)]), isEmpty);
  });

  group('constraints/unknown-port', () {
    test('a name top does not have is an error on its line and column', () {
      final f = _check(
        [_clk, _btn, _led],
        [
          _file('${_allPlaced}set_io  rst 9\n'),
        ],
      ).single;
      expect(f.ruleId, ConstraintRuleIds.unknownPort);
      expect(f.severity, Severity.error);
      expect(f.line, 7);
      expect(f.column, 9);
      expect(f.message, contains('`rst`'));
      expect(f.message, isNot(contains('Did you mean')));
    });

    test('one close name is suggested, case-insensitively', () {
      final f = _check(
        [_clk, _btn, _led],
        [
          _file('${_allPlaced}set_io CLL 9\n'),
        ],
      ).single;
      expect(f.message, contains('Did you mean `clk`?'));
    });

    test('two equally close names suggest nothing', () {
      const a = ElaboratedPort(name: 'bta', direction: 'input', width: 1);
      const b = ElaboratedPort(name: 'btb', direction: 'input', width: 1);
      final findings = _check(
        [a, b],
        [
          _file('set_io bt 1\nset_io bta 2\nset_io btb 3\n'),
        ],
      );
      expect(findings.single.message, isNot(contains('Did you mean')));
    });

    test('a name more than two edits away suggests nothing', () {
      final f = _check(
        [_clk, _btn, _led],
        [
          _file('${_allPlaced}set_io button 9\n'),
        ],
      ).single;
      expect(f.message, isNot(contains('Did you mean')));
    });

    test('a bus named without a bit is unknown, and says so', () {
      final f = _check(
        [_clk, _btn, _led],
        [
          _file('set_io clk 1\nset_io btn 2\nset_io led 3\n'),
        ],
      );
      final unknown = f.where((x) => x.ruleId == ConstraintRuleIds.unknownPort);
      expect(unknown.single.message, contains('4-bit bus'));
      expect(unknown.single.message, contains('led[3]'));
    });

    test('a name that only mentions a port (IOBUF) is still checked', () {
      final f = _check(
        [_clk],
        [
          _file(
            'LOCATE COMP "clk" SITE "A1";\nIOBUF PORT "clx" IO_TYPE=LVCMOS33;',
            path: '/p/pins.lpf',
            format: ConstraintFormat.lpf,
          ),
        ],
      );
      expect(_rules(f), ['unknown-port@2']);
    });
  });

  group('constraints/bit-out-of-range', () {
    ElaboratedPort bus({int offset = 0, bool upto = false, int width = 8}) =>
        ElaboratedPort(
          name: 'd',
          direction: 'output',
          width: width,
          offset: offset,
          upto: upto,
        );

    List<String> inRange(ElaboratedPort port, List<int> bits) {
      final text = [for (final b in bits) 'set_io d[$b] ${100 + b}'].join('\n');
      return [
        for (final f in _check([port], [_file(text)]))
          if (f.ruleId == ConstraintRuleIds.bitOutOfRange)
            f.message.split('`')[1],
      ];
    }

    test('[7:0]: 7 and 0 exist, 8 and -1 do not', () {
      expect(inRange(bus(), [0, 7]), isEmpty);
      expect(inRange(bus(), [8]), ['d[8]']);
    });

    test('[0:7] resolves the same indexes as [7:0]', () {
      expect(inRange(bus(upto: true), [0, 7]), isEmpty);
      expect(inRange(bus(upto: true), [8]), ['d[8]']);
    });

    test('[8:1]: 1 to 8 exist, 0 and 9 do not', () {
      expect(inRange(bus(offset: 1), [1, 8]), isEmpty);
      expect(inRange(bus(offset: 1), [0, 9]), ['d[0]', 'd[9]']);
    });

    test('the message states the declared range as the RTL wrote it', () {
      String say(ElaboratedPort port) => _check(
        [port],
        [_file('set_io d[20] 1')],
      ).firstWhere((f) => f.ruleId == ConstraintRuleIds.bitOutOfRange).message;
      expect(say(bus()), contains('[7:0]'));
      expect(say(bus(upto: true)), contains('[0:7]'));
      expect(say(bus(offset: 1)), contains('[8:1]'));
    });

    test('a scalar accepts [0], as nextpnr does, and rejects other bits', () {
      final ok = _check([_clk], [_file('set_io clk[0] 1')]);
      expect(ok, isEmpty);
      final bad = _check(
        [_clk],
        [
          _file('set_io clk[1] 1'),
        ],
      ).singleWhere((f) => f.ruleId == ConstraintRuleIds.bitOutOfRange);
      expect(bad.message, contains('single bit'));
    });
  });

  group('constraints/unconstrained-port', () {
    test('a port with no line is a warning on its declaration', () {
      const span = ElaboratedPort(
        name: 'btn',
        direction: 'input',
        width: 1,
        declaration: CdcSourceSpan(file: '/p/top.v', line: 5, column: 18),
      );
      final f = _check(
        [_clk, span, _led],
        [
          _file(
            'set_io clk 1\nset_io led[0] 3\nset_io led[1] 4\n'
            'set_io led[2] 5\nset_io led[3] 6\n',
          ),
        ],
      ).single;
      expect(f.ruleId, ConstraintRuleIds.unconstrainedPort);
      expect(f.severity, Severity.warning);
      expect(f.declaration?.file, '/p/top.v');
      expect(f.declaration?.line, 5);
      expect(f.message, contains('`btn`'));
    });

    test('a bus lists the bits that have no pin, once per port', () {
      final findings = _check(
        [_led],
        [
          _file('set_io led[3] 1\nset_io led[0] 2\n'),
        ],
      );
      final f = findings.single;
      expect(f.ruleId, ConstraintRuleIds.unconstrainedPort);
      expect(f.message, contains('2, 1'));
      expect(f.message, contains('`led`'));
    });

    test('a bus with no bit placed names the port and its width', () {
      final f = _check([_led], [_file('# nothing\n')]).single;
      expect(f.message, contains('(4 bits)'));
    });

    test('a long list is cut and counted', () {
      const wide = ElaboratedPort(name: 'w', direction: 'input', width: 40);
      final f = _check([wide], [_file('set_io w[0] 1')]).single;
      expect(f.message, contains('and 23 more'));
    });

    test('with no declaration it sits on the first constraint file', () {
      final f = _check([_clk], [_file('# empty')]).single;
      expect(f.declaration, isNull);
      expect(f.file, '/p/pins.pcf');
      expect(f.line, 1);
    });

    test('lines that only name a port (IOBUF) do not place it', () {
      final f = _check(
        [_clk],
        [
          _file(
            'IOBUF PORT "clk" IO_TYPE=LVCMOS33;',
            path: '/p/pins.lpf',
            format: ConstraintFormat.lpf,
          ),
        ],
      );
      expect(f.map((x) => x.ruleId), [ConstraintRuleIds.unconstrainedPort]);
    });

    test('each format is judged on its own files', () {
      final findings = _check(
        [_clk],
        [
          _file('set_io clk 1'),
          _file(
            'IO_PORT "clk" IO_TYPE=LVCMOS33;',
            path: '/p/pins.cst',
            format: ConstraintFormat.cst,
          ),
        ],
      );
      expect(findings, hasLength(1));
      expect(findings.single.file, '/p/pins.cst');
    });
  });

  group('constraints/pin-reused', () {
    test('every later port on the same pin is an error, the first is not', () {
      final f = _check(
        [_clk, _btn, _led],
        [
          _file(
            'set_io clk 1\nset_io btn 1\nset_io led[0] 1\nset_io led[1] 4\n'
            'set_io led[2] 5\nset_io led[3] 6\n',
          ),
        ],
      );
      expect(_rules(f), ['pin-reused@2', 'pin-reused@3']);
      expect(f.first.message, contains('`clk`'));
      expect(f.first.message, contains('line 1 of pins.pcf'));
    });

    test('the same port twice on the same pin is not a reuse', () {
      final f = _check([_clk], [_file('set_io clk 1\nset_io clk 1\n')]);
      expect(f, isEmpty);
    });

    test('pins of different formats are different pins', () {
      final f = _check(
        [_clk],
        [
          _file('set_io clk 1'),
          _file(
            'IO_LOC "clk" 1;',
            path: '/p/pins.cst',
            format: ConstraintFormat.cst,
          ),
        ],
      );
      expect(f, isEmpty);
    });
  });

  group('constraints/port-reassigned', () {
    test('the same bit on two pins is a warning on the later line', () {
      final f = _check([_clk], [_file('set_io clk 1\nset_io clk 2\n')]).single;
      expect(f.ruleId, ConstraintRuleIds.portReassigned);
      expect(f.severity, Severity.warning);
      expect(f.line, 2);
      expect(f.message, contains('`1`'));
      expect(f.message, contains('`2`'));
    });

    test('different bits of a bus on different pins are not reassigned', () {
      final f = _check(
        [_led],
        [
          _file(
            'set_io led[0] 1\nset_io led[1] 2\nset_io led[2] 3\n'
            'set_io led[3] 4\n',
          ),
        ],
      );
      expect(f, isEmpty);
    });

    test('across two files of one format the later line is reported', () {
      final f = _check(
        [_clk],
        [
          _file('set_io clk 1', path: '/p/a.pcf'),
          _file('set_io clk 2', path: '/p/b.pcf'),
        ],
      ).single;
      expect(f.file, '/p/b.pcf');
      expect(f.message, contains('a.pcf'));
    });
  });

  group('constraints/unparsed-line', () {
    test('an unrecognised line is a note on its line, never dropped', () {
      final f = _check(
        [_clk],
        [_file('set_io clk 1\nfrobnicate clk\n')],
      ).single;
      expect(f.ruleId, ConstraintRuleIds.unparsedLine);
      expect(f.severity, Severity.note);
      expect(f.line, 2);
      expect(f.message, contains('frobnicate clk'));
    });
  });

  // SDC and XDC. The design is written out by hand; every expectation is
  // read off the constraint text against it.
  group('SDC and XDC', () {
    final design = ConstraintDesign(
      ports: const [_clk, _btn, _led],
      cells: const {
        'u_core',
        'u_core/sync_reg[0]',
        'u_core/sync_reg[1]',
        'u_mux',
      },
      nets: const {'a', 'u_core/data', 'u_core/data[0]', 'u_core/data[1]'},
      pins: const {'u_mux/I0', 'u_mux/O', 'u_core/sync_reg[0]/C'},
    );

    ParsedConstraintFile sdc(String text, {String path = '/p/t.sdc'}) =>
        _file(text, path: path, format: ConstraintFormat.sdc);
    ParsedConstraintFile xdc(String text, {String path = '/p/t.xdc'}) =>
        _file(text, path: path, format: ConstraintFormat.xdc);

    List<ConstraintFinding> check(
      List<ParsedConstraintFile> files, {
      ConstraintDesign? withDesign,
      List<CombinationalLoop> loops = const [],
      Set<String> derivedClocks = const {},
    }) => checkConstraints(
      ports: const [_clk, _btn, _led],
      files: files,
      topModule: 'top',
      design: withDesign ?? design,
      loops: loops,
      derivedClocks: derivedClocks,
    );

    // Every port given a delay or a clock, so only the finding under test
    // comes back.
    const covered =
        'create_clock -period 10 [get_ports clk]\n'
        'set_input_delay -clock clk 1 [get_ports btn]\n'
        'set_output_delay -clock clk 1 [get_ports led*]\n';

    group('constraints/object-not-found', () {
      test('a net, a cell and a pin that are not there, each on its line', () {
        final f = check([
          sdc(
            '${covered}set_false_path -to [get_nets nope]\n'
            'set_false_path -to [get_cells -hier sync_reg[2]]\n'
            'set_false_path -from [get_pins u_mux/I1]\n',
          ),
        ]);
        expect(_rules(f), [
          'object-not-found@4',
          'object-not-found@5',
          'object-not-found@6',
        ]);
        expect(f[0].column, 21);
        expect(f[0].severity, Severity.warning);
        expect(f[0].message, contains('No net'));
        expect(f[0].message, contains('`nope` (`get_nets`)'));
        expect(f[1].message, contains('No cell'));
        expect(f[2].message, contains('No pin'));
        expect(f[2].object, 'u_mux/I1');
      });

      test('objects that are there give nothing', () {
        final f = check([
          sdc(
            '${covered}set_false_path -to [get_nets {a u_core/data[1]}]\n'
            'set_false_path -to [get_cells -hierarchical sync_reg*]\n'
            'set_false_path -to [get_cells u_core/*]\n'
            'set_false_path -from [get_pins u_mux/*]\n',
          ),
        ]);
        expect(f, isEmpty);
      });

      test('a cell inside a module, asked for at the top without '
          '-hierarchical, is not found', () {
        final f = check([
          sdc('${covered}set_false_path -to [get_cells sync_reg[0]]\n'),
        ]);
        expect(_rules(f), ['object-not-found@4']);
      });

      test('-quiet means the author accepts no match', () {
        final f = check([
          sdc('${covered}set_false_path -to [get_nets -quiet nope]\n'),
        ]);
        expect(f, isEmpty);
      });

      test('a bare name is looked up as any object', () {
        final f = check([
          sdc(
            '${covered}set_false_path -from clk -to u_core/data\n'
            'set_false_path -from bogus\n',
          ),
        ]);
        expect(_rules(f), ['object-not-found@5']);
        expect(f.single.message, contains('No port, pin, net, cell or clock'));
      });

      test('with no design, nets, cells and pins are not judged', () {
        final f = checkConstraints(
          ports: const [_clk, _btn, _led],
          files: [sdc('${covered}set_false_path -to [get_nets nope]\n')],
          topModule: 'top',
        );
        expect(f, isEmpty);
      });

      test('a design too large to collect is not judged', () {
        final f = check(
          [sdc('${covered}set_false_path -to [get_nets nope]\n')],
          withDesign: ConstraintDesign(
            ports: const [_clk, _btn, _led],
            cells: const {},
            nets: const {},
            pins: const {},
            complete: false,
          ),
        );
        expect(f, isEmpty);
      });
    });

    group('ports in SDC and XDC', () {
      test('a literal port that is not there is unknown-port, with a '
          'suggestion', () {
        final f = check([
          sdc('${covered}set_false_path -from [get_ports btm]\n'),
        ]);
        expect(_rules(f), ['unknown-port@4']);
        expect(f.single.severity, Severity.error);
        expect(f.single.message, contains('Did you mean `btn`?'));
        expect(f.single.port, 'btm');
      });

      test('a bit out of range, and a whole bus named by its base', () {
        final f = check([
          sdc(
            '${covered}set_false_path -to [get_ports led[4]]\n'
            'set_false_path -to [get_ports led]\n',
          ),
        ]);
        expect(_rules(f), ['bit-out-of-range@4']);
      });

      test('a wildcard or a filter that matches no port', () {
        final f = check([
          sdc(
            '${covered}set_false_path -to [get_ports sw*]\n'
            'set_false_path -to [get_ports -filter {DIRECTION == INOUT}]\n'
            'set_false_path -to [get_ports -filter {DIRECTION == OUT} led*]\n',
          ),
        ]);
        expect(_rules(f), ['object-not-found@4', 'object-not-found@5']);
        expect(f[0].message, contains('No port'));
      });

      test('a -nocase name matches the port spelled another way', () {
        // UG835: -nocase makes the match case-insensitive. CLK is clk, BTN
        // is btn (so btn has its input delay), and SW is no port at all.
        final f = check([
          sdc(
            'create_clock -period 10 [get_ports -nocase CLK]\n'
            'set_input_delay -clock clk 1 [get_ports -nocase BTN]\n'
            'set_output_delay -clock clk 1 [get_ports led*]\n'
            'set_false_path -to [get_ports -nocase SW]\n',
          ),
        ]);
        expect(_rules(f), ['object-not-found@4']);
        expect(f.single.message, contains('No port'));
      });
    });

    group('XDC PACKAGE_PIN joins the pin checks', () {
      test('unknown-port once, pin-reused, unconstrained-port', () {
        final f = check([
          xdc(
            'set_property PACKAGE_PIN E3 [get_ports clk]\n'
            'set_property PACKAGE_PIN E3 [get_ports btn]\n'
            'set_property PACKAGE_PIN F1 [get_ports rst]\n',
          ),
        ]);
        // rst: unknown-port from the placement, not again from the query.
        expect(_rules(f), [
          'pin-reused@2',
          'unknown-port@3',
          'unconstrained-port@1',
          'missing-io-delay@1',
        ]);
        expect(f[2].message, contains('`led`'));
      });

      test('every port placed: no pin finding', () {
        final f = check([
          xdc(
            'set_property PACKAGE_PIN E3 [get_ports clk]\n'
            'set_property PACKAGE_PIN E4 [get_ports btn]\n'
            'set_property -dict {PACKAGE_PIN A1} [get_ports {led[0]}]\n'
            'set_property -dict {PACKAGE_PIN A2} [get_ports {led[1]}]\n'
            'set_property PACKAGE_PIN A3 [get_ports led[2]]\n'
            'set_property PACKAGE_PIN A4 [get_ports {led[3]}]\n'
            '$covered',
          ),
        ]);
        expect(f, isEmpty);
      });

      test('a -nocase name places the port it matches ignoring case', () {
        final f = check([
          xdc(
            'set_property PACKAGE_PIN E3 [get_ports -nocase CLK]\n'
            'set_property PACKAGE_PIN E4 [get_ports btn]\n'
            'set_property PACKAGE_PIN A1 [get_ports -nocase {LED[0]}]\n'
            'set_property PACKAGE_PIN A2 [get_ports {led[1]}]\n'
            'set_property PACKAGE_PIN A3 [get_ports {led[2]}]\n'
            'set_property PACKAGE_PIN A4 [get_ports {led[3]}]\n'
            '$covered',
          ),
        ]);
        expect(f, isEmpty);
      });

      test('a -nocase name no port has is still unknown, once', () {
        final f = check([
          xdc(
            'set_property PACKAGE_PIN E3 [get_ports clk]\n'
            'set_property PACKAGE_PIN E4 [get_ports btn]\n'
            'set_property PACKAGE_PIN A1 [get_ports {led[0]}]\n'
            'set_property PACKAGE_PIN A2 [get_ports {led[1]}]\n'
            'set_property PACKAGE_PIN A3 [get_ports {led[2]}]\n'
            'set_property PACKAGE_PIN A4 [get_ports {led[3]}]\n'
            'set_property PACKAGE_PIN F1 [get_ports -nocase RST]\n'
            '$covered',
          ),
        ]);
        expect(_rules(f), ['unknown-port@7']);
      });

      test('a timing-only XDC, and any SDC, are not pin files', () {
        expect(check([xdc(covered)]), isEmpty);
        expect(check([sdc(covered)]), isEmpty);
      });

      test('XDC pins are compared with XDC pins only', () {
        final f = check([
          xdc(
            'set_property PACKAGE_PIN 1 [get_ports clk]\n'
            'set_property PACKAGE_PIN 2 [get_ports btn]\n'
            'set_property PACKAGE_PIN 3 [get_ports led[0]]\n'
            'set_property PACKAGE_PIN 4 [get_ports led[1]]\n'
            'set_property PACKAGE_PIN 5 [get_ports led[2]]\n'
            'set_property PACKAGE_PIN 6 [get_ports led[3]]\n'
            '$covered',
          ),
          _file(_allPlaced),
        ]);
        expect(f, isEmpty);
      });
    });

    group('constraints/unknown-clock', () {
      test('a clock nothing declares is a note; declared ones are not', () {
        final f = check([
          sdc(
            '${covered}create_clock -name vclk -period 5\n'
            'create_generated_clock -name div2 -source [get_ports clk] '
            '-divide_by 2 [get_pins u_mux/O]\n'
            'set_clock_groups -asynchronous -group {clk vclk div2} '
            '-group [get_clocks mmcm_out]\n',
          ),
        ]);
        expect(_rules(f), ['unknown-clock@6']);
        expect(f.single.severity, Severity.note);
        expect(f.single.message, contains('`mmcm_out`'));
      });

      test('a bare clock name and a wildcard are judged too', () {
        final f = check([
          sdc(
            '${covered}set_input_delay -clock nope 1 [get_ports btn] '
            '-add_delay\n'
            'set_false_path -from [get_clocks c*]\n'
            'set_false_path -from [get_clocks x*]\n',
          ),
        ]);
        expect(_rules(f), ['unknown-clock@4', 'unknown-clock@6']);
      });

      test('a clock the design derives is known; a misspelling of it is '
          'not', () {
        // The clock checks hand in what an MMCM derives: its pin key and the
        // name of the net on that pin.
        const derived = {'u_wiz/u_mmcm/CLKOUT0', 'clk_out1_clk_wiz_0'};
        const text =
            '${covered}set_false_path -from [get_clocks clk_out1_clk_wiz_0]\n'
            'set_false_path -from [get_clocks u_wiz/u_mmcm/CLKOUT0]\n'
            'set_false_path -from [get_clocks clk_out1_clk_wiz_O]\n'
            'set_false_path -from clk_out1_clk_wiz_0\n';
        expect(_rules(check([sdc(text)], derivedClocks: derived)), [
          'unknown-clock@6',
        ]);
        // Without them (no flattened design read) each get_clocks is a note,
        // and the bare name, which is no port, clock, net, cell or pin of
        // the design, is an object not found.
        expect(_rules(check([sdc(text)])), [
          'unknown-clock@4',
          'unknown-clock@5',
          'unknown-clock@6',
          'object-not-found@7',
        ]);
      });

      test('a clock with no -name on a port wildcard may have the name of '
          'any port it matches', () {
        // c* matches only clk among clk, btn, led: the clock is clk
        // (UG903: a clock with no -name takes its source's name).
        final f = check([
          sdc(
            'create_clock -period 10 [get_ports c*]\n'
            'set_input_delay -clock clk 1 [get_ports btn]\n'
            'set_output_delay -clock clk 1 [get_ports led*]\n'
            'set_false_path -from [get_clocks nope]\n',
          ),
        ]);
        expect(_rules(f), ['unknown-clock@4']);
      });

      test('a clock with no -name on a pin wildcard leaves every clock '
          'name unjudged', () {
        final f = check([
          sdc(
            '${covered}create_generated_clock -source [get_ports clk] '
            '-divide_by 2 [get_pins u_mux/O*]\n'
            'set_false_path -from [get_clocks nope]\n',
          ),
        ]);
        expect(f, isEmpty);
      });

      test('-of_objects and -quiet are not judged', () {
        final f = check([
          sdc(
            '${covered}set_false_path -from '
            '[get_clocks -of_objects [get_pins u_mux/O]]\n'
            'set_false_path -from [get_clocks -quiet nope]\n',
          ),
        ]);
        expect(f, isEmpty);
      });
    });

    group('constraints/missing-io-delay', () {
      test('one note naming the ports with no delay, the clock port '
          'excused', () {
        final f = check([
          sdc(
            'create_clock -period 10 [get_ports clk]\n'
            'set_output_delay -clock clk 1 [get_ports {led[0] led[1]}]\n',
          ),
        ]).single;
        expect(f.ruleId, ConstraintRuleIds.missingIoDelay);
        expect(f.severity, Severity.note);
        expect(f.file, '/p/t.sdc');
        expect(f.line, 1);
        expect(
          f.message,
          '1 input port has no set_input_delay: `btn`. '
          '1 output port has no set_output_delay: `led`.',
        );
        expect(f.extra['inputs_without_delay'], ['btn']);
      });

      test('all_inputs and all_outputs cover every port', () {
        final f = check([
          sdc(
            'create_clock -period 10 [get_ports clk]\n'
            'set_input_delay -clock clk 1 [all_inputs]\n'
            'set_output_delay -clock clk 1 [all_outputs]\n',
          ),
        ]);
        expect(f, isEmpty);
      });

      test('remove_from_collection takes ports back out', () {
        final f = check([
          sdc(
            'create_clock -name c -period 10\n'
            'set_input_delay -clock c 1 '
            '[remove_from_collection [all_inputs] [get_ports btn]]\n'
            'set_output_delay -clock c 1 [all_outputs]\n',
          ),
        ]).single;
        expect(f.message, '1 input port has no set_input_delay: `btn`.');
      });

      test('a false path from an input, or to an output, excuses it', () {
        final f = check([
          sdc(
            'create_clock -period 10 [get_ports clk]\n'
            'set_false_path -from [get_ports btn]\n'
            'set_false_path -to [get_ports led*]\n',
          ),
        ]);
        expect(f, isEmpty);
      });

      test('a delay on something that is not a port leaves that direction '
          'unjudged', () {
        final f = check([
          sdc(
            'create_clock -period 10 [get_ports clk]\n'
            'set_input_delay -clock clk 1 [get_pins u_mux/I0]\n',
          ),
        ]).single;
        expect(
          f.message,
          '1 output port has no set_output_delay: `led`.',
        );
      });

      test('a long list is cut and counted', () {
        final many = [
          for (var i = 0; i < 12; i++)
            ElaboratedPort(name: 'i$i', direction: 'input', width: 1),
        ];
        final f = checkConstraints(
          ports: many,
          files: [sdc('create_clock -name c -period 1\n')],
          topModule: 'top',
        ).single;
        expect(f.message, startsWith('12 input ports have no set_input_delay'));
        expect(f.message, endsWith('`i9` and 2 more.'));
      });

      test('pin files alone get no summary', () {
        final f = check([_file(_allPlaced)]);
        expect(f, isEmpty);
      });
    });

    group('constraints/combinational-loop', () {
      test('a loop is a warning on its RTL line, naming its nets', () {
        final f = check(
          [sdc(covered)],
          loops: const [
            CombinationalLoop(
              module: 'top',
              nets: ['a', 'b'],
              cellTypes: [r'$and', r'$not'],
              span: CdcSourceSpan(file: '/p/top.v', line: 7, column: 14),
            ),
          ],
        ).single;
        expect(f.ruleId, ConstraintRuleIds.combinationalLoop);
        expect(f.severity, Severity.warning);
        expect(f.declaration!.line, 7);
        expect(
          f.message,
          startsWith('Combinational loop in module `top` through `a`, `b`.'),
        );
      });

      test('a loop through unnamed nets names its cell types', () {
        final f = check(
          [sdc(covered)],
          loops: const [
            CombinationalLoop(module: 'm', nets: [], cellTypes: [r'$mux']),
          ],
        ).single;
        expect(f.message, contains(r'through cells of type `$mux`'));
        expect(f.file, '/p/t.sdc');
      });
    });
  });
}
