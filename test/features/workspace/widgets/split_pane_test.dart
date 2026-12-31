// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// LOCALE_SWEEP_EXEMPT: structural test of the split (where the button is
// mounted, when it shows, the divider and the saved ratio); the label is the
// existing actionSplitPaneRight string, swept with the menu's.

// The tab bar's Split Pane Right button, the resizable divider between the
// two panes it makes, and the ratio the divider leaves in the saved
// workspace, on the real workspace screen. The button sits in the pane's tab
// bar, outside every tab's scope: one per pane that can split, never one per
// tab mount, and no tab container is mounted a second time for it.

import 'dart:convert';
import 'dart:io';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_workspace/crux_workspace.dart' as crux;
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/lintcrux_tab_payload.dart';
import 'package:lintcrux/features/project/providers/project_picker_provider.dart';
import 'package:lintcrux/features/project/services/project_picker.dart';
import 'package:lintcrux/features/workspace/providers/workspace_provider.dart';
import 'package:lintcrux/features/workspace/widgets/pane_trailing_actions.dart';
import 'package:lintcrux/features/workspace/widgets/project_tab_content.dart';
import 'package:lintcrux/features/workspace/widgets/viewer_scaffold.dart';
import 'package:lintcrux/features/workspace/widgets/workspace_root.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/engine_registry_provider.dart';
import 'package:lintcrux/services/workspace/lintcrux_workspace_codec.dart';
import 'package:path/path.dart' as p;

import '../../../support/in_memory_recent_store.dart';
import '../../../support/telemetry_test_store.dart';

class _IdlePicker extends ProjectPicker {}

/// Serves a fixed document and saves nowhere, so the real workspace notifier
/// runs without writing the workspace file.
class _SeededService extends WorkspaceService {
  _SeededService(this._seed) : super(codec: const LintcruxWorkspaceCodec());

  final Workspace _seed;

  @override
  Future<Workspace> load() async => _seed;

  @override
  Future<void> save(Workspace workspace) async {}
}

const _splitter = ValueKey<String>('paneSplitter');

/// One pane holding [names] in order, the first active.
Workspace _onePane(Directory dir, List<String> names) {
  final pane = crux.PaneId.generate();
  final tabs = [
    for (final name in names)
      WorkspaceTab(
        id: crux.TabId.generate(),
        displayName: name,
        paneId: pane,
        payload: LintcruxTabPayload(
          projectPath: p.join(dir.path, '$name.lintcrux'),
        ),
      ),
  ];
  return Workspace(
    tabs: tabs,
    panes: [crux.WorkspacePane(id: pane, activeTabId: tabs.first.id)],
    activePaneId: pane,
  );
}

/// Two panes, `alpha` on the left and `beta` on the right.
Workspace _twoPanes(Directory dir) {
  final left = crux.PaneId.generate();
  final right = crux.PaneId.generate();
  final alpha = crux.TabId.generate();
  final beta = crux.TabId.generate();
  WorkspaceTab tab(crux.TabId id, String name, crux.PaneId pane) =>
      WorkspaceTab(
        id: id,
        displayName: name,
        paneId: pane,
        payload: LintcruxTabPayload(
          projectPath: p.join(dir.path, '$name.lintcrux'),
        ),
      );
  return Workspace(
    tabs: [tab(alpha, 'alpha', left), tab(beta, 'beta', right)],
    panes: [
      crux.WorkspacePane(id: left, activeTabId: alpha),
      crux.WorkspacePane(id: right, activeTabId: beta),
    ],
    activePaneId: left,
  );
}

Future<void> _writeProjects(
  WidgetTester tester,
  Directory dir,
  List<String> names,
) async {
  await tester.runAsync(() async {
    for (final name in names) {
      await File(p.join(dir.path, '$name.lintcrux')).writeAsString(
        jsonEncode({
          'version': 1,
          'name': name,
          'rootPath': dir.path,
          'enabledEngineIds': <String>[],
        }),
      );
    }
  });
}

/// Lets each tab read its project file from disk: real I/O, so real time.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

Future<void> _pumpWorkspace(
  WidgetTester tester,
  WorkspaceService service,
) async {
  tester.view
    ..physicalSize = const Size(2400, 1000)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...telemetryDeclinedOverrides(),
        workspaceServiceProvider.overrideWithValue(service),
        engineRegistryProvider.overrideWithValue(EngineRegistry(const [])),
        projectPickerProvider.overrideWithValue(_IdlePicker()),
        recentProjectsSeed(),
      ],
      child: MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        localizationsDelegates: const [
          L10N.delegate,
          cruxMaterialLocalizationsDelegate,
          GlobalWidgetsLocalizations.delegate,
          cruxCupertinoLocalizationsDelegate,
        ],
        supportedLocales: L10N.supportedLocales,
        home: const WorkspaceRoot(child: ViewerScaffold()),
      ),
    ),
  );
  await _settle(tester);
}

