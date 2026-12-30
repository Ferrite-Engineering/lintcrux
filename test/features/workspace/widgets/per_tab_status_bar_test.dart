// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// LOCALE_SWEEP_EXEMPT: structural test of where the bars are mounted (one
// per tab, inside the tab's scope, F6 order); the bar's own every-locale
// sweep is in lintcrux_status_bar_test.dart.

// One status bar per tab, as in WaveCrux, NetCrux and SimCrux, on the real
// workspace screen: with two panes split each pane's tab shows its own file
// and tally; a kept-alive tab keeps its own bar offstage and no bar is
// mounted outside a tab or a second time over a tab's container; the empty
// canvas shows the idle bar; and F6 reaches each pane's bar after the panes,
// in reading order.

import 'dart:convert';
import 'dart:io';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_license/crux_license.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_status_bar/crux_status_bar.dart';
import 'package:crux_workspace/crux_workspace.dart' as crux;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/lintcrux_tab_payload.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/features/project/providers/project_picker_provider.dart';
import 'package:lintcrux/features/project/services/project_picker.dart';
import 'package:lintcrux/features/workspace/providers/workspace_provider.dart';
import 'package:lintcrux/features/workspace/widgets/lintcrux_toolbar.dart';
import 'package:lintcrux/features/workspace/widgets/project_tab_content.dart';
import 'package:lintcrux/features/workspace/widgets/viewer_scaffold.dart';
import 'package:lintcrux/features/workspace/widgets/workspace_root.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/engine_registry_provider.dart';
import 'package:lintcrux/services/violations/violation_store_provider.dart';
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

/// Two panes: `alpha` (and, when asked, a second tab `gamma` behind it) on
/// the left, `beta` on the right.
class _Split {
  final paneA = crux.PaneId.generate();
  final paneB = crux.PaneId.generate();
  final alpha = crux.TabId.generate();
  final beta = crux.TabId.generate();
  final gamma = crux.TabId.generate();

  Workspace document(Directory dir, {bool withGamma = false}) {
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
      tabs: [
        tab(alpha, 'alpha', paneA),
        if (withGamma) tab(gamma, 'gamma', paneA),
        tab(beta, 'beta', paneB),
      ],
      panes: [
        crux.WorkspacePane(id: paneA, activeTabId: alpha),
        crux.WorkspacePane(id: paneB, activeTabId: beta),
      ],
      activePaneId: paneA,
    );
  }
}

Violation _finding(Severity severity, int line) => Violation(
  engineId: 'verilator',
  ruleId: 'verilator/RULE$line',
  severity: severity,
  message: 'finding $line',
  location: SourceLocation(file: '/w/top.sv', line: line, column: 1),
);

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
Future<void> _settleHydration(WidgetTester tester) async {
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
  Workspace document, {
  List<Override> overrides = const [],
}) async {
  tester.view
    ..physicalSize = const Size(2400, 1000)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...telemetryDeclinedOverrides(),
        workspaceServiceProvider.overrideWithValue(_SeededService(document)),
        engineRegistryProvider.overrideWithValue(EngineRegistry(const [])),
        projectPickerProvider.overrideWithValue(_IdlePicker()),
        recentProjectsSeed(),
        ...overrides,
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
  await _settleHydration(tester);
}

ProviderContainer _tab(WidgetTester tester, crux.TabId id) => WorkspaceRoot.of(
  tester.element(find.byType(ViewerScaffold)),
).tabs.containerFor(id);

ProviderContainer _root(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(ViewerScaffold)),
  listen: false,
);

/// The content of the tab whose container is [container].
Finder _contentOf(ProviderContainer container, {bool skipOffstage = true}) =>
    find.byElementPredicate(
      (e) =>
          e.widget is ProjectTabContent &&
          identical(ProviderScope.containerOf(e, listen: false), container),
      skipOffstage: skipOffstage,
    );

