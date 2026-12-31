// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/engines/constraints/constraint_parsers.dart';
import 'package:lintcrux/services/engines/constraints/tcl_constraint_reader.dart';

// The Tcl subset reader for SDC and XDC. Every expectation is read off the
// text of the case by hand: Tcl(n)'s twelve rules for the syntax, and the
// SDC 2.1 and Vivado UG903 command synopses for which word is which.

ConstraintParseResult _sdc(String text) =>
    parseConstraintText(ConstraintFormat.sdc, text);
ConstraintParseResult _xdc(String text) =>
    parseConstraintText(ConstraintFormat.xdc, text);

/// A query as `command:kind:{patterns}` plus its flags, for compact
/// comparison.
String _q(ObjectQuery q) {
  final flags = [
    if (q.hierarchical) 'hier',
    if (q.regexp) 'regexp',
    if (q.nocase) 'nocase',
    if (q.quiet) 'quiet',
    if (q.filter != null) 'filter=${q.filter}',
    if (q.ofObjects != null) 'of',
    if (q.scope.isNotEmpty) 'scope=${q.scope}',
    if (q.checkedAsEntries) 'entries',
  ];
  final head =
      '${q.command}:${q.kind?.name ?? 'any'}:{${q.patterns.join('|')}}';
  return flags.isEmpty ? head : '$head ${flags.join(' ')}';
}

List<String> _queries(ConstraintParseResult r) => r.queries.map(_q).toList();

