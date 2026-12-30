// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

/// Engines that have no binary of their own and run another engine's.
///
/// CDC is LintCrux's own analysis over a Yosys-elaborated netlist: the only
/// process it starts is `yosys`. Its binary therefore comes from the Yosys
/// binary settings — Settings > Engines > Yosys check, and `--yosys-path` —
/// rather than from a CDC setting that would have to be kept in step with
/// Yosys by hand. The constraints engine reads its top module's ports from the
/// same Yosys elaboration and shares the binary the same way, as do the
/// netlist engine, whose rules read the netlist that elaboration writes, and
/// the gatelevel engine, which reads a gate-level netlist over Liberty cells.
const Map<String, String> _kSharedBinaryEngineIds = <String, String>{
  'cdc': 'yosys',
  'constraints': 'yosys',
  'netlist': 'yosys',
  'gatelevel': 'yosys',
};

/// The engine id whose binary configuration [engineId] runs with.
///
/// Identity for every engine that starts its own tool.
String binaryEngineIdFor(String engineId) =>
    _kSharedBinaryEngineIds[engineId] ?? engineId;

/// Engines that start no program at all: the `liberty` engine's checks are
/// Dart over the Liberty reader.
const Set<String> _kNoBinaryEngineIds = <String>{'liberty'};

/// Whether [engineId] has a binary configuration of its own.
///
/// Settings > Engines shows a binary row only for these, so a user is never
/// offered a path that the engine does not read.
bool hasOwnBinary(String engineId) =>
    binaryEngineIdFor(engineId) == engineId && !startsNoProgram(engineId);

/// Whether [engineId] starts no program at all, its own or another
/// engine's: it has no binary setting and no `--<id>-path` flag.
bool startsNoProgram(String engineId) => _kNoBinaryEngineIds.contains(engineId);
