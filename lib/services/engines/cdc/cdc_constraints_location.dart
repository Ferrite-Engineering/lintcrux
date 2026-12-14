// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/engine_language_router.dart';
import 'package:path/path.dart' as p;

/// The file name a CDC constraints file has.
const String kCdcConstraintsFileName = 'cdc.yaml';

/// Where the CDC constraints file of a run over [cdcSources] is: beside the
/// first of them. [cdcSources] are the sources the CDC engine receives, in
/// order (its request's `sourceFiles`, Verilog and SystemVerilog only).
/// `null` for an empty list.
///
/// The one rule every caller uses: the engine that reads the file, and each
/// notice that says it was not applied, so a notice names exactly the file
/// the engine would have read.
String? cdcConstraintsPathFor(List<String> cdcSources) {
  if (cdcSources.isEmpty) return null;
  return p.join(p.dirname(cdcSources.first), kCdcConstraintsFileName);
}

/// [cdcConstraintsPathFor] for a whole [project]: its sources routed as the
/// run routes them to the CDC engine (a VHDL source never reaches it), each
/// resolved against the project root as the run resolves it.
String? cdcConstraintsPathForProject(LintProject project) {
  final selection = const EngineLanguageRouter()
      .computeRouting(project: project, engines: <CdcEngine>[CdcEngine()])
      .selectionFor('cdc');
  return cdcConstraintsPathFor(<String>[
    for (final path in selection?.sourcesUsed ?? const <String>[])
      if (p.isAbsolute(path))
        path
      else
        p.normalize(p.join(project.rootPath, path)),
  ]);
}
