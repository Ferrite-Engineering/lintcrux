// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/custom_regex_rule.dart';
import 'package:lintcrux/domain/models/named_filter_preset.dart';
import 'package:lintcrux/domain/models/project_source_file.dart';
import 'package:meta/meta.dart';

/// A loaded LintCrux project — the in-memory form of a `.lintcrux` file.
///
/// The JSON parser and the `.lintcrux` schema versioning live in
/// `ProjectFileCodec`.
///
/// `enabledEngineIds` controls which engines run when the user hits
/// "Run All"; the per-engine binary configs are looked up out-of-band
/// via the `EngineRegistry`. `severityOverrides` maps namespaced rule
/// IDs (`"verilator/UNUSEDSIGNAL"`) to user-chosen severities for this
/// project; the override is applied at violation-construction time so
/// the [Violation.severity] field always reflects the post-override
/// value.
@immutable
class LintProject {
  /// Creates a [LintProject]. `name` and `rootPath` are required;
  /// everything else has a sensible empty default.
  const LintProject({
    required this.name,
    required this.rootPath,
    this.sourceFiles = const <String>[],
    this.includePaths = const <String>[],
    this.defines = const <String, String>{},
    this.parameters = const <String, String>{},
    this.topModule,
    this.language = HdlLanguage.systemVerilog,
    this.enabledEngineIds = const <String>[],
    this.severityOverrides = const <String, Severity>{},
    this.perEngineOptions = const <String, Map<String, Object?>>{},
    this.filterPresets = const <NamedFilterPreset>[],
    this.sourceFileLanguages = const <String, ProjectSourceFileLanguage>{},
    this.customRegexRules = const <CustomRegexRule>[],
    this.sourceFileProvenance = const <String, String>{},
    this.constraintFiles = const <String>[],
    this.testModePins = const <String, int>{},
    this.projectId,
    this.libertyFiles = const <String>[],
    this.libertyGroups = const <String, List<String>>{},
    this.dontUseCellLists = const <String>[],
    this.tieCells = const <String>[],
    this.supplyNets = const <String>[],
  });

  /// Human-readable project name. Surfaced in the title bar and the
  /// recent-projects list.
  final String name;

  /// Absolute path to the project root. Relative paths in `.lintcrux`
  /// resolve against this.
  final String rootPath;

  /// Source files passed to the engines. Order is preserved for
  /// engines that care (Verilog `define` resolution).
  final List<String> sourceFiles;

  /// `+incdir+`-style include paths.
  final List<String> includePaths;

  /// `+define+`-style preprocessor defines.
  final Map<String, String> defines;

  /// Top-level parameter overrides, name to value: the `parameters` key of
  /// the `.lintcrux` file.
  ///
  /// Passed to every engine that elaborates the design: Verilator (`-G`),
  /// Slang (`-G`) and the Yosys-based engines (`hierarchy -chparam`, or
  /// `-G` under yosys-slang). They select one configuration of a
  /// parameterised core, so CI can lint each one from the same sources.
  /// Each name is an identifier and each value a number or an identifier
  /// (see `kParameterValuePattern`). Older `.lintcrux` files load with the
  /// empty default unchanged.
  final Map<String, String> parameters;

  /// Optional top module / entity used by engines that benefit from
  /// elaboration ordering (`yosys hierarchy -top`, etc.).
  final String? topModule;

  /// Primary language of the project. `mixed` enables routing
  /// per-engine.
  final HdlLanguage language;

  /// IDs of engines enabled for this project (e.g.
  /// `['verilator', 'verible', 'slang']`). Empty == "run all
  /// registered engines that support [language]".
  final List<String> enabledEngineIds;

  /// Per-rule severity overrides, keyed by engine-namespaced rule ID.
  /// Applied at violation parse time.
  final Map<String, Severity> severityOverrides;

  /// Per-engine options bag, keyed by engine id (`"verilator"`,
  /// `"verible"`, …). Values are passed through to the matching
  /// [LintEngine] as `LintRunRequest.options`. Untyped on purpose:
  /// each engine documents its own option keys.
  final Map<String, Map<String, Object?>> perEngineOptions;

