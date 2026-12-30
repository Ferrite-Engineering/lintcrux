// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lintcrux/features/web_viewer/providers/sarif_file_loader_provider.dart';
import 'package:lintcrux/features/web_viewer/screens/web_landing_screen.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/sarif/sarif_file_loader.dart';
import 'package:lintcrux/services/source_preview/source_preview_provider.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';
import 'package:lintcrux/services/violations/violation_store_provider.dart';

/// Serves nothing, as the browser's reader does.
class _NoFileSystem implements SourceReader {
  @override
  Future<List<String>?> readLines(String file) async => null;
}

/// A one-finding report on line 2 of `rtl/top.sv` whose context (lines 1 to
/// 3) reads [middle] on the finding's line. Two reports that differ only in
/// [middle] hold findings that are equal by identity (engine, rule, file,
/// line, column, message).
String _report(String middle) => jsonEncode(<String, dynamic>{
  'version': '2.1.0',
  'runs': [
    <String, dynamic>{
      'tool': <String, dynamic>{
        'driver': <String, dynamic>{'name': 'verilator'},
      },
      'originalUriBaseIds': <String, dynamic>{
        '%SRCROOT%': <String, dynamic>{'uri': 'file:///ci/work/'},
      },
      'results': [
        <String, dynamic>{
          'ruleId': 'UNUSED',
          'level': 'warning',
          'message': <String, dynamic>{'text': 'Signal is not used: spare'},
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
                  'snippet': <String, dynamic>{'text': middle},
                },
                'contextRegion': <String, dynamic>{
                  'startLine': 1,
                  'endLine': 3,
                  'snippet': <String, dynamic>{
                    'text': 'module top;\n$middle\nendmodule',
                  },
                },
              },
            },
          ],
        },
      ],
    },
  ],
});

/// In the browser every preview is the excerpt the report carries. A second
/// report loaded in the same session must show its own excerpt, not the one
/// cached for an identity-equal finding of the first.
void main() {
  testWidgets("a second report shows its own excerpt, not the first one's", (
    tester,
  ) async {
    final bodies = <String>[
      _report('  logic spare; // report one'),
      _report('  logic spare; // report two'),
    ];
    var served = 0;
    final client = MockClient(
      (request) async => http.Response(bodies[served++], 200),
    );
    final container = ProviderContainer(
      overrides: [
        sarifFileLoaderProvider.overrideWithValue(
          SarifFileLoader(client: client),
        ),
        sourcePreviewServiceProvider.overrideWithValue(
          SourcePreviewService(reader: _NoFileSystem()),
        ),
      ],
    );
    addTearDown(container.dispose);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const WebLandingScreen(),
        ),
        GoRoute(
          path: '/web/viewer',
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

    Future<List<String>> loadAndPreview() async {
      await tester.enterText(
        find.byType(TextField),
        'https://example.com/report.sarif',
      );
      await tester.tap(find.text('Open'));
      // The landing screen spins while the report loads, so it never
      // settles until the viewer replaces it.
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('viewer placeholder').evaluate().isNotEmpty) break;
      }
      expect(find.text('viewer placeholder'), findsOneWidget);
      final v = container.read(violationStoreProvider).all.single;
      final window = await container.read(
        sourcePreviewWindowProvider(SourcePreviewRequest(v)).future,
      );
      expect(window!.fromReport, isTrue);
      return window.lines;
    }

    expect(await loadAndPreview(), contains('  logic spare; // report one'));

    router.go('/');
    await tester.pumpAndSettle();
    final second = await loadAndPreview();
    expect(served, 2);
    expect(second, contains('  logic spare; // report two'));
    expect(second, isNot(contains('  logic spare; // report one')));
  });
}
