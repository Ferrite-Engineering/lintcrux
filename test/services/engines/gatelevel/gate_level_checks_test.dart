// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_checks.dart';

import 'gate_level_fixture_support.dart';

// The gate-level checks over the netlist Yosys wrote for the fixture
// (`test/fixtures/gate_level/top.flat.json`), against the README's table.
// The engine test runs the same checks behind a live Yosys.

List<GateLevelFinding> _check({
  GateLevelInputs? inputs,
  GateLevelCheckOptions options = const GateLevelCheckOptions(),
  String? topModule = 'top',
}) => checkGateLevelNetlist(
  read: readJsonFile(gateLevelFixture('top.flat.json')),
  library: fixtureLibrary(),
  inputs: inputs ?? fixtureInputs(),
  topModule: topModule,
  options: options,
);

void main() {
  group('the fixture netlist', () {
    test('gives exactly the README set', () {
      final findings = _check();
      expect(findings.map(describeFinding).toSet(), kTopExpected);
      expect(findings, hasLength(kTopExpected.length));
    });

    test('without --supply-net VCCIO, u_io is not reported', () {
      final got = _check(
        inputs: fixtureInputs(vccio: false),
      ).map(describeFinding).toSet();
      expect(
        got,
        kTopExpected.difference({'input-tied-to-supply-net u_io A 30'}),
      );
    });

    test('without the dont-use list, u_lp is not reported', () {
      final got = _check(
        inputs: fixtureInputs(dontUseList: false),
      ).map(describeFinding).toSet();
      expect(got, kTopExpected.difference({'dont-use-instance u_lp - 33'}));
    });

    test('without --tie-cell TIEBUF, u_tiebuf is reported; u_tiemux, a tie '
        'cell by its function, never is', () {
      final got = _check(
        inputs: fixtureInputs(tieList: false),
      ).map(describeFinding).toSet();
      expect(got, kTopExpected.union({kTieBufUnlisted}));
      expect(got.where((d) => d.contains('u_tiemux')), isEmpty);
    });

    test('severities, nets and messages', () {
      final byKey = {for (final f in _check()) describeFinding(f): f};
      final floating = byKey['floating-input u_x A 38']!;
      expect(floating.severity, Severity.error);
      expect(floating.message, contains('undefined value (x)'));
      expect(
        byKey['floating-input u_omit B 37']!.message,
        contains('leaves it out'),
      );
      expect(
        byKey['floating-input u_empty A 36']!.message,
        contains('connected to nothing'),
      );

      final vpwr = byKey['input-tied-to-supply-net u_vpwr A 28']!;
      expect(vpwr.severity, Severity.warning);
      expect(vpwr.net, 'VPWR');
      // The alias bit is named VDD and VPWR; it is reported by the supply
      // name it carries.
      expect(byKey['input-tied-to-supply-net u_alias A 29']!.net, 'VPWR');
      expect(byKey['input-tied-to-supply-net u_io A 30']!.net, 'VCCIO');

      final constant = byKey['input-tied-to-constant u_const B 23']!;
      expect(constant.message, contains('constant 1'));
      expect(constant.message, contains('TIEHI, TIELO'));
      expect(
        byKey['input-tied-to-constant u_leaf.u_inv A 5']!.message,
        contains('constant 0'),
      );

      expect(
        byKey['dont-use-instance u_big - 32']!.message,
        contains('marked dont_use in cells.lib'),
      );
      expect(
        byKey['dont-use-instance u_lp - 33']!.message,
        contains('matched by `NAND2_LP*` in exclude.cells'),
      );
      expect(byKey['dont-use-instance u_lp - 33']!.cell, 'NAND2_LP2');
    });

    test('the top module is found by its attribute when not named', () {
      expect(
        _check(topModule: null).map(describeFinding).toSet(),
        kTopExpected,
      );
      expect(
        _check(topModule: 'not_there').map(describeFinding).toSet(),
        kTopExpected,
      );
    });
  });

  group('the library', () {
    test('reads interfaces, tie cells and dont_use from cells.lib', () {
      final library = fixtureLibrary();
      expect(library.pgPinNames, {'VPWR', 'VGND'});
      expect(library.tieCellNames, ['TIEHI', 'TIELO', 'TIEMUX']);
      expect(library.cells['TIEMUX']!.inputs, ['EN']);
      expect(library.cells['TIEMUX']!.constantOutput, isTrue);
      expect(library.cells['TIEBUF']!.constantOutput, isFalse);
      final nand = library.cells['NAND2']!;
      expect(nand.inputs, ['A', 'B']);
      expect(nand.hasOutput, isTrue);
      expect(nand.dontUseFile, isNull);
      expect(library.cells['BUF_X16']!.dontUseFile, endsWith('cells.lib'));
      expect(library.cells['FILL']!.hasOutput, isFalse);
      expect(library.cells['ANT']!.inputs, ['DIODE']);
      expect(library.cells['ANT']!.hasOutput, isFalse);
      expect(library.cells['INV']!.pgPins, {'VPWR', 'VGND'});
    });
  });

  group('documents', () {
    String doc(Map<String, Object?> cells, {Map<String, Object?>? nets}) =>
        jsonEncode(<String, Object?>{
          'modules': <String, Object?>{
            'INV': <String, Object?>{
              'attributes': <String, Object?>{'blackbox': '1'},
            },
            'top': <String, Object?>{
              'attributes': <String, Object?>{'top': '00000001'},
              'cells': cells,
              'netnames': nets ?? <String, Object?>{},
            },
          },
        });

    Map<String, Object?> inv(Object? a, {String? type}) => <String, Object?>{
      'type': type ?? 'INV',
      'attributes': <String, Object?>{'src': 'n.v:3.1-3.9'},
      'connections': <String, Object?>{
        'A': a,
        'Y': [9],
      },
    };

    List<String> run(String json, {List<String> supplyNets = const []}) => [
      for (final f in checkGateLevelNetlist(
        read: readJsonString(json),
        library: fixtureLibrary(),
        inputs: GateLevelInputs(supplyNets: supplyNets),
      ))
        '${f.ruleId} ${f.instance}',
    ];

    test('a z bit floats; a bus with one constant bit is tied', () {
      expect(
        run(
          doc({
            'u': inv(['z']),
          }),
        ),
        ['floating-input u'],
      );
      expect(
        run(
          doc({
            'u': inv([2, '1']),
          }),
        ),
        ['input-tied-to-constant u'],
      );
    });

    test(r'$-types and types no Liberty file declares are left alone', () {
      expect(
        run(
          doc({
            's': inv(['1'], type: r'$scopeinfo'),
          }),
        ),
        isEmpty,
      );
      expect(
        run(
          doc({
            's': inv(['1'], type: 'my_module'),
          }),
        ),
        isEmpty,
      );
    });

    test(
      'a flattened net name matches by its last segment, and globs work',
      () {
        final nets = <String, Object?>{
          'u_leaf.VGND': {
            'bits': [5],
          },
          'VCC_IO3': {
            'bits': [6],
          },
        };
        expect(
          run(
            doc({
              'u': inv([5]),
            }, nets: nets),
          ),
          [
            'input-tied-to-supply-net u',
          ],
        );
        expect(
          run(
            doc({
              'u': inv([6]),
            }, nets: nets),
          ),
          isEmpty,
        );
        expect(
          run(
            doc({
              'u': inv([6]),
            }, nets: nets),
            supplyNets: ['VCC_IO?'],
          ),
          ['input-tied-to-supply-net u'],
        );
      },
    );

    test('a document with no top module is one analysis failure', () {
      final findings = checkGateLevelNetlist(
        read: readJsonString('{"modules": {"INV": {"attributes": {}}}}'),
        library: fixtureLibrary(),
        inputs: GateLevelInputs(),
      );
      expect(findings.single.ruleId, GateLevelRules.elaborationFailed);
      expect(findings.single.analysisFailed, isTrue);
    });

    test('a truncated document throws rather than passing', () {
      expect(
        () => checkGateLevelNetlist(
          read: readJsonString(
            '{"modules": {"top": {"attributes": {"top": "1"',
          ),
          library: fixtureLibrary(),
          inputs: GateLevelInputs(),
        ),
        throwsFormatException,
      );
    });
  });

  group('powered netlists', () {
    test('a refused pg_pin is a powered connection; another port is not', () {
      final library = fixtureLibrary();
      const current =
          "ERROR: Module `INV' referenced in module `top' in cell `u_inv' "
          "does not have a port named 'VGND'.";
      const older =
          r"ERROR: Module `\INV' referenced in module `\top' in cell "
          r"`\u_inv' does not have a port named 'VPWR'.";
      const wrongPort =
          "ERROR: Module `INV' referenced in module `top' in cell `u_inv' "
          "does not have a port named 'Q'.";
      expect(poweredConnectionsIn(current, library), [
        (instance: 'u_inv', cell: 'INV', pin: 'VGND'),
      ]);
      expect(poweredConnectionsIn(older, library).single.pin, 'VPWR');
      expect(poweredConnectionsIn(wrongPort, library), isEmpty);
      expect(poweredConnectionsIn('syntax error', library), isEmpty);
    });
  });

  group('cell lists and patterns', () {
    test('parseCellList reads names, globs and comments', () {
      expect(
        parseCellList(
          '# header\nNAND2_LP*  # low power\n\n BUF_X16 INV_X?\r\n',
        ),
        ['NAND2_LP*', 'BUF_X16', 'INV_X?'],
      );
    });

    test('patterns match whole names, case-sensitively', () {
      final patterns = NamePatterns(const ['VPWR', 'VCC*', 'V?D', ' ']);
      expect(patterns.firstMatch('VPWR'), 'VPWR');
      expect(patterns.matches('VPWR_EN'), isFalse);
      expect(patterns.matches('vpwr'), isFalse);
      expect(patterns.firstMatch('VCCIO'), 'VCC*');
      expect(patterns.matches('VDD'), isTrue);
      expect(patterns.matches('VDDD'), isFalse);
      expect(patterns.matches('A.B'), isFalse);
      expect(const NamePatterns.none().isEmpty, isTrue);
    });

    test('the fixture list file exists and names NAND2_LP*', () {
      final names = parseCellList(
        File(gateLevelFixture('exclude.cells')).readAsStringSync(),
      );
      expect(names, ['NAND2_LP*']);
    });
  });
}
