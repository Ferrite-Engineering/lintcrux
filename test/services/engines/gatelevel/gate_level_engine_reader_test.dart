// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_engine.dart';
import 'package:path/path.dart' as p;

import 'gate_level_fixture_support.dart';

// How the gatelevel engine reads the sources of a run that names Liberty
// files: as the other Yosys engines do, so an RTL project with a Liberty
// file elaborates here wherever it elaborates for them. SystemVerilog goes
// through yosys-slang when the Yosys has it, a Verilog-only netlist keeps
// the built-in reader, and VHDL is lowered with ghdl rather than dropped.
// A Yosys and ghdl stand-in; the live runs are in
// gate_level_rtl_live_test.dart.

/// Answers the slang probe, lowers VHDL as ghdl would, records the Yosys
/// script and the slang command file, and writes [json] where the script
/// asks or fails with [stderr].
class _FakeTools implements ProcessRunner {
  _FakeTools({required this.slang, this.json, this.stderr = ''});

  final bool slang;
  final String? json;
  final String stderr;

  int slangProbes = 0;
  List<String>? ghdlArguments;
  String? script;
  String? commandFile;

  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    Future<void>? cancelSignal,
    String? stdoutFilePath,
    void Function(String line)? onStderrLine,
  }) async {
    if (arguments.contains('help read_slang')) {
      slangProbes++;
      return ProcessRunResult(
        exitCode: 0,
        stdout: slang
            ? '    read_slang [options] <sources>\n'
            : 'ERROR: No such command or cell type: read_slang\n',
        stderr: '',
      );
    }
    if (arguments.isNotEmpty && arguments.first == '--synth') {
      ghdlArguments = arguments;
      File(stdoutFilePath!).writeAsStringSync(
        'module top(input a, output y);\n  assign y = a;\nendmodule\n',
      );
      return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
    }
    final s = arguments.last;
    script = s;
    final f = RegExp(r'read_slang -f ([^\s;]+)').firstMatch(s);
    if (f != null) commandFile = File(f.group(1)!).readAsStringSync();
    final out = RegExp('write_json "([^"]+)"').firstMatch(s);
    if (json != null && out != null) {
      File(out.group(1)!).writeAsStringSync(json!);
      return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
    }
    return ProcessRunResult(exitCode: 1, stdout: '', stderr: stderr);
  }
}

/// An elaborated RTL design: one module, no cell of any Liberty file.
final String _rtlNetlist = jsonEncode(<String, Object?>{
  'creator': 'hand-written',
  'modules': <String, Object?>{
    'top': <String, Object?>{
      'attributes': <String, Object?>{
        'top': '00000000000000000000000000000001',
      },
      'ports': <String, Object?>{},
      'cells': <String, Object?>{
        r'$and$top.sv:9$1': <String, Object?>{
          'hide_name': 1,
          'type': r'$and',
          'attributes': <String, Object?>{'src': 'top.sv:9.10-9.15'},
          'connections': <String, Object?>{
            'A': <Object>[2],
            'B': <Object>['1'],
            'Y': <Object>[3],
          },
        },
      },
      'netnames': <String, Object?>{},
    },
  },
});

void main() {
  late Directory temp;
  late String root;
  late String top;
  late String pkg;
  late String netlist;
  late String vhdl;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp = Directory.systemTemp.createTempSync('gatelevel-reader-');
    root = p.join(temp.path, 'project');
    top = p.join(root, 'rtl', 'top.sv');
    pkg = p.join(root, 'rtl', 'types_pkg.sv');
    netlist = p.join(root, 'net', 'top.v');
    vhdl = p.join(root, 'rtl', 'top.vhd');
    File(top)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'module top\n  import types_pkg::*;\n(input logic a);\nendmodule\n',
      );
    File(pkg).writeAsStringSync(
      'package types_pkg;\n  typedef logic [7:0] byte_t;\nendpackage\n',
    );
    File(netlist)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'module top(input a, output y);\n  INV u (.A(a), .Y(y));\nendmodule\n',
      );
    File(vhdl).writeAsStringSync(
      'entity top is port (a : in bit; y : out bit); end;\n'
      'architecture rtl of top is begin y <= a; end;\n',
    );
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  LintRunRequest request(List<String> sources) => LintRunRequest(
    sourceFiles: sources,
    sourceLanguages: <String, HdlLanguage>{
      for (final s in sources)
        s: switch (p.extension(s)) {
          '.sv' => HdlLanguage.systemVerilog,
          '.vhd' => HdlLanguage.vhdl,
          _ => HdlLanguage.verilog,
        },
    },
    binary: const EngineBinaryConfig.system(),
    language: HdlLanguage.mixed,
    topModule: 'top',
    projectRoot: root,
    libertyGroups: <String, List<String>>{
      'default': <String>[p.absolute(gateLevelFixture('cells.lib'))],
    },
  );

  Future<List<Violation>> run(_FakeTools tools, LintRunRequest request) =>
      GateLevelEngine(
        processRunner: tools,
        tempDirectory: temp,
      ).run(request).toList();

  test('SystemVerilog RTL is read with yosys-slang when the Yosys has it, '
      'after the Liberty cells, and gives no finding', () async {
    final tools = _FakeTools(slang: true, json: _rtlNetlist);
    final violations = await run(tools, request([pkg, top]));
    expect(violations, isEmpty);
    final script = tools.script!;
    expect(script, contains('read_slang -f '));
    expect(script, isNot(contains('read_verilog')));
    expect(
      script.indexOf('read_liberty -lib'),
      lessThan(script.indexOf('read_slang')),
    );
    final lines = LineSplitter.split(tools.commandFile!).toList();
    expect(lines, contains('--ignore-assertions'));
    expect(lines, containsAllInOrder(<String>['"$pkg"', '"$top"']));
  });

  test('without yosys-slang, SystemVerilog falls back to read_verilog -sv, '
      'and a failure says what was missing', () async {
    final tools = _FakeTools(
      slang: false,
      stderr: "ERROR: syntax error, unexpected '::'",
    );
    final violations = await run(tools, request([pkg, top]));
    expect(tools.script, contains('read_verilog -sv'));
    expect(tools.script, isNot(contains('read_slang')));
    final v = violations.single;
    expect(v.ruleId, 'gatelevel/elaboration-failed');
    expect(v.raw[Violation.analysisFailedKey], isTrue);
    expect(v.message, contains("unexpected '::'"));
    expect(v.message, contains('no yosys-slang'));
  });

  test('a Verilog-only netlist keeps the built-in reader and never probes, '
      'and its failure carries no slang note', () async {
    final tools = _FakeTools(slang: true, stderr: 'ERROR: stop here');
    final violations = await run(tools, request([netlist]));
    expect(tools.slangProbes, 0);
    expect(tools.script, contains('read_verilog'));
    expect(tools.script, isNot(contains('read_slang')));
    expect(violations.single.message, isNot(contains('yosys-slang')));
  });

  test('a VHDL source is lowered with ghdl and read, never dropped', () async {
    final tools = _FakeTools(slang: false, json: _rtlNetlist);
    final violations = await run(tools, request([vhdl]));
    expect(violations, isEmpty);
    expect(tools.ghdlArguments, contains(vhdl));
    expect(tools.ghdlArguments, containsAllInOrder(<String>['-e', 'top']));
    expect(tools.script, contains('read_verilog'));
  });
}
