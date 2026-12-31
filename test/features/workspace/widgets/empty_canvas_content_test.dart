// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_app_info/crux_app_info.dart';
import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_ide_layout/crux_ide_layout_testing.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_workspace/crux_workspace.dart' as crux;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/app_info/about_providers.dart';
import 'package:lintcrux/features/workspace/providers/opening_project_provider.dart';
import 'package:lintcrux/features/workspace/providers/recent_lists.dart';
import 'package:lintcrux/features/workspace/widgets/empty_canvas_content.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/in_memory_recent_store.dart';

/// Fixed build metadata for the version-line test, so the assertion does not
/// track the real `pubspec.yaml` version.
const _testBuildInfo = ApplicationBuildInfo(
  version: '9.9.9',
  buildNumber: '7',
  gitShortSha: 'abc1234',
  os: 'macos',
  architecture: 'arm64',
  flutterSdkVersion: '3.44.8',
  dartSdkVersion: '3.12.2',
);

bool _allExist(String _) => true;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  Future<void> pumpContent(
    WidgetTester tester, {
    required Locale locale,
    required List<VoidCallback> callbacks,
    List<String> seededRecents = const <String>[],
    Future<bool> Function(String path)? onOpenRecent,
    ApplicationBuildInfo? buildInfo,
    bool Function(String path) exists = _allExist,
  }) async {
    final [openProject, openSession, openWorkspace, newProject] = callbacks;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          recentProjectsSeed(seededRecents),
          recentProjectsExist(exists),
          if (buildInfo != null)
            aboutBuildInfoProvider.overrideWith((ref) async => buildInfo),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: const [
            L10N.delegate,
            cruxMaterialLocalizationsDelegate,
            GlobalWidgetsLocalizations.delegate,
            cruxCupertinoLocalizationsDelegate,
          ],
          supportedLocales: L10N.supportedLocales,
          home: Scaffold(
            body: EmptyCanvasContent(
              onOpenProject: openProject,
              onOpenSession: openSession,
              onOpenWorkspace: openWorkspace,
              onNewProject: newProject,
              onOpenRecentProject: onOpenRecent ?? (_) async => true,
            ),
          ),
        ),
      ),
    );
    // The Recent list reads its store in the background; one more frame
    // shows what it found.
    await tester.pump();
  }

  testWidgets('renders title, subtitle, and primary actions', (tester) async {
    final hits = <String>[];
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [
        () => hits.add('open'),
        () => hits.add('session'),
        () => hits.add('workspace'),
        () => hits.add('new'),
      ],
    );
    // The welcome title is the bare product name, as in every product.
    expect(find.text('LintCrux'), findsOneWidget);
    expect(findCruxButton('Open Project…'), findsOneWidget);
    expect(findCruxButton('Open Workspace…'), findsOneWidget);
    expect(findCruxButton('Open Session…'), findsOneWidget);
    expect(findCruxButton('New Project…'), findsOneWidget);
  });

  testWidgets('the first frame after an open starts says the project is '
      'opening, with a progress bar, and drops it when the open ends', (
    tester,
  ) async {
    final container = ProviderContainer(overrides: [recentProjectsSeed()]);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [
            L10N.delegate,
            cruxMaterialLocalizationsDelegate,
            GlobalWidgetsLocalizations.delegate,
            cruxCupertinoLocalizationsDelegate,
          ],
          supportedLocales: L10N.supportedLocales,
          home: Scaffold(
            body: EmptyCanvasContent(
              onOpenProject: () {},
              onOpenSession: () {},
              onOpenWorkspace: () {},
              onNewProject: () {},
              onOpenRecentProject: (_) async => true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);

    // The open begins; exactly one frame later the banner is up.
    container
        .read(openingProjectsProvider.notifier)
        .begin('/share/chip/chip_earlgrey.lintcrux');
    await tester.pump();
    expect(find.text('Opening chip_earlgrey.lintcrux…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    // The start screen stays underneath it.
    expect(findCruxButton('Open Project…'), findsOneWidget);

    container
        .read(openingProjectsProvider.notifier)
        .end('/share/chip/chip_earlgrey.lintcrux');
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('renders the version line under the subtitle', (tester) async {
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
      buildInfo: _testBuildInfo,
    );
    // The override resolves asynchronously; one pump lands the value.
    await tester.pump();

    final versionText = find.byKey(const Key('empty_canvas_version'));
    expect(versionText, findsOneWidget);
    expect(tester.widget<Text>(versionText).data, 'Version 9.9.9');
  });

  testWidgets('omits the version line until build info resolves', (
    tester,
  ) async {
    // No aboutBuildInfoProvider override: the real provider is async, so on
    // the first frame `.value` is null and nothing should render.
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
    );
    expect(find.byKey(const Key('empty_canvas_version')), findsNothing);
  });

  testWidgets(
    'Import SARIF button is hidden without a callback and fires it when set',
    (tester) async {
      // Default (no onImportSarif) — the button is absent.
      await pumpContent(
        tester,
        locale: const Locale('en'),
        callbacks: [() {}, () {}, () {}, () {}],
      );
      expect(findCruxButton('Import SARIF report…'), findsNothing);

      // With a callback supplied, the button renders and fires.
      var imports = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [recentProjectsSeed(), recentProjectsExist()],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: const [
              L10N.delegate,
              cruxMaterialLocalizationsDelegate,
              GlobalWidgetsLocalizations.delegate,
              cruxCupertinoLocalizationsDelegate,
            ],
            supportedLocales: L10N.supportedLocales,
            home: Scaffold(
              body: EmptyCanvasContent(
                onOpenProject: () {},
                onOpenSession: () {},
                onOpenWorkspace: () {},
                onNewProject: () {},
                onOpenRecentProject: (_) async => true,
                onImportSarif: () => imports++,
              ),
            ),
          ),
        ),
      );
      expect(findCruxButton('Import SARIF report…'), findsOneWidget);
      // The glowing-logo header pushes the action row below the fold in the
      // test viewport; bring the button on screen before tapping.
      await tester.ensureVisible(findCruxButton('Import SARIF report…'));
      await tester.pump();
      await tester.tap(findCruxButton('Import SARIF report…'));
      await tester.pump();
      expect(imports, 1);
    },
  );

  testWidgets('Open Project button fires the onOpenProject callback', (
    tester,
  ) async {
    var openTaps = 0;
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() => openTaps++, () {}, () {}, () {}],
    );
    await tester.tap(findCruxButton('Open Project…'));
    await tester.pump();
    expect(openTaps, 1);
  });

  testWidgets('empty recent-projects section shows the placeholder', (
    tester,
  ) async {
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
    );
    expect(find.text('No recent projects'), findsOneWidget);
    expect(find.text('Recent projects'), findsOneWidget);
  });

  testWidgets('offers no recent-workspaces section (nothing backs it)', (
    tester,
  ) async {
    for (final locale in const [Locale('en'), Locale('ja')]) {
      await pumpContent(
        tester,
        locale: locale,
        callbacks: [() {}, () {}, () {}, () {}],
      );
      expect(find.text('Recent workspaces'), findsNothing);
      expect(find.text('No recent workspaces yet.'), findsNothing);
      expect(find.text('最近のワークスペース'), findsNothing);
      expect(find.text('最近のワークスペースはまだありません。'), findsNothing);
    }
  });

  test(
    'File "New Tab" runs New Project, so it is labelled New Project…',
    () async {
      // LintcruxAction.newTab opens the New Project save dialog
      // (app_action_dispatch_test), so its menu and palette label is the
      // welcome button's, in every locale.
      for (final locale in L10N.supportedLocales) {
        final l10n = await L10N.delegate.load(locale);
        expect(
          l10n.actionNewTab,
          l10n.emptyCanvasNewProjectButton,
          reason: 'newTab label for $locale',
        );
      }
    },
  );

  testWidgets('populated recent-projects shows tappable rows', (tester) async {
    var tapped = '';
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
      seededRecents: const ['/p/a.lintcrux', '/p/b.lintcrux'],
      onOpenRecent: (path) async {
        tapped = path;
        return true;
      },
    );
    expect(find.text('/p/a.lintcrux'), findsOneWidget);
    expect(find.text('/p/b.lintcrux'), findsOneWidget);
    expect(find.text('No recent projects'), findsNothing);
    await tester.tap(find.text('/p/a.lintcrux'));
    await tester.pump();
    expect(tapped, '/p/a.lintcrux');
  });

  testWidgets("a row's remove button drops that entry and only that one", (
    tester,
  ) async {
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
      seededRecents: const ['/p/a.lintcrux', '/p/b.lintcrux'],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(EmptyCanvasContent)),
    );
    expect(find.text('/p/a.lintcrux'), findsOneWidget);

    final removeA = find.descendant(
      of: find.widgetWithText(CruxListRow, 'a.lintcrux'),
      matching: find.byTooltip('Remove from Recent Projects'),
    );
    await tester.ensureVisible(removeA);
    await tester.tap(removeA);
    await tester.pump();
    expect(find.text('/p/a.lintcrux'), findsNothing);
    expect(find.text('/p/b.lintcrux'), findsOneWidget);
    expect(container.read(recentProjects.provider), ['/p/b.lintcrux']);
  });

  testWidgets('Clear Recent Projects empties the list and says so', (
    tester,
  ) async {
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
      seededRecents: const ['/p/a.lintcrux', '/p/b.lintcrux'],
    );
    final clear = find.byKey(const ValueKey('cruxRecentClear:recentProjects'));
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pump();
    expect(find.text('/p/a.lintcrux'), findsNothing);
    expect(find.text('No recent projects'), findsOneWidget);
    expect(find.text('Recent projects cleared.'), findsOneWidget);
  });

  testWidgets('a row whose project file is gone is greyed, says so, and can '
      'still be removed or opened', (tester) async {
    var tapped = '';
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
      seededRecents: const ['/p/here.lintcrux', '/p/gone.lintcrux'],
      exists: (path) => path != '/p/gone.lintcrux',
      onOpenRecent: (path) async {
        tapped = path;
        return true;
      },
    );
    expect(find.text('Project file not found'), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(CruxListRow, 'gone.lintcrux'),
        matching: find.text('Project file not found'),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.do_not_disturb_on_outlined), findsOneWidget);
    expect(find.byTooltip('Remove from Recent Projects'), findsNWidgets(2));
    await tester.tap(find.text('gone.lintcrux'));
    await tester.pump();
    expect(tapped, '/p/gone.lintcrux');
  });

  testWidgets('an entry that fails to open is dropped from the list', (
    tester,
  ) async {
    await pumpContent(
      tester,
      locale: const Locale('en'),
      callbacks: [() {}, () {}, () {}, () {}],
      seededRecents: const ['/p/a.lintcrux'],
      onOpenRecent: (_) async => false,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(EmptyCanvasContent)),
    );
    await tester.tap(find.text('a.lintcrux'));
    await tester.pump();
    await tester.pump();
    expect(container.read(recentProjects.provider), isEmpty);
  });

  testWidgets('locale sweep: renders the localized chrome for every supported '
      'locale', (tester) async {
    for (final locale in L10N.supportedLocales) {
      await pumpContent(
        tester,
        locale: locale,
        callbacks: [() {}, () {}, () {}, () {}],
      );
      // Assert the locale-resolved strings actually render (a sweep that
      // only checks takeException passes silently on missing wiring).
      final l10n = L10N.of(tester.element(find.byType(EmptyCanvasContent)));
      expect(
        find.text(l10n.emptyCanvasTitle),
        findsOneWidget,
        reason: 'title missing for $locale',
      );
      expect(
        findCruxButton(l10n.emptyCanvasOpenProjectButton),
        findsOneWidget,
        reason: 'open-project button missing for $locale',
      );
      expect(
        findCruxButton(l10n.emptyCanvasOpenWorkspaceButton),
        findsOneWidget,
        reason: 'open-workspace button missing for $locale',
      );
      expect(
        findCruxButton(l10n.emptyCanvasOpenSessionButton),
        findsOneWidget,
        reason: 'open-session button missing for $locale',
      );
      expect(
        findCruxButton(l10n.emptyCanvasNewProjectButton),
        findsOneWidget,
        reason: 'new-project button missing for $locale',
      );
      // The shared Recent list's own words (en, zh, ja, ko).
      expect(
        find.text(
          crux.CruxRecentListStrings.forLocale(
            locale,
            crux.CruxRecentKind.projects,
          ).empty,
        ),
        findsOneWidget,
        reason: 'recent-projects placeholder missing for $locale',
      );
      expect(tester.takeException(), isNull, reason: 'failed for $locale');
    }
  });
}