Finder _barOf(ProviderContainer container, {bool skipOffstage = true}) =>
    find.descendant(
      of: _contentOf(container, skipOffstage: skipOffstage),
      matching: find.byType(CruxStatusBar, skipOffstage: skipOffstage),
      skipOffstage: skipOffstage,
    );

const _alphaTally = '2 total · 0 errors · 2 warnings · 0 notes · 0 waived';
const _betaTally = '1 total · 1 errors · 0 warnings · 0 notes · 0 waived';

void _seedCounts(WidgetTester tester, _Split split) {
  _tab(tester, split.alpha).read(violationStoreProvider).replaceFromEngine(
    'verilator',
    [
      _finding(Severity.warning, 1),
      _finding(Severity.warning, 2),
    ],
  );
  _tab(
    tester,
    split.beta,
  ).read(violationStoreProvider).replaceFromEngine('verilator', [
    _finding(Severity.error, 3),
  ]);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('lintcrux_bar_'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('two panes split: each pane shows its own bar, with its own file '
      'and its own counts', (tester) async {
    final split = _Split();
    await _writeProjects(tester, dir, ['alpha', 'beta']);
    await _pumpWorkspace(tester, split.document(dir));
    _seedCounts(tester, split);
    await tester.pumpAndSettle();

    expect(find.byType(CruxStatusBar), findsNWidgets(2));
    for (final (id, file, tally, other) in [
      (split.alpha, 'alpha.lintcrux', _alphaTally, _betaTally),
      (split.beta, 'beta.lintcrux', _betaTally, _alphaTally),
    ]) {
      final bar = _barOf(_tab(tester, id));
      expect(bar, findsOneWidget, reason: file);
      // The file segment is the bare file name, as WaveCrux shows its
      // waveform file: no label before it.
      expect(
        find.descendant(of: bar, matching: find.text(file)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.text(tally)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.text(other)),
        findsNothing,
      );
      expect(
        tester.widget<CruxStatusBar>(bar).semanticsLabel,
        'Status bar',
        reason: file,
      );
      // Its own keyboard region, inside the tab.
      expect(
        find.descendant(
          of: _contentOf(_tab(tester, id)),
          matching: find.ancestor(
            of: bar,
            matching: find.byType(CruxFocusRegion),
          ),
        ),
        findsOneWidget,
        reason: file,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('exactly one bar per tab: a kept-alive tab keeps its own '
      'offstage, none is mounted outside a tab, and no tab container is '
      'mounted twice', (tester) async {
    final split = _Split();
    await _writeProjects(tester, dir, ['alpha', 'beta', 'gamma']);
    await _pumpWorkspace(tester, split.document(dir, withGamma: true));
    // Show gamma once so its content is built, then go back to alpha: the
    // pane keeps gamma's content alive, offstage.
    final notifier = _root(tester).read(workspaceProvider.notifier);
    await tester.runAsync(() => notifier.setActiveTab(split.gamma));
    await _settleHydration(tester);
    await tester.runAsync(() => notifier.setActiveTab(split.alpha));
    await tester.pumpAndSettle();
    _seedCounts(tester, split);
    await tester.pumpAndSettle();

    // One bar for each tab on screen.
    expect(find.byType(CruxStatusBar), findsNWidgets(2));
    expect(_barOf(_tab(tester, split.alpha)), findsOneWidget);
    expect(_barOf(_tab(tester, split.beta)), findsOneWidget);

    // Gamma's bar lives with gamma, offstage; every bar is inside its tab.
    expect(
      find.byType(CruxStatusBar, skipOffstage: false),
      findsNWidgets(3),
    );
    for (final id in [split.alpha, split.beta, split.gamma]) {
      final container = _tab(tester, id);
      expect(_barOf(container, skipOffstage: false), findsOneWidget);
      // The tab's container is mounted by its content's one scope and
      // nothing else: a second scope over it is what used to mark the tab's
      // widgets dirty mid-build.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is UncontrolledProviderScope &&
              identical(w.container, container),
          skipOffstage: false,
        ),
        findsOneWidget,
      );
    }

    // A change in one tab reaches its own bar only, without a mid-build
    // assertion. No duration: the frame builds before Riverpod's zero-delay
    // timers, so the pending rebuild flushes from inside the tab's scope.
    _tab(tester, split.alpha).read(violationStoreProvider).replaceFromEngine(
      'verilator',
      [_finding(Severity.note, 9)],
    );
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      find.descendant(
        of: _barOf(_tab(tester, split.alpha)),
        matching: find.text(
          '1 total · 0 errors · 0 warnings · 1 notes · 0 waived',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _barOf(_tab(tester, split.beta)),
        matching: find.text(_betaTally),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the empty canvas shows the idle bar, in a region of its own', (
    tester,
  ) async {
    await _pumpWorkspace(tester, Workspace.empty());

    expect(find.byType(CruxStatusBar), findsOneWidget);
    expect(find.text('No project open'), findsOneWidget);
    expect(
      tester.widget<CruxStatusBar>(find.byType(CruxStatusBar)).semanticsLabel,
      'Status bar',
    );
    expect(
      find.ancestor(
        of: find.byType(CruxStatusBar),
        matching: find.byType(CruxFocusRegion),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('F6 visits the toolbar, the panes, then each pane’s bar left '
      'to right, as WaveCrux orders its tab bottom chrome', (tester) async {
    // Under an educational licence each bar holds a control (the EDU chip),
    // so each is an F6 stop.
    final edu = CruxLicenseStatus(
      activation: CruxLicenseActivation.active,
      grant: LicenseGrant(
        issuerId: kEduLicenseIssuerId,
        tier: LicenseTier.edu,
        products: const {CruxProduct.lintCrux},
        licenseId: 'lic-1',
        email: 'student@example.edu',
        expiry: DateTime.utc(2027, 8, 2, 12),
      ),
    );
    final split = _Split();
    await _writeProjects(tester, dir, ['alpha', 'beta']);
    await _pumpWorkspace(
      tester,
      split.document(dir),
      overrides: [licenseStatusProvider.overrideWithValue(edu)],
    );

    final alpha = _tab(tester, split.alpha);
    final beta = _tab(tester, split.beta);
    String stop() {
      final context = FocusManager.instance.primaryFocus!.context!;
      final inBar =
          context.findAncestorWidgetOfExactType<CruxStatusBar>() != null;
      final inToolbar =
          context.findAncestorWidgetOfExactType<LintcruxToolbar>() != null;
      if (inToolbar) return 'toolbar';
      final container = ProviderScope.containerOf(context, listen: false);
      final tab = identical(container, alpha)
          ? 'alpha'
          : identical(container, beta)
          ? 'beta'
          : '?';
      final region = context.findAncestorStateOfType<State<CruxFocusRegion>>();
      return inBar ? 'bar:$tab' : 'pane:$tab#${region.hashCode}';
    }

    final stops = <String>[];
    for (var i = 0; i < 30; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      final s = stop();
      if (stops.isNotEmpty && s == stops.first) break;
      stops.add(s);
    }

    // One cycle, every region once.
    expect(stops.toSet(), hasLength(stops.length), reason: '$stops');
    expect(stops.first, 'toolbar', reason: '$stops');
    // Both panes' regions come before either bar: the bars sit on the bottom
    // row, which reading order visits last, left pane first.
    expect(stops.sublist(stops.length - 2), ['bar:alpha', 'bar:beta']);
    final panes = stops.sublist(1, stops.length - 2);
    expect(panes.where((s) => s.startsWith('pane:alpha')), isNotEmpty);
    expect(panes.where((s) => s.startsWith('pane:beta')), isNotEmpty);
    expect(panes.every((s) => s.startsWith('pane:')), isTrue, reason: '$stops');
  });
}
