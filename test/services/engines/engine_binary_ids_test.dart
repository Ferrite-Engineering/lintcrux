// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_args_parser.dart';
import 'package:lintcrux/services/engines/default_engine_registry.dart';
import 'package:lintcrux/services/engines/engine_binary_ids.dart';

void main() {
  test('CDC runs the Yosys binary', () {
    expect(binaryEngineIdFor('cdc'), 'yosys');
    expect(hasOwnBinary('cdc'), isFalse);
  });

  test('every other engine runs its own binary', () {
    for (final id in <String>['verilator', 'verible', 'slang', 'yosys']) {
      expect(binaryEngineIdFor(id), id);
      expect(hasOwnBinary(id), isTrue);
    }
  });

  test('every shipped engine binary has a --<id>-path flag', () {
    // The headless hint for a missing engine names --<binary id>-path, so
    // the flag list must cover exactly the binaries the registry runs. A
    // plugin engine's setting names a plugin file, not a program: its flag
    // is --checkrtl-plugin. An engine that starts no program (liberty) has
    // no flag at all.
    final registry = defaultEngineRegistry();
    final binaryIds = <String>{
      for (final e in registry.engines)
        if (e.capabilities.pluginOf == null && !startsNoProgram(e.id))
          binaryEngineIdFor(e.id),
    };
    expect(startsNoProgram('liberty'), isTrue);
    expect(hasOwnBinary('liberty'), isFalse);
    expect(CliArgsParser.binaryPathEngineIds.toSet(), binaryIds);
    final plugins = <String>[
      for (final e in registry.engines)
        if (e.capabilities.pluginOf != null) e.id,
    ];
    expect(plugins, <String>['checkrtl']);
    expect(
      CliArgsParser()
          .parse(const <String>[
            '--${CliArgsParser.kCheckrtlPluginOption}',
            '/p/checkrtl.so',
          ])
          .args!
          .engineBinaryPaths,
      <String, String>{'checkrtl': '/p/checkrtl.so'},
    );
  });

  test('checkrtl has its own binary setting: its plugin file', () {
    expect(binaryEngineIdFor('checkrtl'), 'checkrtl');
    expect(hasOwnBinary('checkrtl'), isTrue);
  });
}