ProviderContainer _root(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(ViewerScaffold)),
  listen: false,
);

Workspace _workspace(WidgetTester tester) =>
    _root(tester).read(workspaceProvider).requireValue;

/// Drags the divider by [steps] moves of [dx] and lets the drag end settle.
Future<void> _dragDivider(WidgetTester tester, double dx, int steps) async {
  final gesture = await tester.startGesture(
    tester.getCenter(find.byKey(_splitter)),
    kind: PointerDeviceKind.mouse,
  );
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(Offset(dx, 0));
    await tester.pump();
  }
  await gesture.up();
  await tester.pump(kDoubleTapTimeout);
  await _settle(tester);
}

/// Every element mounting [container] in an `UncontrolledProviderScope`.
Finder _scopesOver(ProviderContainer container) => find.byWidgetPredicate(
  (w) => w is UncontrolledProviderScope && identical(w.container, container),
  skipOffstage: false,
);

ProviderContainer _tabContainer(WidgetTester tester, crux.TabId id) =>
    WorkspaceRoot.of(
      tester.element(find.byType(ViewerScaffold)),
    ).tabs.containerFor(id);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('lintcrux_split_'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  final button = find.byKey(kTabBarSplitPaneRightButtonKey);

  testWidgets('the split button appears with a second tab in the one pane '
      'and carries the action name and its live shortcut', (tester) async {
    await _writeProjects(tester, dir, ['alpha', 'beta']);
    await _pumpWorkspace(tester, _SeededService(_onePane(dir, ['alpha'])));
    expect(
      button,
      findsNothing,
      reason:
          'one tab: a split would leave a '
          'pane empty',
    );

    await tester.runAsync(
      () => _root(tester)
          .read(workspaceProvider.notifier)
          .openTab(
            displayName: 'beta',
            payload: LintcruxTabPayload(
              projectPath: p.join(dir.path, 'beta.lintcrux'),
            ),
          ),
    );
    await _settle(tester);

    expect(button, findsOneWidget);
    final iconButton = tester.widget<CruxIconButton>(button);
    expect((iconButton.icon as Icon).icon, Icons.vertical_split);
    final label = L10N
        .of(
          tester.element(find.byType(ViewerScaffold)),
        )
        .actionSplitPaneRight;
    expect(label, 'Split Pane Right');
    // Ctrl+\ off macOS; the binding is read live, so a rebound shortcut
    // shows its new keys.
    expect(iconButton.tooltip, startsWith(label));
    expect(iconButton.tooltip, contains(r'\'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping it makes a second pane with a tab in each, on the '
      'resizable divider, and the button goes', (tester) async {
    await _writeProjects(tester, dir, ['alpha', 'beta']);
    await _pumpWorkspace(
      tester,
      _SeededService(_onePane(dir, ['alpha', 'beta'])),
    );
    expect(_workspace(tester).panes, hasLength(1));
    expect(find.byKey(_splitter), findsNothing);

    await tester.tap(button);
    await _settle(tester);

    final ws = _workspace(tester);
    expect(ws.panes, hasLength(2));
    expect(
      ws.panes.map((pane) => ws.tabsForPane(pane.id).length),
      everyElement(1),
      reason: 'no pane is left empty',
    );
    expect(find.byType(crux.CruxResizablePaneRow), findsOneWidget);
    expect(find.byKey(_splitter), findsOneWidget);
    expect(find.byType(ProjectTabContent), findsNWidgets(2));
    expect(button, findsNothing, reason: 'split already: no dead control');
    expect(ws.splitFraction, isNull, reason: 'a new split starts even');
    expect(tester.takeException(), isNull);
  });

  testWidgets('dragging the divider resizes the panes and stores the ratio '
      'when the drag ends; a double-click restores the even split', (
    tester,
  ) async {
    await _writeProjects(tester, dir, ['alpha', 'beta']);
    await _pumpWorkspace(tester, _SeededService(_twoPanes(dir)));
    expect(_workspace(tester).splitFraction, isNull);
    final contents = find.byType(ProjectTabContent);
    final leftBefore = tester.getSize(contents.first).width;
    final rightBefore = tester.getSize(contents.last).width;
    expect(leftBefore, closeTo(rightBefore, 1));

    await _dragDivider(tester, -40, 8);

    final leftAfter = tester.getSize(contents.first).width;
    final rightAfter = tester.getSize(contents.last).width;
    expect(leftAfter, lessThan(leftBefore - 200));
    expect(rightAfter, greaterThan(rightBefore + 200));
    final stored = _workspace(tester).splitFraction;
    expect(stored, isNotNull);
    expect(stored, lessThan(0.5));

    await tester.tap(find.byKey(_splitter));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(_splitter));
    await _settle(tester);
    expect(_workspace(tester).splitFraction, isNull);
    expect(
      tester.getSize(contents.first).width,
      closeTo(tester.getSize(contents.last).width, 1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the ratio is in the saved workspace file and a relaunch '
      'restores it', (tester) async {
    final wsDir = Directory(p.join(dir.path, 'ws'))..createSync();
    WorkspaceService service() => WorkspaceService(
      codec: const LintcruxWorkspaceCodec(),
      directoryFactory: () async => wsDir,
    );
    await _writeProjects(tester, dir, ['alpha', 'beta']);
    await tester.runAsync(() => service().save(_twoPanes(dir)));

    await _pumpWorkspace(tester, service());
    expect(_workspace(tester).panes, hasLength(2));
    await _dragDivider(tester, 40, 6);
    final stored = _workspace(tester).splitFraction;
    expect(stored, isNotNull);
    expect(stored, greaterThan(0.5));
    final leftWidth = tester
        .getSize(find.byType(ProjectTabContent).first)
        .width;

    await tester.runAsync(
      () => _root(tester).read(workspaceProvider.notifier).flushPendingSave(),
    );
    final file = File(p.join(wsDir.path, 'workspace.json'));
    final json =
        jsonDecode(await tester.runAsync(file.readAsString) ?? '{}')
            as Map<String, Object?>;
    expect(json['splitFraction'], closeTo(stored!, 1e-9));

    // Relaunch on the saved file.
    await tester.pumpWidget(const SizedBox());
    await _pumpWorkspace(tester, service());
    expect(_workspace(tester).panes, hasLength(2));
    expect(_workspace(tester).splitFraction, closeTo(stored, 1e-9));
    expect(
      tester.getSize(find.byType(ProjectTabContent).first).width,
      closeTo(leftWidth, 1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the tab container double-mount guard: one split button per '
      'pane that can split, none inside a tab, none for a kept-alive tab, and '
      'no tab container mounted twice', (tester) async {
    await _writeProjects(tester, dir, ['alpha', 'beta', 'gamma']);
    final document = _onePane(dir, ['alpha', 'beta', 'gamma']);
    await _pumpWorkspace(tester, _SeededService(document));
    // Show every tab once so each content is built and kept alive offstage.
    final notifier = _root(tester).read(workspaceProvider.notifier);
    for (final tab in [...document.tabs.skip(1), document.tabs.first]) {
      await tester.runAsync(() => notifier.setActiveTab(tab.id));
      await _settle(tester);
    }
    expect(
      find.byType(ProjectTabContent, skipOffstage: false),
      findsNWidgets(3),
    );

    // One button for the one pane, on screen or off.
    expect(button, findsOneWidget);
    expect(
      find.byKey(kTabBarSplitPaneRightButtonKey, skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(ProjectTabContent, skipOffstage: false),
        matching: find.byKey(
          kTabBarSplitPaneRightButtonKey,
          skipOffstage: false,
        ),
        skipOffstage: false,
      ),
      findsNothing,
      reason: 'the button belongs to the pane, not to a tab',
    );
    for (final tab in document.tabs) {
      expect(
        _scopesOver(_tabContainer(tester, tab.id)),
        findsOneWidget,
        reason: '${tab.displayName}: one scope over its container',
      );
    }

    // Split: two panes, one divider for the window, no button, and exactly
    // one scope over each visible tab's container. The two-pane row is a new
    // subtree, so a tab not shown since is built again only when shown; it
    // may have no scope, never two.
    await tester.tap(button);
    await _settle(tester);
    final split = _workspace(tester);
    expect(split.panes, hasLength(2));
    expect(find.byType(crux.CruxResizablePaneRow), findsOneWidget);
    expect(find.byKey(_splitter, skipOffstage: false), findsOneWidget);
    expect(
      find.byKey(kTabBarSplitPaneRightButtonKey, skipOffstage: false),
      findsNothing,
    );
    final visible = {for (final pane in split.panes) pane.activeTabId};
    expect(visible, hasLength(2));
    for (final tab in split.tabs) {
      final scopes = _scopesOver(_tabContainer(tester, tab.id)).evaluate();
      expect(
        scopes.length,
        visible.contains(tab.id) ? 1 : lessThanOrEqualTo(1),
        reason: '${tab.displayName}: one scope over its container, split',
      );
    }
    expect(find.byType(ProjectTabContent), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
