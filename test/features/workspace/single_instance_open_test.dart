// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';

import 'package:crux_cxp_ui/crux_cxp_ui.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_single_instance/crux_single_instance.dart';
import 'package:crux_workspace/crux_workspace.dart' as crux;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/app.dart';
import 'package:lintcrux/features/project/services/open_project_service.dart';
import 'package:lintcrux/features/workspace/providers/workspace_provider.dart';
import 'package:lintcrux/features/workspace/services/open_project_in_workspace.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/platform/incoming_file_source.dart';
import 'package:lintcrux/services/platform/single_instance_handoff.dart';
import 'package:lintcrux/services/workspace/lintcrux_workspace_codec.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/telemetry_test_store.dart';

/// What a later launch hands the running instance on Windows and Linux
/// reaches the running app as `bootstrap` wires it: a
/// [ForwardedIncomingFileSource] over the claim's deliveries, bound to
/// [incomingFileSourceProvider]. These drive the deliveries with a fake claim
/// and assert each file takes the path a file macOS opens the app with
/// takes, refusals included.
void main() {
  late Directory tempDir;
  late StreamController<SingleInstanceDelivery> deliveries;
  late ForwardedIncomingFileSource source;
  late _RecordingOpener opener;
  var armed = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    PackageInfo.setMockInitialValues(
      appName: 'lintcrux',
      packageName: 'com.ferrite.lintcrux',
      version: '0.0.0',
      buildNumber: '0',
      buildSignature: '',
    );
    tempDir = await Directory.systemTemp.createTemp('lintcrux_handoff_');
    opener = _RecordingOpener();
    armed = false;
  });

  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  /// The fake claim: what `SingleInstancePrimary.deliveries` carries, and the
  /// source `bootstrap` builds over it. Made inside the test body, so the
  /// source listens in the test's zone and each delivery is pumped with it.
  void arm() {
    armed = true;
    deliveries = StreamController<SingleInstanceDelivery>();
    source = ForwardedIncomingFileSource(deliveries.stream);
    addTearDown(source.close);
  }

  Future<void> boot(WidgetTester tester) async {
    if (!armed) arm();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...telemetryDeclinedOverrides(),
          ...lintcruxPhase5Overrides(),
          workspaceServiceProvider.overrideWithValue(
            WorkspaceService(
              codec: const LintcruxWorkspaceCodec(),
              directoryFactory: () async => tempDir,
            ),
          ),
          incomingFileSourceProvider.overrideWithValue(source),
          cruxCxpRuntimeProvider.overrideWith((_) async => null),
          openProjectInWorkspaceProvider.overrideWithValue((_) => opener),
        ],
        child: const LintcruxApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  L10N l10nOf(WidgetTester tester) =>
      L10N.of(tester.element(find.byType(Navigator).first));

  testWidgets('a project a second launch hands over opens in a tab, as a '
      'command-line argument would', (tester) async {
    await boot(tester);
    expect(opener.calls, isEmpty);

    deliveries.add(SingleInstanceFiles(const <String>['/w/other.lintcrux']));
    await tester.pumpAndSettle();

    expect(opener.calls, <String>['openProject /w/other.lintcrux']);
  });

  testWidgets('several files open in the order they were named, each by its '
      'kind', (tester) async {
    await boot(tester);

    deliveries.add(
      SingleInstanceFiles(const <String>[
        '/w/team.lintcrux-workspace',
        '/w/review.lintcrux-session',
        '/w/other.lintcrux',
      ]),
    );
    await tester.pumpAndSettle();

    expect(opener.calls, <String>[
      'openWorkspace /w/team.lintcrux-workspace',
      'openSession /w/review.lintcrux-session',
      'openProject /w/other.lintcrux',
    ]);
  });

  testWidgets('files handed over while the app starts wait for it', (
    tester,
  ) async {
    arm();
    deliveries.add(SingleInstanceFiles(const <String>['/w/early.lintcrux']));
    await boot(tester);
    expect(opener.calls, <String>['openProject /w/early.lintcrux']);
  });

  testWidgets('a file LintCrux does not open is refused with the existing '
      'message', (tester) async {
    await boot(tester);
    deliveries.add(SingleInstanceFiles(const <String>['/w/notes.txt']));
    await tester.pumpAndSettle();
    expect(
      find.text(l10nOf(tester).incomingFileNotSupported('notes.txt')),
      findsOneWidget,
    );
    expect(opener.calls, isEmpty);
  });

  testWidgets('a project that is gone by the time it opens is reported, the '
      'way the menu command reports it', (tester) async {
    opener.projectResult = const OpenProjectFailure('not found');
    await boot(tester);
    deliveries.add(SingleInstanceFiles(const <String>['/w/gone.lintcrux']));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('a link or an activation request opens nothing', (tester) async {
    await boot(tester);
    deliveries
      ..add(const SingleInstanceLink('lintcrux://open?file=/w/top.lintcrux'))
      ..add(const SingleInstanceActivate());
    await tester.pumpAndSettle();
    expect(opener.calls, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
  });
}

/// Records which opener entry point each file reached, and answers without
/// touching the disk.
class _RecordingOpener implements OpenProjectInWorkspace {
  final List<String> calls = <String>[];
  OpenProjectResult projectResult = const OpenProjectFailure('recorded');

  @override
  Future<OpenProjectResult> openProject(String rawPath) async {
    calls.add('openProject $rawPath');
    return projectResult;
  }

  @override
  Future<OpenProjectResult> openSession(String path) async {
    calls.add('openSession $path');
    return const OpenProjectFailure('recorded');
  }

  @override
  Future<String?> openWorkspace(String path) async {
    calls.add('openWorkspace $path');
    return null;
  }

  @override
  Ref get ref => throw UnimplementedError();

  @override
  ProviderContainer Function(crux.TabId tabId) get tabsForId =>
      throw UnimplementedError();
}
