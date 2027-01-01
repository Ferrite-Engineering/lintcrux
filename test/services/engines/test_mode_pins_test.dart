// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// heldTestPinsFor reads the run's SDC and XDC files as the constraints engine
// and the cdc input reader do: malformed UTF-8 decoded leniently, a file over
// kMaxConstraintFileBytes skipped (the constraints engine reports that one).
// The expected pins are the files' own set_case_analysis lines.

import 'dart:convert' show latin1;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/constraints/constraints_engine.dart'
    show kMaxConstraintFileBytes;
import 'package:lintcrux/services/engines/test_mode_pins.dart';
import 'package:path/path.dart' as p;

late Directory _scratch;

LintRunRequest _request(List<String> constraintFiles) => LintRunRequest(
  sourceFiles: <String>[p.join(_scratch.path, 'top.sv')],
  binary: const EngineBinaryConfig.system(),
  language: HdlLanguage.systemVerilog,
  topModule: 'top',
  projectRoot: _scratch.path,
  constraintFiles: constraintFiles,
);

void main() {
  setUp(() {
    _scratch = Directory.systemTemp.createTempSync('test_mode_pins_test_');
  });
  tearDown(() => _scratch.deleteSync(recursive: true));

  test('an XDC saved in ISO-8859-1 still holds its set_case_analysis pins', () {
    // 0xFC is "u with diaeresis" in ISO-8859-1 and not valid UTF-8 on its own.
    final xdc = File(p.join(_scratch.path, 'board.xdc'))
      ..writeAsBytesSync(
        latin1.encode(
          '# Pinbelegung f\u00FCr Board\n'
          'set_case_analysis 0 [get_ports test_mode]\n',
        ),
      );
    expect(xdc.readAsBytesSync(), contains(0xFC));
    final request = _request(<String>[xdc.path]);

    expect(heldTestPinsFor(request), <String, int>{'test_mode': 0});
    expect(CheckrtlEngine.testModeArguments(request), <String>[
      '-testmode',
      'test_mode=0',
    ]);
  });

  test('an SDC with a malformed byte inside a comment keeps the pins '
      'on both sides of it', () {
    final sdc = File(p.join(_scratch.path, 'timing.sdc'))
      ..writeAsBytesSync(<int>[
        ...'set_case_analysis 1 [get_ports scan_en]\n'.codeUnits,
        ...'# stray byte '.codeUnits,
        0xFF,
        0x0A,
        ...'set_case_analysis one [get_ports test_mode]\n'.codeUnits,
      ]);
    expect(heldTestPinsFor(_request(<String>[sdc.path])), <String, int>{
      'scan_en': 1,
      'test_mode': 1,
    });
  });

  test('a file over kMaxConstraintFileBytes holds nothing; the next file '
      'still does', () {
    final big = File(p.join(_scratch.path, 'big.sdc'));
    big.openSync(mode: FileMode.write)
      ..writeStringSync('set_case_analysis 1 [get_ports big_pin]\n')
      ..writeFromSync(List<int>.filled(kMaxConstraintFileBytes, 0x23))
      ..closeSync();
    expect(big.lengthSync(), greaterThan(kMaxConstraintFileBytes));
    final small = File(p.join(_scratch.path, 'small.sdc'))
      ..writeAsStringSync('set_case_analysis 0 [get_ports test_mode]\n');

    expect(
      heldTestPinsFor(_request(<String>[big.path, small.path])),
      <String, int>{'test_mode': 0},
    );
  });

  test('a missing file holds nothing and does not throw', () {
    expect(
      heldTestPinsFor(_request(<String>[p.join(_scratch.path, 'gone.xdc')])),
      isEmpty,
    );
  });
}
