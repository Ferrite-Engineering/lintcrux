// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart';
import 'package:path/path.dart' as p;

/// The cells of the generated library.
const int _cells = 6000;

/// A characterised-looking library: each cell has power pins, two inputs,
/// an output with a function, and per input a timing group with NLDM tables,
/// which is where a real library's bytes are and what the reader skips.
String _library(String name, {required bool planted}) {
  final b = StringBuffer()
    ..writeln('library ($name) {')
    ..writeln('  time_unit : "1ns" ;')
    ..writeln('  leakage_power_unit : "1nW" ;')
    ..writeln('  capacitive_load_unit (1, pf) ;');
  const table =
      '        index_1 ("0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1.0") ;\n'
      '        index_2 ("0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1") ;\n'
      '        values ("0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7", \\\n'
      '                "0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7", \\\n'
      '                "0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7", \\\n'
      '                "0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7", \\\n'
      '                "0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7", \\\n'
      '                "0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7", \\\n'
      '                "0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7") ;\n';
  for (var i = 0; i < _cells; i++) {
    b
      ..writeln('  cell (C$i) {')
      ..writeln('    area : ${1 + i % 7} ;')
      ..writeln('    cell_leakage_power : 0.5 ;')
      ..writeln('    pg_pin (VPWR) { pg_type : primary_power ; }')
      ..writeln('    pg_pin (VGND) { pg_type : primary_ground ; }');
    for (final pin in const <String>['A', 'B']) {
      b
        ..writeln('    pin ($pin) {')
        ..writeln('      direction : input ;')
        ..writeln('      capacitance : 0.002 ;')
        ..writeln('      related_power_pin : VPWR ;')
        ..writeln('      related_ground_pin : VGND ;')
        ..writeln('    }');
    }
    // One planted difference in the last cell of the second corner.
    final function = planted && i == _cells - 1 ? 'A|B' : '!(A&B)';
    b
      ..writeln('    pin (Y) {')
      ..writeln('      direction : output ;')
      ..writeln('      function : "$function" ;')
      ..writeln('      related_power_pin : VPWR ;')
      ..writeln('      related_ground_pin : VGND ;');
    for (final related in const <String>['A', 'B']) {
      b
        ..writeln('      timing () {')
        ..writeln('        related_pin : "$related" ;')
        ..writeln('        cell_rise (delay_template_7x7) {')
        ..write(table)
        ..writeln('        }')
        ..writeln('        cell_fall (delay_template_7x7) {')
        ..write(table)
        ..writeln('        }')
        ..writeln('      }');
    }
    b
      ..writeln('    }')
      ..writeln('  }');
  }
  b.writeln('}');
  return b.toString();
}

/// A bound on the checks over two corners of a large library, one of them
/// gzipped, so a reader or a comparison that went quadratic fails here.
///
/// Measured on the development Mac (Apple silicon): two corners of 6,000
/// cells, 16.8 MB each uncompressed, in 2.1 s. The bound is many times that
/// so a shared CI runner never flakes on it, and still far below what a
/// quadratic cell comparison (36 million pairs per corner) would take.
/// Linux CI is the authority on the number; the test prints its own.
void main() {
  test('two corners of a large generated library, one .lib.gz', () {
    final dir = Directory.systemTemp.createTempSync('liberty_perf_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final tt = p.join(dir.path, 'big_tt.lib.gz');
    final ss = p.join(dir.path, 'big_ss.lib');
    final ttText = _library('big_tt', planted: false);
    File(tt).writeAsBytesSync(gzip.encode(ttText.codeUnits));
    File(ss).writeAsStringSync(_library('big_ss', planted: true));
    expect(ttText.length, greaterThan(15 * 1024 * 1024));

    final watch = Stopwatch()..start();
    final findings = checkLibertyGroups(<String, List<String>>{
      'default': <String>[tt, ss],
    });
    watch.stop();
    // Printed so a CI log records the measurement the bound is against.
    // ignore: avoid_print
    print(
      'liberty checks: 2 x $_cells cells, '
      '${(ttText.length / (1024 * 1024)).toStringAsFixed(1)} MB each, '
      '${watch.elapsedMilliseconds} ms',
    );

    // The one planted difference, and nothing else.
    expect(findings, hasLength(1));
    expect(findings.single.ruleId, LibertyRules.pinMismatch);
    expect(findings.single.cell, 'C${_cells - 1}');
    expect(findings.single.place.file, ss);
    expect(watch.elapsed, lessThan(const Duration(seconds: 30)));
  });
}
