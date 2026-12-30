// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_yosys/crux_yosys.dart' show YosysDiagnostic;
import 'package:lintcrux/domain/interfaces/checkrtl_run_extension.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/constraints/constraints_engine.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_engine.dart';
import 'package:lintcrux/services/engines/ghdl/ghdl_engine.dart';
import 'package:lintcrux/services/engines/liberty/liberty_engine.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:lintcrux/services/engines/slang/slang_engine.dart';
import 'package:lintcrux/services/engines/svlint/svlint_engine.dart';
import 'package:lintcrux/services/engines/verible/verible_engine.dart';
import 'package:lintcrux/services/engines/verilator/verilator_engine.dart';
import 'package:lintcrux/services/engines/yosys/yosys_check_engine.dart';

/// Builds the open-core [EngineRegistry] without touching Flutter.
///
/// `engineRegistryProvider` used to construct this list inline, which
/// made the *only* definition of "which engines does LintCrux ship"
/// reachable only through a Riverpod provider — and therefore only from
/// a Flutter host. The headless CI binary needs the same list and must
/// not import `flutter_riverpod`, so the list moved here and the
/// provider became a one-line wrapper.
///
/// Keeping one definition matters for the same reason
/// [EngineRunPlanner] does: if the CLI shipped a different engine set
/// from the desktop app, a project's `enabledEngineIds` would resolve
/// differently in CI than on the engineer's machine.
///
/// [onYosysDiagnostics], when supplied, receives the Yosys adapter's
/// parsed stderr diagnostics. The GUI forwards them to the Tab
/// Diagnostics drawer; the CLI passes `null` because it has no drawer
/// (the violations themselves still flow through the normal path).
/// [cdcEngine] replaces the CDC engine. This is the seam the Pro overlay uses
/// to install clock-tree tracing, `cdc.yaml` constraints, handshake
/// qualification and N-flop chains — the tier split lives in *which engine is
/// supplied*, not in a licence check inside the analysis. Open core passes
/// nothing and gets the pessimistic default: every distinct clock net is its
/// own asynchronous domain, and protection is a two-flop chain, a gray-coded
/// pointer through one, or a bus rejected for being synchronized bit by bit.
///
/// It is a whole-engine override rather than an analysis override because the
/// Pro engine's behaviour depends on the *request*: it reads `cdc.yaml` from
/// the directory holding the sources — so there is nothing to inject at
/// construction time.
///
/// [checkrtlRunExtension] is what an edition adds to every checkrtl run
/// (see [CheckrtlRunExtension]): the Pro overlay passes the project's
/// `cdc.yaml` intent to checkrtl through it. Open core passes nothing. The
/// desktop app reads it from `checkrtlRunExtensionProvider`.
EngineRegistry defaultEngineRegistry({
  void Function(List<YosysDiagnostic> diagnostics)? onYosysDiagnostics,
  LintEngine? cdcEngine,
  CheckrtlRunExtension? checkrtlRunExtension,
}) {
  return EngineRegistry(<LintEngine>[
    VerilatorEngine(outputMode: VerilatorOutputMode.auto),
    VeribleEngine(),
    SlangEngine(),
    YosysCheckEngine(onDiagnostics: onYosysDiagnostics),
    GhdlEngine(),
    SvlintEngine(),
    // Structural CDC lint. One more engine in the pipeline —
    // its findings are ordinary Violations, so waivers, trends, SARIF and
    // cross-probe need no CDC-specific code.
    cdcEngine ?? CdcEngine(),
    // Pin-constraint files against the top module's ports. Runs only when the
    // project lists constraint files.
    ConstraintsEngine(),
    // The checkrtl Yosys plugin: clock, reset and crossing rules. Off until
    // a plugin file is configured (the planner leaves it out). The project's
    // SDC files reach it as `-sdc`, so its constraint rule checks them; an
    // edition's run extension adds what it keeps beside them.
    CheckrtlEngine(runExtension: checkrtlRunExtension),
    // LintCrux's own rules over the Yosys netlist. Every rule is off by
    // default; the planner runs the engine only when the project turns one
    // on (`perEngineOptions.netlist.rules`).
    NetlistEngine(),
    // Liberty library checks, on each file and across the corners of each
    // library. Starts no program; runs only when the run names Liberty
    // files.
    LibertyEngine(),
    // Gate-level netlist checks against the run's Liberty cells (dont_use
    // instances, inputs tied straight to a constant or supply, floating
    // inputs). Runs Yosys; runs only when the run names Liberty files.
    GateLevelEngine(),
  ]);
}