  /// Per-project saved filter presets. Committed alongside source
  /// listings so a team shares the same preset names. The user-wide
  /// preset list (when it lands in `AppSettings`) merges with this
  /// list at runtime; per-project entries win on name collision.
  final List<NamedFilterPreset> filterPresets;

  /// Per-source-file language declaration map.
  ///
  /// Keys are entries from [sourceFiles]; values are explicit language
  /// declarations. Missing keys (or keys with [ProjectSourceFileLanguage.auto])
  /// fall back to extension-based detection — see
  /// [ProjectSourceFile.resolveLanguage], which the engine router
  /// applies. Older `.lintcrux` files load with the empty default
  /// unchanged.
  final Map<String, ProjectSourceFileLanguage> sourceFileLanguages;

  /// Project-scoped custom regex rules.
  ///
  /// Empty by default; the active `CustomRuleEvaluator` (Pro-tier
  /// implementation in the Pro overlay; no-op default in open-core)
  /// evaluates these alongside built-in engine rules and emits a
  /// violation per match. Backward-compatible: existing project files
  /// without `customRegexRules` decode to an empty list.
  final List<CustomRegexRule> customRegexRules;

  /// EDAM import — which external package/core contributed each source
  /// file, keyed by entries of [sourceFiles].
  ///
  /// Populated by the FuseSoC EDAM importer with the contributing
  /// core's VLNV (`vendor:library:name:version`); empty for projects
  /// from every other origin. Lets a violation surface separate "your
  /// code" from "a dependency". Missing keys mean "origin unknown /
  /// this project" — consumers must not treat absence as an error.
  final Map<String, String> sourceFileProvenance;

  /// FPGA constraint files (pin files `.pcf`, `.lpf`, `.cst`, `.ccf`; timing
  /// files `.sdc`, `.xdc`), beside [sourceFiles] and never part of it.
  ///
  /// The `constraints` engine checks them against the elaborated design.
  /// The format follows the file extension. Older `.lintcrux` files load with
  /// the empty default unchanged.
  final List<String> constraintFiles;

  /// Test pins held at a constant during test, port name to 0 or 1: the
  /// `testModePins` key of the `.lintcrux` file (`--test-mode` adds to it
  /// for one run).
  ///
  /// The cdc engine treats each as a constant, so logic it decides (a reset
  /// synchronizer's test bypass, `rst_n_sync | test_mode`) is not logic on
  /// an asynchronous reset, and the checkrtl engine is handed each as
  /// `-testmode <port>=<value>`. An SDC `set_case_analysis` on a port holds
  /// it too, beneath this map. Older `.lintcrux` files load with the empty
  /// default unchanged.
  final Map<String, int> testModePins;

  /// The project's identity across machines: the `projectId` key of the
  /// `.lintcrux` file, or `null` when the file declares none.
  ///
  /// It travels with the project (committed beside the sources), so every
  /// checkout and every CI job sees the same string, which an absolute path
  /// never is. Anything keyed per project across machines uses it; a project
  /// without one has no cross-machine identity. Must match
  /// `kProjectIdPattern` (`project_identity.dart`).
  final String? projectId;

  /// Liberty (`.lib`, `.lib.gz`, `.liberty`, `.liberty.gz`) files, beside
  /// [sourceFiles] and never part of it: the `libertyFiles` key of the
  /// `.lintcrux` file.
  ///
  /// They are the corners of one library, the group named `default`, in the
  /// order given: the first is the reference corner the `liberty` engine
  /// compares the others with. Older `.lintcrux` files load with the empty
  /// default unchanged.
  final List<String> libertyFiles;

  /// Further Liberty libraries, each checked on its own: group name to the
  /// files of its corners, in order (the `libertyGroups` key of the
  /// `.lintcrux` file). A group named `default` adds to [libertyFiles].
  ///
  /// Grouping is declared, never inferred from file or library names, so
  /// two libraries are compared only when the project says they are one.
  final Map<String, List<String>> libertyGroups;

  /// Cell list files whose cells the `gatelevel` engine reports as
  /// `dont_use` besides the ones Liberty marks (the `dontUseCellLists` key
  /// of the `.lintcrux` file): one name or `*`/`?` glob per line, `#`
  /// comments, the format of sky130's `drc_exclude.cells`. None is applied
  /// unless named. Older `.lintcrux` files load with the empty default.
  final List<String> dontUseCellLists;

