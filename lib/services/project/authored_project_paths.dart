// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

/// What the desktop app writes into a `.lintcrux` file it creates or adds
/// to: paths a teammate on another machine, or another operating system,
/// reads back as the same files.
library;

import 'package:lintcrux/core/util/portable_path.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/services/project/project_path_resolver.dart';
import 'package:path/path.dart' as p;

/// The project file extension New Project adds when the save dialog left it
/// off.
const String kLintcruxProjectExtension = '.lintcrux';

/// The `.lintcrux` file New Project writes at [pickedPath] (the extension
/// added when missing), and the project it holds.
///
/// The root is written as `.`, the project file's own folder, never as an
/// absolute path: [resolveProjectPaths] anchors a relative root at the
/// folder the file is opened from, so a project committed to a repository
/// opens with the checkout's folder as its root on every machine, instead of
/// pointing at the folder of the person who created it.
({String path, LintProject project}) newProjectFile(String pickedPath) {
  final path = pickedPath.endsWith(kLintcruxProjectExtension)
      ? pickedPath
      : '$pickedPath$kLintcruxProjectExtension';
  return (
    path: path,
    project: LintProject(name: p.basenameWithoutExtension(path), rootPath: '.'),
  );
}

/// The authored entries of a project in [projectDir] after adding
/// [pickedAbsolute], in order: [authored] first, then each picked file it
/// does not already name.
///
/// Entries are compared by the file they name, not by their spelling. A
/// project saved on Windows by an earlier version spells an entry
/// `rtl\top.sv`; picking `rtl/top.sv` again does not list the file twice.
/// The older entry is rewritten in place to the form a new one is written in
/// ([portableProjectEntry]: relative, `/`-separated), so the next save
/// normalizes it. Entries no picked file names are left exactly as authored.
///
/// [context] selects the path rules (the host's by default), so the Windows
/// and POSIX behavior can each be tested on any host.
List<String> mergeAuthoredEntries(
  List<String> authored,
  List<String> pickedAbsolute,
  String projectDir, {
  p.Context? context,
}) {
  final ctx = context ?? p.context;
  String keyOf(String entry) {
    final readable = projectEntryForReading(entry, context: ctx);
    final absolute = ctx.isAbsolute(readable)
        ? readable
        : ctx.join(projectDir, readable);
    return ctx.canonicalize(absolute);
  }

  final merged = <String>[...authored];
  final indexByKey = <String, int>{};
  for (var i = 0; i < merged.length; i++) {
    indexByKey.putIfAbsent(keyOf(merged[i]), () => i);
  }
  for (final picked in pickedAbsolute) {
    final entry = portableProjectEntry(picked, projectDir, context: ctx);
    final key = keyOf(entry);
    final existing = indexByKey[key];
    if (existing != null) {
      merged[existing] = entry;
      continue;
    }
    indexByKey[key] = merged.length;
    merged.add(entry);
  }
  return merged;
}
