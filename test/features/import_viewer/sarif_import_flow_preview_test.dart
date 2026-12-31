// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_telemetry/crux_telemetry.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lintcrux/features/import_viewer/providers/imported_sarif_providers.dart';
import 'package:lintcrux/features/import_viewer/services/sarif_import_flow.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/source_preview/source_preview_provider.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';
import 'package:path/path.dart' as p;

/// Drops every event.
class _NoTelemetry implements TelemetryService {
  @override
  void record(TelemetryEvent event) {}
}

/// Re-importing a report must recompute its previews. The first import finds
/// no source, so the preview is the report's excerpt; the checkout is then
/// restored and the same report imported again. The finding is the same by
/// identity and no source folder was chosen either time, so only the import
/// itself can tell the preview to look again.
void main() {
  late Directory tmp;
  late String projectDir;
  late String sarifPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_import_flow_');
    projectDir = p.join(tmp.path, 'design');
    sarifPath = p.join(tmp.path, 'reports', 'lint.sarif');
    File(sarifPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'version': '2.1.0',
          'runs': [
            <String, dynamic>{
              'tool': <String, dynamic>{
                'driver': <String, dynamic>{'name': 'verilator'},
              },
              'originalUriBaseIds': <String, dynamic>{
                '%SRCROOT%': <String, dynamic>{
                  'uri': Uri.directory(projectDir).toString(),
                },
              },
              'results': [
                <String, dynamic>{
                  'ruleId': 'UNUSED',
                  'level': 'warning',
                  'message': <String, dynamic>{
                    'text': 'Signal is not used: spare',
                  },
                  'locations': [
                    <String, dynamic>{
                      'physicalLocation': <String, dynamic>{
                        'artifactLocation': <String, dynamic>{
                          'uri': 'rtl/top.sv',
                          'uriBaseId': '%SRCROOT%',
                        },
                        'region': <String, dynamic>{
                          'startLine': 2,
                          'startColumn': 3,
                        },
                        'contextRegion': <String, dynamic>{
                          'startLine': 1,
                          'endLine': 3,
                          'snippet': <String, dynamic>{
                            'text':
                                'module top;\n'
                                '  logic spare; // as exported\n'
                                'endmodule',
                          },
                        },
                      },
                    },
                  ],
                },
              ],
            },
          ],
        }),
      );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  testWidgets('a re-import after the sources come back reads the file', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [telemetryServiceProvider.overrideWithValue(_NoTelemetry())],
    );
    addTearDown(container.dispose);
    late BuildContext hostContext;
    late WidgetRef hostRef;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Consumer(
            builder: (context, ref, _) {
              hostContext = context;
              hostRef = ref;
              return const Scaffold(body: Text('host'));
            },
          ),
        ),
        GoRoute(
          path: importedSarifViewerRoute,
          builder: (context, state) =>
              const Scaffold(body: Text('viewer placeholder')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          localizationsDelegates: const [
            L10N.delegate,
            cruxMaterialLocalizationsDelegate,
            GlobalWidgetsLocalizations.delegate,
            cruxCupertinoLocalizationsDelegate,
          ],
          supportedLocales: L10N.supportedLocales,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<SourceWindow?> importAndPreview() async {
      await tester.runAsync(
        () => runSarifImportFlow(hostContext, hostRef, path: sarifPath),
      );
      await tester.pumpAndSettle();
      expect(find.text('viewer placeholder'), findsOneWidget);
      final v = container.read(importedSarifStoreProvider).all.single;
      return await tester.runAsync<SourceWindow?>(
        () => container.read(
          sourcePreviewWindowProvider(SourcePreviewRequest(v)).future,
        ),
      );
    }

    final first = await importAndPreview();
    expect(first!.fromReport, isTrue);
    expect(first.lines, contains('  logic spare; // as exported'));

    File(p.join(projectDir, 'rtl', 'top.sv'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'module top;\n  logic spare; // on disk\nendmodule\n',
      );
    router.go('/');
    await tester.pumpAndSettle();

    final second = await importAndPreview();
    expect(second!.fromReport, isFalse);
    expect(second.lines, contains('  logic spare; // on disk'));
  });
}