  /// Cell names and globs the `gatelevel` engine treats as tie cells besides
  /// the ones with a constant Liberty output function (the `tieCells` key).
  final List<String> tieCells;

  /// Net names and globs the `gatelevel` engine treats as supply nets besides
  /// every Liberty `pg_pin` name (the `supplyNets` key), for rails such as
  /// `VCCIO` that no cell names.
  final List<String> supplyNets;

  /// The name of the group [libertyFiles] form.
  static const String defaultLibertyGroup = 'default';

  /// Every Liberty group of the project, as the `liberty` engine receives
  /// them: [defaultLibertyGroup] first ([libertyFiles], then the files of a
  /// `libertyGroups` entry of that name), then every other group in
  /// declaration order. Each group lists a file once; empty groups are left
  /// out.
  Map<String, List<String>> get libertyCornerGroups {
    final out = <String, List<String>>{};
    void add(String name, Iterable<String> files) {
      final list = out.putIfAbsent(name, () => <String>[]);
      for (final file in files) {
        if (!list.contains(file)) list.add(file);
      }
    }

    add(defaultLibertyGroup, libertyFiles);
    for (final entry in libertyGroups.entries) {
      add(entry.key, entry.value);
    }
    out.removeWhere((_, files) => files.isEmpty);
    return out;
  }

  /// Whether the project names any Liberty file.
  bool get hasLibertyFiles =>
      libertyFiles.isNotEmpty || libertyGroups.values.any((f) => f.isNotEmpty);

  /// Returns each entry of [sourceFiles] as a typed
  /// [ProjectSourceFile], applying the override in [sourceFileLanguages]
  /// when present. Used by the engine-routing layer.
  List<ProjectSourceFile> get sourceFilesTyped {
    return [
      for (final path in sourceFiles)
        ProjectSourceFile(
          path: path,
          language: sourceFileLanguages[path] ?? ProjectSourceFileLanguage.auto,
        ),
    ];
  }

  /// Returns a copy with overridden fields.
  LintProject copyWith({
    String? name,
    String? rootPath,
    List<String>? sourceFiles,
    List<String>? includePaths,
    Map<String, String>? defines,
    Map<String, String>? parameters,
    String? topModule,
    HdlLanguage? language,
    List<String>? enabledEngineIds,
    Map<String, Severity>? severityOverrides,
    Map<String, Map<String, Object?>>? perEngineOptions,
    List<NamedFilterPreset>? filterPresets,
    Map<String, ProjectSourceFileLanguage>? sourceFileLanguages,
    List<CustomRegexRule>? customRegexRules,
    Map<String, String>? sourceFileProvenance,
    List<String>? constraintFiles,
    Map<String, int>? testModePins,
    String? projectId,
    List<String>? libertyFiles,
    Map<String, List<String>>? libertyGroups,
    List<String>? dontUseCellLists,
    List<String>? tieCells,
    List<String>? supplyNets,
  }) {
    return LintProject(
      dontUseCellLists: dontUseCellLists ?? this.dontUseCellLists,
      tieCells: tieCells ?? this.tieCells,
      supplyNets: supplyNets ?? this.supplyNets,
      name: name ?? this.name,
      rootPath: rootPath ?? this.rootPath,
      sourceFiles: sourceFiles ?? this.sourceFiles,
      includePaths: includePaths ?? this.includePaths,
      defines: defines ?? this.defines,
      parameters: parameters ?? this.parameters,
      topModule: topModule ?? this.topModule,
      language: language ?? this.language,
      enabledEngineIds: enabledEngineIds ?? this.enabledEngineIds,
      severityOverrides: severityOverrides ?? this.severityOverrides,
      perEngineOptions: perEngineOptions ?? this.perEngineOptions,
      filterPresets: filterPresets ?? this.filterPresets,
      sourceFileLanguages: sourceFileLanguages ?? this.sourceFileLanguages,
      customRegexRules: customRegexRules ?? this.customRegexRules,
      sourceFileProvenance: sourceFileProvenance ?? this.sourceFileProvenance,
      constraintFiles: constraintFiles ?? this.constraintFiles,
      testModePins: testModePins ?? this.testModePins,
      projectId: projectId ?? this.projectId,
      libertyFiles: libertyFiles ?? this.libertyFiles,
      libertyGroups: libertyGroups ?? this.libertyGroups,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! LintProject) return false;
    return other.name == name &&
        other.rootPath == rootPath &&
        _listEq(other.sourceFiles, sourceFiles) &&
        _listEq(other.includePaths, includePaths) &&
        _mapEq(other.defines, defines) &&
        _mapEq(other.parameters, parameters) &&
        other.topModule == topModule &&
        other.language == language &&
        _listEq(other.enabledEngineIds, enabledEngineIds) &&
        _mapEq(other.severityOverrides, severityOverrides) &&
        _nestedMapEq(other.perEngineOptions, perEngineOptions) &&
        _listEq(other.filterPresets, filterPresets) &&
        _mapEq(other.sourceFileLanguages, sourceFileLanguages) &&
        _listEq(other.customRegexRules, customRegexRules) &&
        _mapEq(other.sourceFileProvenance, sourceFileProvenance) &&
        _listEq(other.constraintFiles, constraintFiles) &&
        _mapEq(other.testModePins, testModePins) &&
        other.projectId == projectId &&
        _listEq(other.libertyFiles, libertyFiles) &&
        _groupsEq(other.libertyGroups, libertyGroups) &&
        _listEq(other.dontUseCellLists, dontUseCellLists) &&
        _listEq(other.tieCells, tieCells) &&
        _listEq(other.supplyNets, supplyNets);
  }

