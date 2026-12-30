// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:meta/meta.dart';

/// What an edition adds to one checkrtl run: extra `checkrtl` arguments,
/// files the engine writes into the run's scratch directory and names with an
/// option, and notes about the run.
///
/// The seam through which a project's intent written for another engine (a
/// constraints file beside the sources) reaches checkrtl as its own inputs,
/// such as `-waivers <file.json>`. Open core binds nothing; the engine then
/// runs as the open core documents it. `CheckrtlEngine` calls [prepare] once
/// per run, before Yosys starts.
///
/// Flutter-free: the headless binary builds the engine set with this seam
/// directly (`defaultEngineRegistry(checkrtlRunExtension: ...)`); the
/// desktop app reads it from `checkrtlRunExtensionProvider`
/// (`lib/plugins/checkrtl_run_extension_provider.dart`).
abstract interface class CheckrtlRunExtension {
  /// The inputs one run of [request] gets. Called on every run, so a licence
  /// or a file that changed since the last run takes effect on the next.
  CheckrtlRunInputs prepare(LintRunRequest request);
}

/// The inputs a [CheckrtlRunExtension] adds to one run.
@immutable
class CheckrtlRunInputs {
  /// Creates the inputs.
  const CheckrtlRunInputs({
    this.arguments = const <String>[],
    this.files = const <CheckrtlGeneratedFile>[],
    this.notes = const <Violation>[],
  });

  /// Nothing added.
  static const CheckrtlRunInputs none = CheckrtlRunInputs();

  /// `checkrtl` arguments, one per entry, placed before `-json`. An entry
  /// with white space, a double quote or `;` fails the run before Yosys
  /// starts, as the engine's own argument hook does.
  final List<String> arguments;

  /// Files the engine writes into the run's scratch directory and passes as
  /// `<option> <file>`.
  final List<CheckrtlGeneratedFile> files;

  /// Violations the run reports beside checkrtl's own findings, such as a
  /// note naming intent that could not be passed to checkrtl.
  final List<Violation> notes;

  /// Whether nothing is added.
  bool get isEmpty => arguments.isEmpty && files.isEmpty && notes.isEmpty;
}

/// One file a [CheckrtlRunExtension] has the engine write for a run.
@immutable
class CheckrtlGeneratedFile {
  /// Creates the file.
  const CheckrtlGeneratedFile({
    required this.option,
    required this.name,
    required this.contents,
  });

  /// The `checkrtl` option that names the file, e.g. `-waivers`.
  final String option;

  /// The file's base name in the run's scratch directory, e.g.
  /// `cdc-waivers.json`. A name with a path separator, white space, a double
  /// quote or `;` fails the run before Yosys starts.
  final String name;

  /// The file's text.
  final String contents;
}
