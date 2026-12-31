// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// RTL projects that name a Liberty file meet the gatelevel engine, which
// runs whenever a run names Liberty files and sources. RTL has no Liberty
// cell instance, so the answer for each is no finding at all, and in
// particular no `gatelevel/elaboration-failed`: the engine reads the sources
// the way the yosys, cdc and netlist engines do. Expected values come from
// the designs: neither instantiates a cell of `cells.lib`.
//
// - A VHDL design (test/fixtures/projects/vhdl/basic_warnings/), lowered with
//   ghdl: needs `yosys` and `ghdl` on PATH, as the Linux CI leg has.
// - A SystemVerilog package design (test/fixtures/systemverilog/
//   cdc_packages/), read with yosys-slang: needs the OSS CAD Suite's Yosys
//   (OSS_CAD_SUITE, or on PATH), tagged `oss-cad-live` as the other slang
//   live tests are.

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_engine.dart';
import 'package:path/path.dart' as p;

import 'gate_level_fixture_support.dart';

String? _onPath(String name) {
  final exe = Platform.isWindows ? '$name.exe' : name;
  final pathVar = Platform.environment['PATH'] ?? '';
  for (final d in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (d.isEmpty) continue;
    final candidate = p.join(d, exe);
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// The suite's Yosys: OSS_CAD_SUITE/bin/yosys, else the `yosys` on PATH.
String? _suiteYosys() {
  final suite = Platform.environment['OSS_CAD_SUITE'];
  if (suite != null && suite.isNotEmpty) {
    final candidate = p.join(
      suite,
      'bin',
      Platform.isWindows ? 'yosys.exe' : 'yosys',
    );
    return File(candidate).existsSync() ? candidate : null;
  }
  return _onPath('yosys');
}

LintRunRequest _request({
  required String yosys,
  required List<String> sources,
  required HdlLanguage language,
  required String top,
}) => LintRunRequest(
  sourceFiles: sources,
  sourceLanguages: <String, HdlLanguage>{for (final s in sources) s: language},
  binary: EngineBinaryConfig(source: EngineBinarySource.custom, path: yosys),
  language: language,
  topModule: top,
  projectRoot: p.dirname(sources.first),
  libertyGroups: <String, List<String>>{
    'default': <String>[p.absolute(gateLevelFixture('cells.lib'))],
  },
);

void main() {
  setUp(YosysAvailabilityService.resetSlangProbeCacheForTesting);

  test(
    'a VHDL design with a Liberty file gives no gatelevel finding',
    () async {
      final yosys = _onPath('yosys');
      if (yosys == null || _onPath('ghdl') == null) {
        markTestSkipped('yosys and ghdl are not both on PATH');
        return;
      }
      final design = p.absolute(
        'test/fixtures/projects/vhdl/basic_warnings/design.vhd',
      );
      final violations = await GateLevelEngine()
          .run(
            _request(
              yosys: yosys,
              sources: <String>[design],
              language: HdlLanguage.vhdl,
              top: 'design',
            ),
          )
          .toList();
      expect(violations, isEmpty, reason: violations.join('\n'));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'a SystemVerilog package design with a Liberty file, read with '
    'yosys-slang, gives no gatelevel finding',
    () async {
      final yosys = _suiteYosys();
      if (yosys == null ||
          !await YosysAvailabilityService(
            executableNameOverride: yosys,
          ).probeSlang()) {
        markTestSkipped(
          'no Yosys with yosys-slang; set OSS_CAD_SUITE or put the OSS CAD '
          'Suite on PATH',
        );
        return;
      }
      const fixture = 'test/fixtures/systemverilog/cdc_packages';
      final violations = await GateLevelEngine()
          .run(
            _request(
              yosys: yosys,
              sources: <String>[
                p.absolute(fixture, 'cdc_types_pkg.sv'),
                p.absolute(fixture, 'pkg_cdc_top.sv'),
              ],
              language: HdlLanguage.systemVerilog,
              top: 'pkg_cdc_top',
            ),
          )
          .toList();
      expect(violations, isEmpty, reason: violations.join('\n'));
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