  @override
  int get hashCode {
    // Map.entries does not have value-based equality, so hashing entries
    // directly produces order-dependent / instance-dependent results.
    // Stable map hash: combine sorted (key, value) pairs.
    int hashMap<K, V>(Map<K, V> m) {
      final keys = m.keys.toList()
        ..sort((a, b) => a.toString().compareTo(b.toString()));
      return Object.hashAll(keys.expand((k) => [k, m[k]]));
    }

    int hashNestedMap(Map<String, Map<String, Object?>> m) {
      final keys = m.keys.toList()..sort();
      return Object.hashAll(keys.expand((k) => [k, hashMap(m[k]!)]));
    }

    return Object.hash(
      name,
      rootPath,
      Object.hashAll(sourceFiles),
      Object.hashAll(includePaths),
      hashMap(defines),
      hashMap(parameters),
      topModule,
      language,
      Object.hashAll(enabledEngineIds),
      hashMap(severityOverrides),
      hashNestedMap(perEngineOptions),
      Object.hashAll(filterPresets),
      hashMap(sourceFileLanguages),
      Object.hashAll(customRegexRules),
      hashMap(sourceFileProvenance),
      Object.hashAll(constraintFiles),
      hashMap(testModePins),
      projectId,
      // Object.hash takes at most 20 values: the gate-level inputs share one.
      Object.hash(
        Object.hashAll(libertyFiles),
        Object.hashAll(dontUseCellLists),
        Object.hashAll(tieCells),
        Object.hashAll(supplyNets),
      ),
      Object.hashAll(
        libertyGroups.entries.expand(
          (e) => <Object?>[e.key, Object.hashAll(e.value)],
        ),
      ),
    );
  }

  @override
  String toString() =>
      'LintProject(name: $name, root: $rootPath, '
      'sources: ${sourceFiles.length}, language: $language)';
}

bool _listEq<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Liberty groups are equal when they name the same groups in the same
/// order, each with the same files in the same order: the order decides the
/// reference corner.
bool _groupsEq(Map<String, List<String>> a, Map<String, List<String>> b) {
  if (a.length != b.length) return false;
  final ae = a.entries.toList();
  final be = b.entries.toList();
  for (var i = 0; i < ae.length; i++) {
    if (ae[i].key != be[i].key) return false;
    if (!_listEq(ae[i].value, be[i].value)) return false;
  }
  return true;
}

bool _mapEq<K, V>(Map<K, V> a, Map<K, V> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key)) return false;
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

bool _nestedMapEq(
  Map<String, Map<String, Object?>> a,
  Map<String, Map<String, Object?>> b,
) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null && !b.containsKey(entry.key)) return false;
    if (!_mapEq<String, Object?>(entry.value, other ?? const {})) return false;
  }
  return true;
}
