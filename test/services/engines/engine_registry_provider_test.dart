// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/constraints/constraints_engine.dart';
import 'package:lintcrux/services/engines/engine_registry_provider.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_engine.dart';
import 'package:lintcrux/services/engines/ghdl/ghdl_engine.dart';
import 'package:lintcrux/services/engines/liberty/liberty_engine.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:lintcrux/services/engines/slang/slang_engine.dart';
import 'package:lintcrux/services/engines/svlint/svlint_engine.dart';
import 'package:lintcrux/services/engines/verible/verible_engine.dart';
import 'package:lintcrux/services/engines/verilator/verilator_engine.dart';
import 'package:lintcrux/services/engines/yosys/yosys_check_engine.dart';

void main() {
  group('engineRegistryProvider', () {
    test('default binding registers Verilator, Verible, Slang, '
        'Yosys, GHDL, Svlint, CDC, Constraints, checkrtl, Netlist, '
        'Liberty and Gate-level', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final registry = container.read(engineRegistryProvider);
      expect(registry.engineIds, [
        'verilator',
        'verible',
        'slang',
        'yosys',
        'ghdl',
        'svlint',
        'cdc',
        'constraints',
        'checkrtl',
        'netlist',
        'liberty',
        'gatelevel',
      ]);
      expect(registry.get('verilator'), isA<VerilatorEngine>());
      expect(registry.get('verible'), isA<VeribleEngine>());
      expect(registry.get('slang'), isA<SlangEngine>());
      expect(registry.get('yosys'), isA<YosysCheckEngine>());
      expect(registry.get('ghdl'), isA<GhdlEngine>());
      expect(registry.get('svlint'), isA<SvlintEngine>());
      expect(registry.get('cdc'), isA<CdcEngine>());
      expect(registry.get('constraints'), isA<ConstraintsEngine>());
      expect(registry.get('checkrtl'), isA<CheckrtlEngine>());
      expect(registry.get('netlist'), isA<NetlistEngine>());
      expect(registry.get('liberty'), isA<LibertyEngine>());
      expect(registry.get('gatelevel'), isA<GateLevelEngine>());
    });
  });
}
