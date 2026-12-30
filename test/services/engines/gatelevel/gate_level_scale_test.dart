// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_checks.dart';
import 'package:path/path.dart' as p;

import 'gate_level_fixture_support.dart';

/// Cells in the generated netlist.
const int _cells = 1000000;

/// Every this many cells, one planted defect of each kind below.
const int _every = 100000;

/// Writes a flattened Yosys-shaped netlist of [_cells] cells over the
/// fixture library to [path], a chunk at a time: a chain of NAND2 and INV
/// cells, each fed by the one before, with a floating input, an input tied
/// to 1 and an input on the VPWR port planted every [_every] cells, and the
/// net names after the cells as Yosys writes them.
void _writeNetlist(String path) {
  final out = File(path).openSync(mode: FileMode.write);
  final b = StringBuffer();
  void flush() {
    out.writeStringSync(b.toString());
    b.clear();
  }

  b.write(
    '{"creator":"generated","modules":{'
    '"INV":{"attributes":{"blackbox":"00000000000000000000000000000001"},'
    '"ports":{"A":{"direction":"input","bits":[2]},'
    '"Y":{"direction":"output","bits":[3]}},"cells":{},"netnames":{}},'
    '"top":{"attributes":{"top":"00000000000000000000000000000001",'
    '"src":"gen.v:1.1-9.10"},'
    '"ports":{"VPWR":{"direction":"input","bits":[2]},'
    '"a":{"direction":"input","bits":[3]}},"cells":{',
  );
  for (var i = 0; i < _cells; i++) {
    final input = i + 3;
    final output = i + 4;
    final String a;
    if (i % _every == 1) {
      a = '[]';
    } else if (i % _every == 2) {
      a = '["1"]';
    } else if (i % _every == 3) {
      a = '[2]';
    } else {
      a = '[$input]';
    }
    if (i > 0) b.write(',');
    if (i.isEven) {
      b.write(
        '"u_core.u_blk${i ~/ 1000}.g$i":{"hide_name":0,"type":"NAND2",'
        '"parameters":{},"attributes":{"module_not_derived":'
        '"00000000000000000000000000000001","src":"gen.v:${i + 10}.3-${i + 10}.40"},'
        '"port_directions":{"A":"input","B":"input","Y":"output"},'
        '"connections":{"A":$a,"B":[3],"Y":[$output]}}',
      );
    } else {
      b.write(
        '"u_core.u_blk${i ~/ 1000}.g$i":{"hide_name":0,"type":"INV",'
        '"parameters":{},"attributes":{"src":"gen.v:${i + 10}.3-${i + 10}.30"},'
        '"port_directions":{"A":"input","Y":"output"},'
        '"connections":{"A":$a,"Y":[$output]}}',
      );
    }
    if (b.length > 1 << 20) flush();
  }
  b.write(
    '},"netnames":{"VPWR":{"hide_name":0,"bits":[2],"attributes":{}},'
    '"a":{"hide_name":0,"bits":[3],"attributes":{}}',
  );
  for (var i = 0; i < _cells; i++) {
    b.write(',"n$i":{"hide_name":0,"bits":[${i + 4}],"attributes":{}}');
    if (b.length > 1 << 20) flush();
  }
  b.write('}}}}');
  flush();
  out.closeSync();
}

/// The bound on the checks over a generated flat netlist of a million cells
/// (gate-level netlists run to millions of cells): the document is
/// streamed, so time grows with its size and memory does not.
///
/// Measured on the development Mac (Apple silicon): 1,000,000 cells, 288 MB
/// of JSON, both passes in 3.5 s, with the process's resident memory up by
/// 6 MB while they ran (the document is never held, and per cell only its
/// findings are kept). The bounds are many times that so a shared CI runner
/// does not flake, and still below what decoding the document whole would
/// need (several times its 288 MB). Linux CI is the authority; the test
/// prints its own numbers.
void main() {
  test('a generated flat netlist of a million cells, within time and memory '
      'bounds', () async {
    final dir = Directory.systemTemp.createTempSync('gatelevel_scale_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = p.join(dir.path, 'million.json');
    _writeNetlist(path);
    final bytes = File(path).lengthSync();
    expect(bytes, greaterThan(150 * 1024 * 1024));

    final library = fixtureLibrary();
    final before = ProcessInfo.currentRss;
    var peak = before;
    final sampler = Timer.periodic(const Duration(milliseconds: 20), (_) {
      final now = ProcessInfo.currentRss;
      if (now > peak) peak = now;
    });
    final watch = Stopwatch()..start();
    final findings = await Isolate.run(
      () => checkGateLevelNetlist(
        read: readJsonFile(path),
        library: library,
        inputs: GateLevelInputs(),
        topModule: 'top',
      ),
    );
    watch.stop();
    sampler.cancel();
    final grewMb = (peak - before) / (1024 * 1024);
    // Printed so a CI log records the measurement the bounds are against.
    // ignore: avoid_print
    print(
      'gatelevel scale: $_cells cells, '
      '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB, '
      '${watch.elapsedMilliseconds} ms, RSS +${grewMb.toStringAsFixed(0)} MB',
    );

    // Ten of each planted defect, and nothing else.
    final byRule = <String, int>{};
    for (final f in findings) {
      byRule[f.ruleId] = (byRule[f.ruleId] ?? 0) + 1;
    }
    const planted = _cells ~/ _every;
    expect(byRule, <String, int>{
      GateLevelRules.floatingInput: planted,
      GateLevelRules.inputTiedToConstant: planted,
      GateLevelRules.inputTiedToSupplyNet: planted,
    });
    expect(findings.first.instance, startsWith('u_core.u_blk0.g'));

    expect(watch.elapsed, lessThan(const Duration(seconds: 60)));
    expect(grewMb, lessThan(256));
    // Writing the document and both passes, safely above the 60 s bound the
    // test checks, so the runner's default timeout never decides it.
  }, timeout: const Timeout(Duration(minutes: 3)));
}