void main() {
  group('formats', () {
    test('.sdc, .xdc and .ccf are read; Edalize names xdc in lower case', () {
      expect(ConstraintFormat.fromPath('t.sdc'), ConstraintFormat.sdc);
      expect(ConstraintFormat.fromPath('T.XDC'), ConstraintFormat.xdc);
      expect(ConstraintFormat.fromPath('pins.ccf'), ConstraintFormat.ccf);
      expect(ConstraintFormat.fromEdamFileType('SDC'), ConstraintFormat.sdc);
      expect(ConstraintFormat.fromEdamFileType('xdc'), ConstraintFormat.xdc);
      expect(ConstraintFormat.fromEdamFileType('XDC'), isNull);
      expect(ConstraintFormat.fromEdamFileType('CCF'), ConstraintFormat.ccf);
      expect(ConstraintFormat.sdc.isTcl, isTrue);
      expect(ConstraintFormat.xdc.isTcl, isTrue);
      expect(ConstraintFormat.ccf.isTcl, isFalse);
    });
  });

  group('one test per command', () {
    test('create_clock: -period, -name, -waveform and the source', () {
      final r = _sdc(
        'create_clock -period 10.000 -name sys -waveform {0 5} '
        '[get_ports clk]\n',
      );
      expect(r.unparsed, isEmpty);
      final c = r.clocks.single;
      expect(c.name, 'sys');
      expect(c.period, '10.000');
      expect(c.waveform, ['0', '5']);
      expect(c.effectiveName, 'sys');
      expect(c.position.line, 1);
      expect(c.position.column, 1);
      expect(_queries(r), ['get_ports:port:{clk}']);
    });

    test('create_clock without -name takes its source name; virtual clocks '
        'have no source', () {
      final r = _sdc(
        'create_clock -period 8 [get_ports sys_clk]\n'
        'create_clock -name vclk -period 8\n',
      );
      expect(r.clocks.map((c) => c.effectiveName), ['sys_clk', 'vclk']);
      expect(r.clocks[1].sources, isNull);
    });

    test('create_generated_clock: source, divide_by, master and target', () {
      final r = _sdc(
        'create_generated_clock -name div2 -source [get_pins u_pll/CLKIN] '
        '-divide_by 2 -master_clock sys [get_pins u_div/q_reg/Q]\n',
      );
      expect(r.unparsed, isEmpty);
      final g = r.generatedClocks.single;
      expect(g.name, 'div2');
      expect(g.divideBy, '2');
      expect(g.effectiveName, 'div2');
      expect(_queries(r), [
        'get_pins:pin:{u_pll/CLKIN}',
        'get_pins:pin:{u_div/q_reg/Q}',
        ':clock:{sys}',
      ]);
    });

    test('set_clock_groups: the relation and one list per -group', () {
      final r = _sdc(
        'set_clock_groups -asynchronous -group {clk_a clk_b} '
        '-group [get_clocks clk_c]\n',
      );
      expect(r.unparsed, isEmpty);
      final g = r.clockGroups.single;
      expect(g.kind, ClockGroupKind.asynchronous);
      expect(g.groups, hasLength(2));
      expect(g.groups.first.queries.single.patterns, ['clk_a', 'clk_b']);
      expect(g.groups.first.queries.single.kind, ConstraintObjectKind.clock);
      expect(g.groups[1].queries.single.command, 'get_clocks');
      expect(g.groups[1].queries.single.includeGeneratedClocks, isFalse);
    });

    test('get_clocks keeps -include_generated_clocks', () {
      final r = _sdc(
        'set_clock_groups -asynchronous '
        '-group [get_clocks -include_generated_clocks clk_in] '
        '-group [get_clocks clk_b]\n',
      );
      expect(r.unparsed, isEmpty);
      final g = r.clockGroups.single;
      expect(g.groups.first.queries.single.includeGeneratedClocks, isTrue);
      expect(g.groups.first.queries.single.patterns, ['clk_in']);
      expect(g.groups[1].queries.single.includeGeneratedClocks, isFalse);
    });

    test('set_false_path: -from, -to and each -through in order', () {
      final r = _sdc(
        'set_false_path -from [get_clocks a] -through [get_nets n1] '
        '-through [get_nets n2] -to [get_cells r_reg]\n',
      );
      expect(r.unparsed, isEmpty);
      final e = r.pathExceptions.single;
      expect(e.kind, PathExceptionKind.falsePath);
      expect(e.from!.queries.single.patterns, ['a']);
      expect(e.to!.queries.single.patterns, ['r_reg']);
      expect(e.through.map((t) => t.queries.single.patterns.single), [
        'n1',
        'n2',
      ]);
      expect(e.value, isNull);
    });

    test('set_max_delay, set_min_delay and set_multicycle_path keep their '
        'value', () {
      final r = _sdc(
        'set_max_delay 5 -from [get_ports a] -datapath_only\n'
        'set_min_delay -0.5 -to [get_ports b]\n'
        'set_multicycle_path 2 -setup -from [get_clocks c]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.pathExceptions.map((e) => (e.kind, e.value)), [
        (PathExceptionKind.maxDelay, '5'),
        (PathExceptionKind.minDelay, '-0.5'),
        (PathExceptionKind.multicyclePath, '2'),
      ]);
      expect(r.pathExceptions.last.setup, isTrue);
    });

    test(
      'set_input_delay and set_output_delay: clock, flags, value, ports',
      () {
        final r = _sdc(
          'set_input_delay -clock [get_clocks sys] -max 2.5 [get_ports din]\n'
          'set_output_delay -clock sys -min -add_delay 1 [all_outputs]\n',
        );
        expect(r.unparsed, isEmpty);
        final (i, o) = (r.ioDelays[0], r.ioDelays[1]);
        expect(i.direction, IoDelayDirection.input);
        expect(i.max, isTrue);
        expect(i.value, '2.5');
        expect(i.objects.queries.single.patterns, ['din']);
        expect(o.direction, IoDelayDirection.output);
        expect(o.min && o.addDelay, isTrue);
        expect(o.value, '1');
        expect(o.clock!.queries.single.kind, ConstraintObjectKind.clock);
        expect(o.objects.queries.single.command, 'all_outputs');
      },
    );

    test('set_case_analysis: the value and the objects', () {
      final r = _sdc('set_case_analysis 0 [get_pins u_mux/S]\n');
      expect(r.unparsed, isEmpty);
      expect(r.caseAnalyses.single.value, '0');
      expect(_queries(r), ['get_pins:pin:{u_mux/S}']);
    });

    test('set_property PACKAGE_PIN places a port; IOSTANDARD names it', () {
      final r = _xdc(
        'set_property PACKAGE_PIN E3 [get_ports clk]\n'
        'set_property IOSTANDARD LVCMOS33 [get_ports clk]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.entries.single.port, 'clk');
      expect(r.entries.single.pin, 'E3');
      expect(r.entries.single.line, 1);
      expect(r.properties.map((p) => '${p.property}=${p.value}'), [
        'PACKAGE_PIN=E3',
        'IOSTANDARD=LVCMOS33',
      ]);
      expect(_queries(r), [
        'get_ports:port:{clk} entries',
        'get_ports:port:{clk}',
      ]);
    });

    test('set_property -dict, and a bus bit placed with braces', () {
      final r = _xdc(
        'set_property -dict { PACKAGE_PIN H17 IOSTANDARD LVCMOS33 } '
        '[get_ports { led[0] }]\n',
      );
      expect(r.unparsed, isEmpty);
      final e = r.entries.single;
      expect((e.port, e.bit, e.pin), ('led', 0, 'H17'));
      expect(r.properties, hasLength(2));
    });

    test('set_property on the design names no port', () {
      final r = _xdc('set_property CFGBVS VCCO [current_design]\n');
      expect(r.unparsed, isEmpty);
      expect(r.entries, isEmpty);
      expect(_queries(r), ['current_design:design:{}']);
    });

    test('PACKAGE_PIN in an SDC places nothing', () {
      final r = _sdc('set_property PACKAGE_PIN E3 [get_ports clk]\n');
      expect(r.entries, isEmpty);
    });
  });

  group('queries', () {
    test('-hierarchical (abbreviated), -regexp, -nocase, -quiet, -filter', () {
      final r = _sdc(
        'set_false_path -to [get_cells -hier -regexp -nocase {.*sync.*}]\n'
        'set_false_path -to [get_nets -quiet -filter {NAME =~ *x*} n*]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(_queries(r), [
        'get_cells:cell:{.*sync.*} hier regexp nocase',
        'get_nets:net:{n*} quiet filter=NAME =~ *x*',
      ]);
    });

    test('-of_objects nests a query', () {
      final r = _sdc(
        'set_input_delay -clock [get_clocks -of_objects [get_ports clk]] 1 '
        '[get_ports d]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(_queries(r), [
        'get_ports:port:{clk}',
        'get_clocks:clock:{} of',
        'get_ports:port:{d}',
      ]);
    });

    test('all_inputs, all_clocks, all_registers', () {
      final r = _sdc(
        'set_input_delay -clock sys 1 [all_inputs]\n'
        'set_false_path -from [all_clocks] -to [all_registers]\n',
      );
      expect(r.unparsed, isEmpty);
      // Options are read in order; a bare clock name becomes its query when
      // the command is built, after the bracketed queries.
      expect(_queries(r), [
        'all_inputs:port:{}',
        ':clock:{sys}',
        'all_clocks:clock:{}',
        'all_registers:cell:{}',
      ]);
    });

    test('remove_from_collection takes the second list out of the first', () {
      final r = _sdc(
        'set_input_delay -clock sys 1 '
        '[remove_from_collection [all_inputs] [get_ports clk]]\n',
      );
      expect(r.unparsed, isEmpty);
      final objects = r.ioDelays.single.objects;
      expect(objects.queries.single.command, 'all_inputs');
      expect(objects.removed.single.patterns, ['clk']);
    });

    test('current_instance scopes the queries after it', () {
      final r = _sdc(
        'current_instance u_core\n'
        'set_false_path -to [get_cells sync_reg]\n'
        'current_instance\n'
        'set_false_path -to [get_cells top_reg]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(_queries(r), [
        'get_cells:cell:{sync_reg} scope=u_core',
        'get_cells:cell:{top_reg}',
      ]);
    });
  });

  group('one test per quoting form', () {
    test('braces: no substitution, nesting kept, list split', () {
      final r = _sdc(
        r'set_false_path -to [get_ports {a[0] $b {c d}}]'
        '\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.queries.single.patterns, ['a[0]', r'$b', 'c d']);
    });

    test('brackets: a bus index is text, not a command', () {
      final r = _sdc(
        'set_false_path -to [get_ports led[0]]\n'
        'set_false_path -to [get_ports data[*]]\n'
        'set_false_path -to [get_ports bus[7:0]]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.queries.map((q) => q.patterns.single), [
        'led[0]',
        'data[*]',
        'bus[7:0]',
      ]);
    });

    test('escaped brackets stay a literal name', () {
      final r = _sdc(
        r'set_false_path -to [get_ports led\[1\]]'
        '\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.queries.single.patterns, ['led[1]']);
    });

    test('double quotes: variables and commands substituted inside', () {
      final r = _sdc(
        'set p 4.0\n'
        r'create_clock -period "$p" -name "c$p" [get_ports "clk"]'
        '\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.clocks.single.period, '4.0');
      expect(r.clocks.single.name, 'c4.0');
      expect(r.queries.single.patterns, ['clk']);
    });

    test(r'variables: $name and ${name}', () {
      final r = _sdc(
        'set clk_port sys_clk\n'
        r'create_clock -period 10 [get_ports ${clk_port}]'
        '\n'
        r'set_input_delay -clock [get_clocks $clk_port] 1 [get_ports d]'
        '\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.queries.map((q) => q.patterns.single), [
        'sys_clk',
        'sys_clk',
        'd',
      ]);
    });

    test(r'a variable holding a collection: set c [get_ports clk]; $c', () {
      // Tcl substitutes $c with the value `set` stored, the collection the
      // bracket returned, so create_clock's source is that get_ports query
      // and the clock takes the port's name (UG903, create_clock with no
      // -name). The query was read once, on line 1.
      final r = _sdc(
        'set c [get_ports clk]\n'
        r'create_clock -period 10 $c'
        '\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.clocks.single.effectiveName, 'clk');
      expect(r.clocks.single.period, '10');
      expect(_queries(r), ['get_ports:port:{clk}']);
      expect(r.queries.single.line, 1);
    });

    test('PACKAGE_PIN on a variable that holds get_ports places the port', () {
      final r = _xdc(
        'set p [get_ports {led[1]}]\n'
        r'set_property PACKAGE_PIN A2 $p'
        '\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.entries.single.written, 'led[1]');
      expect(r.entries.single.pin, 'A2');
      expect(_queries(r), ['get_ports:port:{led[1]} entries']);
    });

    test('PACKAGE_PIN on a -nocase get_ports places the name for a '
        'case-insensitive lookup', () {
      final r = _xdc('set_property PACKAGE_PIN E3 [get_ports -nocase CLK]\n');
      expect(r.entries.single.port, 'CLK');
      expect(r.entries.single.nocase, isTrue);
    });

    test('line continuation joins a command across lines', () {
      final r = _sdc(
        'set_false_path \\\n'
        '    -from [get_clocks a] \\\n'
        '    -to [get_clocks b]\n'
        'create_clock -period 5 [get_ports c]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.pathExceptions.single.position.line, 1);
      expect(r.clocks.single.position.line, 4);
      // The query on the third line knows its own line and column.
      final b = r.queries.firstWhere((q) => q.patterns.single == 'b');
      expect((b.line, b.column), (3, 10));
    });

    test('an open brace carries a command onto the next line', () {
      final r = _sdc(
        'set_clock_groups -asynchronous -group {\n'
        '  clk_a\n'
        '  clk_b\n'
        '} -group {clk_c}\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.clockGroups.single.groups.first.queries.single.patterns, [
        'clk_a',
        'clk_b',
      ]);
    });

    test('comments: # at a command start, and after a semicolon', () {
      final r = _sdc(
        '# a comment with [brackets] and {braces\n'
        'create_clock -period 5 [get_ports c] ;# trailing\n'
        '  # indented comment\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.clocks, hasLength(1));
    });

    test('two commands on one line, split by a semicolon', () {
      final r = _sdc(
        'create_clock -period 5 [get_ports a]; '
        'create_clock -period 6 [get_ports b]\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.clocks.map((c) => c.effectiveName), ['a', 'b']);
      expect(r.clocks[1].position.column, 39);
    });

    test('a backslash-newline inside braces is one space', () {
      final r = _sdc(
        'set_clock_groups -asynchronous -group {clk_a \\\n'
        '    clk_b}\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.clockGroups.single.groups.single.queries.single.patterns, [
        'clk_a',
        'clk_b',
      ]);
    });
  });

  group('what the reader does not read is reported, never dropped', () {
    test('an unknown command is one unparsed-line on its line and column', () {
      final r = _sdc(
        'create_clock -period 5 [get_ports a]\n'
        '  set_clock_uncertainty 0.2 [get_clocks a]\n',
      );
      expect(r.clocks, hasLength(1));
      final u = r.unparsed.single;
      expect((u.line, u.column), (2, 3));
      expect(u.text, startsWith('set_clock_uncertainty 0.2'));
      expect(u.text, contains('not a command the reader knows'));
      // Nothing of the unread command is kept.
      expect(r.queries, hasLength(1));
    });

    test('an unknown command inside brackets makes the statement unparsed', () {
      final r = _sdc('set_false_path -to [get_flops x]\n');
      expect(r.pathExceptions, isEmpty);
      expect(r.queries, isEmpty);
      expect(r.unparsed.single.text, contains('`get_flops`'));
    });

    test('an unknown option makes the statement unparsed', () {
      final r = _sdc('create_clock -period 5 -frobnicate [get_ports a]\n');
      expect(r.clocks, isEmpty);
      expect(r.unparsed.single.text, contains('`-frobnicate`'));
    });

    test('a variable never set makes the statement unparsed', () {
      final r = _sdc(
        r'create_clock -period $T [get_ports a]'
        '\n',
      );
      expect(r.clocks, isEmpty);
      expect(r.unparsed.single.text, contains('variable `T` is not set'));
    });

    test('an unterminated brace at the end of the file', () {
      final r = _sdc('set_clock_groups -group {a b\n');
      expect(r.clockGroups, isEmpty);
      expect(r.unparsed.single.line, 1);
      expect(r.unparsed.single.text, contains('unterminated'));
    });

    test('extra characters after a close brace (Tcl rejects it)', () {
      final r = _sdc('create_clock -period 5 [get_ports {a}x]\n');
      expect(r.clocks, isEmpty);
      expect(r.unparsed.single.text, contains('extra characters'));
    });

    test('control flow is not evaluated', () {
      final r = _sdc(
        'foreach p {a b} { set_false_path -to [get_ports \$p] }\n',
      );
      expect(r.pathExceptions, isEmpty);
      expect(r.unparsed.single.text, contains('`foreach`'));
    });

    test('expr in a value position is read as an opaque number', () {
      final r = _sdc(
        'set T 10\n'
        r'create_clock -period [expr $T / 2] [get_ports a]'
        '\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.clocks.single.period, startsWith('[expr'));
    });

    test('set_units and current_design are read and name nothing', () {
      final r = _sdc(
        'set sdc_version 2.1\nset_units -time ns -capacitance pF\n'
        'current_design top\n',
      );
      expect(r.unparsed, isEmpty);
      expect(r.queries, isEmpty);
    });
  });

  group('the case of lintcrux#60', () {
    // Four MII TX clock pins into a BUFGMUX, and an XDC that declares no
    // clock on them: the reader must read every line so the clock checks have
    // the whole file. Written for this test from the issue's description.
    const xdc = r'''
## Ethernet MII
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33} [get_ports {eth_tx_clk[0]}]
set_property -dict {PACKAGE_PIN H17 IOSTANDARD LVCMOS33} [get_ports {eth_tx_clk[1]}]
set_property -dict {PACKAGE_PIN J15 IOSTANDARD LVCMOS33} [get_ports {eth_tx_clk[2]}]
set_property -dict {PACKAGE_PIN J16 IOSTANDARD LVCMOS33} [get_ports {eth_tx_clk[3]}]
set_property PACKAGE_PIN E3 [get_ports sys_clk]
set_property IOSTANDARD LVCMOS33 [get_ports sys_clk]

create_clock -period 10.000 -name sys_clk [get_ports sys_clk]
set_clock_groups -asynchronous -group [get_clocks sys_clk] \
    -group [get_clocks -of_objects [get_pins u_mux/BUFGMUX_inst/O]]
set_false_path -to [get_pins -hierarchical *mii_sync_reg[0]/D]
''';

    test('every line is read and nothing is unparsed', () {
      final r = _xdc(xdc);
      expect(r.unparsed, isEmpty);
      expect(r.entries.map((e) => '${e.written}>${e.pin}'), [
        'eth_tx_clk[0]>H16',
        'eth_tx_clk[1]>H17',
        'eth_tx_clk[2]>J15',
        'eth_tx_clk[3]>J16',
        'sys_clk>E3',
      ]);
      // One clock, on sys_clk only: none on the four TX clock pins.
      expect(r.clocks.map((c) => c.effectiveName), ['sys_clk']);
      expect(r.clockGroups.single.groups, hasLength(2));
      expect(r.pathExceptions.single.to!.queries.single.hierarchical, isTrue);
      expect(
        r.properties.where((p) => p.property == 'IOSTANDARD'),
        hasLength(5),
      );
    });
  });

  group('Tcl lists', () {
    test('braces group, quotes group, white space separates', () {
      expect(splitTclList(' a {b c} "d e" f '), ['a', 'b c', 'd e', 'f']);
      expect(splitTclList(''), isEmpty);
    });
  });
}
