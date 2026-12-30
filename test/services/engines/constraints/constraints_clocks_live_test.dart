// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/constraints/constraints_engine.dart';
import 'package:path/path.dart' as p;

// The constraints engine over a real Yosys with the clock fixtures of
// test/fixtures/constraints_clocks: the netlist the clock checks read is the
// one Yosys writes for the RTL, not the recorded one. The expectations are
// read off each fixture's RTL and constraint file by hand (the comment beside
// each case in the RTL), written before the engine ran.

const _fixtures = 'test/fixtures/constraints_clocks';

Future<List<String>> _run({
  required String top,
  required List<String> sources,
  required String constraints,
}) async {
  final dir = Directory.systemTemp.createTempSync('constraints_clocks_live_');
  addTearDown(() => dir.deleteSync(recursive: true));
  String copy(String name) =>
      File(p.join(_fixtures, name)).copySync(p.join(dir.path, name)).path;
  final files = [for (final s in sources) copy(s)];
  final violations = await ConstraintsEngine()
      .run(
        LintRunRequest(
          sourceFiles: files,
          binary: const EngineBinaryConfig.system(),
          language: HdlLanguage.systemVerilog,
          topModule: top,
          projectRoot: dir.path,
          constraintFiles: [copy(constraints)],
        ),
      )
      .toList();
  return [
    for (final v in violations)
      '${v.ruleId}|${p.basename(v.location.file)}|${v.location.line}',
  ]..sort();
}

void main() {
  test(
    'i60_clocks.sv with i60_clocks.sdc: k1 to k5 reported, k6 silent',
    () async {
      expect(
        await _run(
          top: 'i60_clocks',
          sources: ['xilinx_bb.v', 'i60_clocks.sv'],
          constraints: 'i60_clocks.sdc',
        ),
        [
          // k4: the fabric multiplexer, `assign cmux = ...` on line 27.
          'constraints/clock-mux-in-fabric|i60_clocks.sv|27',
          // k3: input I1 (mii_clk) of the BUFGMUX instance on line 21.
          'constraints/clock-mux-unclocked-input|i60_clocks.sv|21',
          // No set_input_delay or set_output_delay in the SDC.
          'constraints/missing-io-delay|i60_clocks.sdc|1',
          // k2: the flop on clk_c, line 17.
          'constraints/no-clock|i60_clocks.sv|17',
          // k1: the flop on the undriven nclk, line 14.
          'constraints/undriven-clock|i60_clocks.sv|14',
          // k5: create_clock on clk_ghost, line 4 of the SDC.
          'constraints/unknown-port|i60_clocks.sdc|4',
        ],
      );
    },
    skip: _yosysOnPath() ? false : 'yosys not on PATH',
  );

  test(
    'mii_clocks.sv with mii_clocks.xdc: the four MII TX clock pins and the '
    'BUFGMUX between two clocks',
    () async {
      expect(
        await _run(
          top: 'mii_clocks',
          sources: ['xilinx_bb.v', 'mii_clocks.sv'],
          constraints: 'mii_clocks.xdc',
        ),
        [
          'constraints/clock-mux-unclocked-input|mii_clocks.sv|17',
          'constraints/clock-mux-unclocked-input|mii_clocks.sv|17',
          'constraints/clock-mux-unclocked-input|mii_clocks.sv|18',
          'constraints/clock-mux-unclocked-input|mii_clocks.sv|18',
          'constraints/clock-mux-unconstrained|mii_clocks.sv|25',
          'constraints/missing-io-delay|mii_clocks.xdc|1',
        ],
      );
    },
    skip: _yosysOnPath() ? false : 'yosys not on PATH',
  );
}

bool _yosysOnPath() {
  final pathVar = Platform.environment['PATH'] ?? '';
  final exe = Platform.isWindows ? 'yosys.exe' : 'yosys';
  for (final d in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (d.isEmpty) continue;
    if (File(p.join(d, exe)).existsSync()) return true;
  }
  return false;
}
