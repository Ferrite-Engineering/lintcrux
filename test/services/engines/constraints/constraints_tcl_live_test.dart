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

void main() {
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
