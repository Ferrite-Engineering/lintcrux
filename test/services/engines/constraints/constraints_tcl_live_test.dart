// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/constraints/constraints_engine.dart';
import 'package:path/path.dart' as p;

// The engine over a real Yosys with an XDC: the netlist the design check
// reads is the one Yosys writes, not a hand-written one. The expectations are
// read off the RTL and the XDC below by hand.

const _rtl = '''
module sub(input clk, input [1:0] d, output reg [1:0] q);
  always @(posedge clk) q <= d;
endmodule

module top(input clk, input en, input [1:0] din, output [1:0] dout, output y);
  wire a, b;
  assign a = en & b;
  assign b = ~a;
  assign y = b;
  sub u_sub(.clk(clk), .d(din), .q(dout));
endmodule
''';

// Line 5: q is a register in u_sub, so Vivado names its cells q_reg[0] and
//         q_reg[1]: found with -hierarchical.
// Line 6: a flip-flop pin of one of them: found.
// Line 7: u_sub has no net named missing.
// y has no set_output_delay; clk is the clock's source.
const _xdc = '''
create_clock -period 10 [get_ports clk]
set_input_delay -clock clk 1 [get_ports {en din[*]}]
set_output_delay -clock clk 1 [get_ports dout*]
## a comment
set_false_path -to [get_cells -hierarchical q_reg*]
set_false_path -to [get_pins u_sub/q_reg[1]/D]
set_false_path -from [get_nets u_sub/missing]
''';

// A register copied to a port by `assign`, a memory, and an instance port
// declared [8:1]. Vivado names the cells r_reg, state_reg[0..1] and mem_reg
// (or mem_reg_0_15_0_5 and so on), and the pins u_sub/d[1] to u_sub/d[8].
// Yosys gives out the bits of r and bus the bits of state, keeps mem only as
// a memory, and writes d with offset 1.
const _rtl2 = '''
module sub(input clk, input [8:1] d, output reg [7:0] q);
  always @(posedge clk) q <= d;
endmodule

module top(input clk, input din, input [3:0] addr, input [7:0] wdata,
           input we, output out, output [1:0] bus, output [7:0] rdata,
           output [7:0] sq);
  reg r;
  reg [1:0] state;
  reg [7:0] mem [0:15];
  reg [7:0] rd;
  always @(posedge clk) begin
    r <= din;
    state <= {state[0], din};
    if (we) mem[addr] <= wdata;
    rd <= mem[addr];
  end
  assign out = r;
  assign bus = state;
  assign rdata = rd;
  sub u_sub(.clk(clk), .d(wdata), .q(sq));
endmodule
''';

// Lines 4 to 7 name objects the design has; line 8 names one it does not.
const _xdc2 = '''
create_clock -period 10 [get_ports clk]
set_input_delay -clock clk 1 [all_inputs]
set_output_delay -clock clk 1 [all_outputs]
set_property ASYNC_REG TRUE [get_cells r_reg]
set_property ASYNC_REG TRUE [get_cells {state_reg[0]}]
set_false_path -to [get_cells mem_reg*]
set_false_path -to [get_pins {u_sub/d[8]}]
set_false_path -to [get_cells nothing_reg]
''';

Future<List<String>> _run(String rtl, String constraints) async {
  final dir = Directory.systemTemp.createTempSync('constraints_tcl_live_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final top = p.join(dir.path, 'top.v');
  File(top).writeAsStringSync(rtl);
  final xdc = p.join(dir.path, 'board.xdc');
  File(xdc).writeAsStringSync(constraints);
  final violations = await ConstraintsEngine()
      .run(
        LintRunRequest(
          sourceFiles: [top],
          binary: const EngineBinaryConfig.system(),
          language: HdlLanguage.verilog,
          topModule: 'top',
          projectRoot: dir.path,
          constraintFiles: [xdc],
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
    'an XDC over a real netlist: a register behind an assign, a memory and '
    'an [8:1] instance port are found',
    () async {
      expect(await _run(_rtl2, _xdc2), [
        'constraints/object-not-found|board.xdc|8',
      ]);
    },
    skip: _yosysOnPath() ? false : 'yosys not on PATH',
  );

  test(
    'an XDC over a real netlist: a missing net, a port with no delay, and '
    'the loop through a and b',
    () async {
      final dir = Directory.systemTemp.createTempSync('constraints_tcl_live_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final top = p.join(dir.path, 'top.v');
      File(top).writeAsStringSync(_rtl);
      final xdc = p.join(dir.path, 'board.xdc');
      File(xdc).writeAsStringSync(_xdc);

      final violations = await ConstraintsEngine()
          .run(
            LintRunRequest(
              sourceFiles: [top],
              binary: const EngineBinaryConfig.system(),
              language: HdlLanguage.verilog,
              topModule: 'top',
              projectRoot: dir.path,
              constraintFiles: [xdc],
            ),
          )
          .toList();

      final got = [
        for (final v in violations)
          '${v.ruleId}|${p.basename(v.location.file)}|${v.location.line}',
      ]..sort();
      expect(got, [
        'constraints/combinational-loop|top.v|7',
        'constraints/missing-io-delay|board.xdc|1',
        'constraints/object-not-found|board.xdc|7',
      ]);
      final loop = violations.singleWhere(
        (v) => v.ruleId == 'constraints/combinational-loop',
      );
      expect(loop.message, contains('`a`'));
      expect(loop.message, contains('`b`'));
      final delay = violations.singleWhere(
        (v) => v.ruleId == 'constraints/missing-io-delay',
      );
      expect(delay.message, '1 output port has no set_output_delay: `y`.');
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
