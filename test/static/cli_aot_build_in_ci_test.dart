// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Static guard: CI builds the headless CLI the way the release does.
//
// For a long time CI proved `lintcrux` only with `dart bin/lintcrux.dart
// --help` under the JIT VM. The release builds the shipped binary with
// `dart build cli`, which also runs the native build hooks (objective_c),
// so the first AOT build of every change happened on release day
// (audit S34). `tool/build_cli.sh` builds that bundle and smoke-runs the
// executable; this test pins that ci.yml runs it on every push, outside a
// comment, with nothing that lets it fail quietly.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

const _script = 'tool/build_cli.sh';

List<String> _activeLines(YamlMap step) => '${step['run'] ?? ''}'
    .split('\n')
    .map((line) => line.trim())
    .where((line) => line.isNotEmpty && !line.startsWith('#'))
    .toList();

bool _allowedToFail(YamlMap node) {
  final value = node['continue-on-error'];
  return value != null && value != false;
}

void main() {
  test('ci.yml runs $_script on push, and nothing lets it fail quietly', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync())
            as YamlMap;
    final on = workflow['on'];
    expect(
      on is YamlMap ? on.containsKey('push') : '$on'.contains('push'),
      isTrue,
      reason: 'ci.yml must run on push; this estate works direct to main.',
    );

    final callers = <(String, YamlMap, YamlMap)>[];
    for (final entry in (workflow['jobs'] as YamlMap).entries) {
      final job = entry.value as YamlMap;
      for (final step in (job['steps'] as YamlList? ?? YamlList())) {
        if (_activeLines(step as YamlMap).contains(_script)) {
          callers.add(('${entry.key}', job, step));
        }
      }
    }
    expect(
      callers,
      isNotEmpty,
      reason:
          'No CI step runs $_script. The JIT --help check does not run the '
          'native build hooks, so the shipped binary '
          'would be built for the first time on release day.',
    );
    for (final (name, job, step) in callers) {
      expect(job.containsKey('if'), isFalse, reason: 'job $name has an if:');
      expect(_allowedToFail(job), isFalse, reason: 'job $name may fail');
      expect(step.containsKey('if'), isFalse, reason: 'the step has an if:');
      expect(_allowedToFail(step), isFalse, reason: 'the step may fail');
    }
  });

  test('$_script builds with dart build cli and runs the executable', () {
    final lines = File(_script)
        .readAsLinesSync()
        .map((line) => line.trim())
        .where((line) => !line.startsWith('#'))
        .toList();
    expect(lines, contains('set -euo pipefail'));
    expect(
      lines.any(
        (l) => l.startsWith('dart build cli -t bin/lintcrux.dart'),
      ),
      isTrue,
      reason: 'The release builds the shipped binary with `dart build cli`.',
    );
    expect(lines, contains(r'"${BIN}" --version'));
    expect(lines, contains(r'"${BIN}" --help > /dev/null'));
  });
}
