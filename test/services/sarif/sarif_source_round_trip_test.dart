// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_args.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/editor/editor_command.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/editor/click_to_source_service.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/headless/headless_runner.dart';
import 'package:lintcrux/services/sarif/sarif_file_loader.dart';
import 'package:lintcrux/services/source_preview/source_preview_provider.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';
import 'package:path/path.dart' as p;

import '../../support/host_independent_editor_resolver.dart';
import '../../support/noop_process.dart';

/// Reports one finding on line [line] of [file].
class _OneFindingEngine implements LintEngine {
  _OneFindingEngine(this.file, this.line);

  final String file;
  final int line;

  @override
  String get id => 'fake';

  @override
  String get displayName => id;

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.systemVerilog, HdlLanguage.verilog},
  );

  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async => '1.0.0';

  @override
  Stream<Violation> run(LintRunRequest request) async* {
    yield Violation(
      engineId: id,
      ruleId: 'fake/UNUSED',
      severity: Severity.warning,
      message: 'Signal is not used: spare',
      location: SourceLocation(file: file, line: line, column: 3),
    );
  }

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  void cancel() {}
}

/// Records the argv of every editor launch and spawns nothing.
class _RecordingLauncher implements EditorLauncher {
  final List<List<String>> calls = <List<String>>[];

  @override
  Future<Process> launch(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) async {
    calls.add(arguments);
    return const NoopProcess();
  }
}

/// Serves nothing, as the browser's reader does: the web viewer has no file
/// system.
class _NoFileSystem implements SourceReader {
  @override
  Future<List<String>?> readLines(String file) async => null;
}

/// The issue's round trip: `lintcrux --sarif` writes a report whose paths are
/// relative to `%SRCROOT%`, the app imports it, and the preview shows the
/// source (lintcrux #77); where the file cannot be read, the preview shows the
/// excerpt the report carries (lintcrux #78).
void main() {
  late Directory tmp;
  late String projectDir;
  late String sourcePath;
  late String sarifPath;

  // Thirty numbered lines; the finding is on line 12.
  final sourceLines = <String>[
    for (var i = 1; i <= 30; i++) '  logic line_$i;',
  ];

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('lintcrux_sarif_rt_');
    projectDir = p.join(tmp.path, 'design');
    Directory(p.join(projectDir, 'rtl')).createSync(recursive: true);
    sourcePath = p.join(projectDir, 'rtl', 'top.sv');
    File(sourcePath).writeAsStringSync('${sourceLines.join('\n')}\n');
    final projectPath = p.join(projectDir, 'design.lintcrux');
    File(projectPath).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': 'design',
        'rootPath': '.',
        'sourceFiles': <String>['rtl/top.sv'],
        'language': 'systemverilog',
      }),
    );
    sarifPath = p.join(tmp.path, 'reports', 'lint.sarif');
    final result =
        await HeadlessRunner(
          registry: EngineRegistry([_OneFindingEngine(sourcePath, 12)]),
        ).run(
          CliArgs(
            paths: <String>[projectPath],
            exportFormat: 'sarif',
            exportOutputPath: sarifPath,
          ),
        );
    expect(result.exportPath, sarifPath, reason: result.diagnostics.join());
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<Violation> importOnly(String path) async {
    final store = InMemoryViolationStore();
    addTearDown(store.dispose);
    final loader = SarifFileLoader();
    addTearDown(loader.dispose);
    await loader.loadFromXFile(XFile(path), store: store);
    return store.all.single;
  }

  Future<SourceWindow?> preview(
    Violation v, {
    SourceReader? reader,
  }) async {
    final container = ProviderContainer(
      overrides: [
        if (reader != null)
          sourcePreviewServiceProvider.overrideWithValue(
            SourcePreviewService(reader: reader),
          ),
      ],
    );
    addTearDown(container.dispose);
    return await container.read(
      sourcePreviewWindowProvider(SourcePreviewRequest(v)).future,
    );
  }

  test('the report names the file relative to %SRCROOT%', () {
    final doc = jsonDecode(File(sarifPath).readAsStringSync()) as Map;
    final run = (doc['runs'] as List).single as Map;
    final result = (run['results'] as List).single as Map;
    final artifact =
        (((result['locations'] as List).single as Map)['physicalLocation']
                as Map)['artifactLocation']
            as Map;
    expect(artifact['uri'], 'rtl/top.sv');
    expect(artifact['uriBaseId'], '%SRCROOT%');
    expect(
      ((run['originalUriBaseIds'] as Map)['%SRCROOT%'] as Map)['uri'],
      Uri.directory(projectDir).toString(),
    );
  });

  test('an imported finding keeps the path as the report wrote it', () async {
    final v = await importOnly(sarifPath);
    expect(v.location.file, 'rtl/top.sv');
    expect(v.location.line, 12);
  });

  test('the preview reads the file through %SRCROOT%', () async {
    final window = await preview(await importOnly(sarifPath));
    expect(window, isNotNull);
    expect(window!.isEmpty, isFalse, reason: 'source should be readable');
    expect(window.lines, contains('  logic line_12;'));
    expect(window.highlightLine, 12);
    expect(window.fromReport, isFalse);
  });

  test(
    'a missing %SRCROOT% falls back to the directory of the report',
    () async {
      // The report and the sources travel together to another machine: the
      // recorded root does not exist there, the sources sit beside the
      // report.
      final elsewhere = p.join(tmp.path, 'elsewhere');
      Directory(p.join(elsewhere, 'rtl')).createSync(recursive: true);
      File(sarifPath).copySync(p.join(elsewhere, 'lint.sarif'));
      File(sourcePath).copySync(p.join(elsewhere, 'rtl', 'top.sv'));
      Directory(projectDir).deleteSync(recursive: true);

      final window = await preview(
        await importOnly(p.join(elsewhere, 'lint.sarif')),
      );
      expect(window!.isEmpty, isFalse);
      expect(window.file, p.join(elsewhere, 'rtl', 'top.sv'));
      expect(window.lines, contains('  logic line_12;'));
    },
  );

  test(
    'without the source the preview shows the excerpt from the report',
    () async {
      Directory(projectDir).deleteSync(recursive: true);
      final window = await preview(await importOnly(sarifPath));
      expect(window!.isEmpty, isFalse);
      expect(window.fromReport, isTrue);
      expect(window.lines, contains('  logic line_12;'));
      expect(window.highlightLine, 12);
      expect(window.lines[12 - window.startLine], '  logic line_12;');
    },
  );

  test(
    'in the browser the preview shows the excerpt from the report',
    () async {
      final window = await preview(
        await importOnly(sarifPath),
        reader: _NoFileSystem(),
      );
      expect(window!.isEmpty, isFalse);
      expect(window.fromReport, isTrue);
      expect(window.lines[12 - window.startLine], '  logic line_12;');
    },
  );

  // Open in editor on the same imported finding opens the file the preview
  // shows. The expected argv is the VS Code preset's (`-g file:line:col`)
  // with the path the test wrote the source to.
  group('Open in editor', () {
    late _RecordingLauncher launcher;
    late ClickToSourceService service;

    setUp(() {
      launcher = _RecordingLauncher();
      service = ClickToSourceService(
        commandFor: () => EditorCommand.vsCode,
        launcher: launcher,
        resolver: hostIndependentEditorResolver,
      );
    });

    test('opens the file through %SRCROOT%', () async {
      final v = await importOnly(sarifPath);
      final result = await service.openFindingInEditor(
        v.location,
        sourceContext: v.sourceContext,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(launcher.calls, <List<String>>[
        <String>['-g', '$sourcePath:12:3'],
      ]);
      expect(result.command.arguments, <String>['-g', '$sourcePath:12:3']);
    });

    test('a missing %SRCROOT% opens the copy beside the report', () async {
      final elsewhere = p.join(tmp.path, 'elsewhere');
      Directory(p.join(elsewhere, 'rtl')).createSync(recursive: true);
      File(sarifPath).copySync(p.join(elsewhere, 'lint.sarif'));
      File(sourcePath).copySync(p.join(elsewhere, 'rtl', 'top.sv'));
      Directory(projectDir).deleteSync(recursive: true);

      final v = await importOnly(p.join(elsewhere, 'lint.sarif'));
      final result = await service.openFindingInEditor(
        v.location,
        sourceContext: v.sourceContext,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(launcher.calls.single, <String>[
        '-g',
        '${p.join(elsewhere, 'rtl', 'top.sv')}:12:3',
      ]);
    });

    test('the relative path without its report is refused', () async {
      final v = await importOnly(sarifPath);
      final result = await service.openFindingInEditor(v.location);
      expect(result.success, isFalse);
      expect(
        result.errorMessage,
        ClickToSourceService.refusedNonAbsolutePathMessage,
      );
      expect(launcher.calls, isEmpty);
    });

    test('a report whose file is found nowhere is refused', () async {
      Directory(projectDir).deleteSync(recursive: true);
      final v = await importOnly(sarifPath);
      final result = await service.openFindingInEditor(
        v.location,
        sourceContext: v.sourceContext,
      );
      expect(result.success, isFalse);
      expect(
        result.errorMessage,
        ClickToSourceService.refusedNonAbsolutePathMessage,
      );
      expect(launcher.calls, isEmpty);
    });

    test('a directory where the file should be is not opened', () async {
      // Only a regular file is opened: an editor handed a folder opens a
      // workspace the report chose.
      File(sourcePath).deleteSync();
      Directory(sourcePath).createSync();
      final v = await importOnly(sarifPath);
      final result = await service.openFindingInEditor(
        v.location,
        sourceContext: v.sourceContext,
      );
      expect(result.success, isFalse);
      expect(launcher.calls, isEmpty);
    });

    test('with no file system, as in the browser, it is refused', () async {
      // The browser viewer gives every loaded report a sourceContext, and
      // `dart:io` throws UnsupportedError there. The finding must still come
      // back refused (the snackbar), not throw past the caller.
      final v = await importOnly(sarifPath);
      final web = ClickToSourceService(
        commandFor: () => EditorCommand.vsCode,
        launcher: launcher,
        resolver: hostIndependentEditorResolver,
        isFile: (_) => throw UnsupportedError('web'),
      );
      final result = await web.openFindingInEditor(
        v.location,
        sourceContext: v.sourceContext,
      );
      expect(result.success, isFalse);
      expect(
        result.errorMessage,
        ClickToSourceService.refusedNonAbsolutePathMessage,
      );
      expect(launcher.calls, isEmpty);
    });
  });

  // `%`, `#` and `?` are URI delimiters (RFC 3986 §2.1, §3.4, §3.5). The
  // writer puts the relative path into `artifactLocation.uri` as it is, so
  // the path an imported finding carries (and waivers match on) is the
  // file's own; the reader must still find the file. A space is the common
  // case of a character a URI may not hold.
  group('file names holding URI delimiters', () {
    for (final name in <String>[
      'my top.sv',
      'a#b.sv',
      '100%25.sv',
      // `?` cannot be in a Windows file name.
      if (!Platform.isWindows) 'q?.sv',
    ]) {
      test('"$name" round-trips to the same file', () async {
        final dir = p.join(tmp.path, 'odd');
        final source = p.join(dir, 'rtl', name);
        File(source)
          ..createSync(recursive: true)
          ..writeAsStringSync('${sourceLines.join('\n')}\n');
        final project = p.join(dir, 'odd.lintcrux');
        File(project).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'version': 1,
            'name': 'odd',
            'rootPath': '.',
            'sourceFiles': <String>['rtl/$name'],
            'language': 'systemverilog',
          }),
        );
        final report = p.join(tmp.path, 'odd-reports', 'lint.sarif');
        final result =
            await HeadlessRunner(
              registry: EngineRegistry([_OneFindingEngine(source, 12)]),
            ).run(
              CliArgs(
                paths: <String>[project],
                exportFormat: 'sarif',
                exportOutputPath: report,
              ),
            );
        expect(result.exportPath, report, reason: result.diagnostics.join());

        final doc = jsonDecode(File(report).readAsStringSync()) as Map;
        final run = (doc['runs'] as List).single as Map;
        final written =
            ((((run['results'] as List).single as Map)['locations'] as List)
                        .single
                    as Map)['physicalLocation']
                as Map;
        expect((written['artifactLocation'] as Map)['uri'], 'rtl/$name');

        final imported = await importOnly(report);
        expect(imported.location.file, 'rtl/$name');
        final window = await preview(imported);
        expect(window!.fromReport, isFalse);
        expect(window.file, source);
        expect(window.lines, contains('  logic line_12;'));
      });
    }
  });
}
