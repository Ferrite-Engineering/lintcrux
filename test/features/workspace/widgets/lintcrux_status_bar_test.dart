// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_license/crux_license.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_status_bar/crux_status_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/features/run/providers/lint_run_notifier.dart';
import 'package:lintcrux/features/violations/providers/violation_table_provider.dart';
import 'package:lintcrux/features/violations/providers/waived_violation_count_provider.dart';
import 'package:lintcrux/features/workspace/widgets/lintcrux_edu_status_chip.dart';
import 'package:lintcrux/features/workspace/widgets/lintcrux_status_bar.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';

class _StubProject extends CurrentProjectNotifier {
  _StubProject(this._project);
  final LintProject? _project;
  @override
  LintProject? build() => _project;
}

class _StubVisible extends VisibleViolationsNotifier {
  _StubVisible(this._list);
  final List<Violation> _list;
  @override
  List<Violation> build() => _list;
}

class _StubWaived extends WaivedViolationCountNotifier {
  @override
  int build() => 0;
}

class _StubRun extends LintRunNotifier {
  _StubRun({required this.running});
  final bool running;
  @override
  LintRunState build() => LintRunState(isRunning: running);
}

/// How many violations [_DerivedVisible] derives. Changing it leaves the
/// visible list due a rebuild that Riverpod flushes from a scope's `build`,
/// which is how the real list changes when a project or filter changes.
final _derivedCount = NotifierProvider<_Count, int>(_Count.new);

class _Count extends Notifier<int> {
  @override
  int build() => 0;

  // A setter reads worse here: the tests call it like the notifier method it
  // stands in for.
  // ignore: use_setters_to_change_properties
  void set(int value) => state = value;
}

class _DerivedVisible extends VisibleViolationsNotifier {
  @override
  List<Violation> build() =>
      List<Violation>.filled(ref.watch(_derivedCount), _warning);
}

const _warning = Violation(
  engineId: 'verilator',
  ruleId: 'verilator/UNUSEDSIGNAL',
  severity: Severity.warning,
  message: 'unused',
  location: SourceLocation(file: '/w/top.sv', line: 1, column: 1),
);

const _delegates = <LocalizationsDelegate<Object?>>[
  L10N.delegate,
  cruxMaterialLocalizationsDelegate,
  GlobalWidgetsLocalizations.delegate,
  cruxCupertinoLocalizationsDelegate,
];

/// [root] mounted as the window's scope, the way the workspace mounts it: tab
/// containers are its children, and the licence is read from it.
Widget _window(ProviderContainer root, Widget body) {
  return UncontrolledProviderScope(
    container: root,
    child: MaterialApp(
      localizationsDelegates: _delegates,
      supportedLocales: L10N.supportedLocales,
      home: Scaffold(body: body),
    ),
  );
}

ProviderContainer _rootContainer({CruxLicenseStatus? license}) =>
    ProviderContainer.test(
      overrides: [
        if (license != null) licenseStatusProvider.overrideWithValue(license),
      ],
    );

CruxLicenseStatus _license(LicenseTier tier) => CruxLicenseStatus(
  activation: CruxLicenseActivation.active,
  grant: LicenseGrant(
    issuerId: kEduLicenseIssuerId,
    tier: tier,
    products: const {CruxProduct.lintCrux},
    licenseId: 'lic-1',
    email: 'student@example.edu',
    expiry: DateTime.utc(2027, 8, 2, 12),
  ),
);

/// A tab's container, parented to [root] as `WorkspaceRoot` parents it.
ProviderContainer _tabContainer(
  ProviderContainer root, {
  String projectName = 'demo_soc',
}) {
  final container = ProviderContainer(
    parent: root,
    overrides: [
      currentProjectProvider.overrideWith(
        () => _StubProject(LintProject(name: projectName, rootPath: '/w')),
      ),
      visibleViolationsProvider.overrideWith(_DerivedVisible.new),
      waivedViolationCountProvider.overrideWith(_StubWaived.new),
      lintRunProvider.overrideWith(() => _StubRun(running: false)),
      _derivedCount.overrideWith(_Count.new),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// The tab bar under one scope carrying every value it reads.
Widget _harness({
  LintProject? project,
  List<Violation> violations = const <Violation>[],
  bool running = false,
  Locale? locale,
  CruxLicenseStatus? license,
}) {
  return ProviderScope(
    overrides: [
      if (license != null) licenseStatusProvider.overrideWithValue(license),
      currentProjectProvider.overrideWith(() => _StubProject(project)),
      visibleViolationsProvider.overrideWith(() => _StubVisible(violations)),
      waivedViolationCountProvider.overrideWith(_StubWaived.new),
      lintRunProvider.overrideWith(() => _StubRun(running: running)),
    ],
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: _delegates,
      supportedLocales: L10N.supportedLocales,
      home: const Scaffold(
        body: Column(children: <Widget>[Spacer(), LintcruxStatusBar()]),
      ),
    ),
  );
}

Widget _idle({CruxLicenseStatus? license}) => ProviderScope(
  overrides: [
    if (license != null) licenseStatusProvider.overrideWithValue(license),
  ],
  child: const MaterialApp(
    localizationsDelegates: _delegates,
    supportedLocales: L10N.supportedLocales,
    home: Scaffold(body: LintcruxIdleStatusBar()),
  ),
);

void main() {
  group('LintcruxStatusBar', () {
    testWidgets('mounts the shared CruxStatusBar with the violation summary', (
      tester,
    ) async {
      await tester.pumpWidget(_harness());
      await tester.pump();

      // Mounts on the shared cross-suite chrome.
      expect(find.byType(CruxStatusBar), findsOneWidget);
      // Live violation summary segment (existing violationStatusSummary key).
      expect(
        find.text('0 total · 0 errors · 0 warnings · 0 notes · 0 waived'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows the project and a run spinner while running', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          project: const LintProject(name: 'demo_soc', rootPath: '/w/demo'),
          running: true,
        ),
      );
      await tester.pump();

      expect(find.byType(CruxStatusBar), findsOneWidget);
      // No project file named: the project's name stands in for it.
      expect(find.text('demo_soc'), findsOneWidget);
      expect(find.byType(CruxStatusBusyIndicator), findsOneWidget);
    });

    // The suite's file segment: the bare file name, as WaveCrux shows its
    // waveform file, with no "File:" or "Project:" label.
    testWidgets('the file segment is the project file’s bare name', (
      tester,
    ) async {
      final root = _rootContainer();
      addTearDown(root.dispose);
      final tab = ProviderContainer(parent: root);
      addTearDown(tab.dispose);
      tab
          .read(currentProjectProvider.notifier)
          .load(
            const LintProject(name: 'demo_soc', rootPath: '/w/soc'),
            projectFilePath: '/w/soc/chip_top.lintcrux',
          );

      await tester.pumpWidget(
        _window(
          root,
          UncontrolledProviderScope(
            container: tab,
            child: const LintcruxStatusBar(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('chip_top.lintcrux'), findsOneWidget);
      expect(find.text('demo_soc'), findsNothing);
      expect(find.textContaining('/w/soc'), findsNothing);
      expect(find.textContaining('File'), findsNothing);
    });

    testWidgets('the idle bar says no project is open', (tester) async {
      await tester.pumpWidget(_idle());
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(CruxStatusBar), findsOneWidget);
      expect(find.text('No project open'), findsOneWidget);
    });

    // Both bars name their region the way every product in the suite does,
    // so a screen reader entering the bottom of a pane hears "Status bar".
    testWidgets('the tab bar carries the "Status bar" region label', (
      tester,
    ) async {
      await tester.pumpWidget(_harness());
      await tester.pump();
      expect(
        tester.widget<CruxStatusBar>(find.byType(CruxStatusBar)).semanticsLabel,
        'Status bar',
      );
    });

    testWidgets('the idle bar carries the "Status bar" region label', (
      tester,
    ) async {
      await tester.pumpWidget(_idle());
      await tester.pumpAndSettle();
      expect(
        tester.widget<CruxStatusBar>(find.byType(CruxStatusBar)).semanticsLabel,
        'Status bar',
      );
    });

    // The status bar is the suite's densest single row of text — a file
    // name, a five-part violation summary and a run indicator sharing one
    // line — which makes it the first place a longer CJK rendering overflows.
    // Additive: renders in every supported locale and asserts nothing throws,
    // without touching the assertions above, which are en-specific by design.
    for (final locale in L10N.supportedLocales) {
      testWidgets('renders without exceptions in ${locale.toLanguageTag()}', (
        tester,
      ) async {
        await tester.pumpWidget(
          _harness(locale: locale),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.byType(CruxStatusBar), findsOneWidget);
      });
    }
  });

  group('LintcruxStatusBar in a tab scope', () {
    testWidgets('shows the tab container it is mounted in', (tester) async {
      final root = _rootContainer();
      addTearDown(root.dispose);
      final container = _tabContainer(root);
      container.read(_derivedCount.notifier).set(3);

      await tester.pumpWidget(
        _window(
          root,
          UncontrolledProviderScope(
            container: container,
            child: const LintcruxStatusBar(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('demo_soc'), findsOneWidget);
      expect(
        find.text('3 total · 0 errors · 3 warnings · 0 notes · 0 waived'),
        findsOneWidget,
      );
    });

    // Two panes split, in miniature: each tab's bar reads its own scope, so
    // the two show different counts at once.
    testWidgets('two tab scopes side by side each show their own', (
      tester,
    ) async {
      final root = _rootContainer();
      addTearDown(root.dispose);
      final alpha = _tabContainer(root, projectName: 'alpha');
      final beta = _tabContainer(root, projectName: 'beta');
      alpha.read(_derivedCount.notifier).set(2);
      beta.read(_derivedCount.notifier).set(5);

      await tester.pumpWidget(
        _window(
          root,
          Row(
            children: [
              for (final c in [alpha, beta])
                Expanded(
                  child: UncontrolledProviderScope(
                    container: c,
                    child: const Column(
                      children: [Spacer(), LintcruxStatusBar()],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(CruxStatusBar), findsNWidgets(2));
      expect(find.text('alpha'), findsOneWidget);
      expect(find.text('beta'), findsOneWidget);
      expect(
        find.text('2 total · 0 errors · 2 warnings · 0 notes · 0 waived'),
        findsOneWidget,
      );
      expect(
        find.text('5 total · 0 errors · 5 warnings · 0 notes · 0 waived'),
        findsOneWidget,
      );

      // A change in one tab reaches only that tab's bar.
      alpha.read(_derivedCount.notifier).set(1);
      await tester.pump();
      expect(find.textContaining('1 total'), findsOneWidget);
      expect(find.textContaining('5 total'), findsOneWidget);
      expect(find.textContaining('2 total'), findsNothing);
    });

    // The bar shares its tab's one scope with the tab's content. It used to
    // sit outside the tab and mount a second scope over the same container;
    // Riverpod flushes a container from inside each of its scopes' builds, so
    // whichever of the two built first notified the other's widgets mid-build
    // and tripped Flutter's "setState() or markNeedsBuild() called during
    // build" assertion. The same guard on the real workspace screen, that
    // exactly one scope mounts each tab's container (an offstage tab's
    // included) and one bar sits in each tab, is in
    // per_tab_status_bar_test.dart ("exactly one bar per tab").
    testWidgets('shares the tab scope with the tab content without marking '
        'it dirty mid-build', (tester) async {
      final root = _rootContainer();
      addTearDown(root.dispose);
      final container = _tabContainer(root);

      await tester.pumpWidget(
        _window(
          root,
          UncontrolledProviderScope(
            container: container,
            child: Column(
              children: [
                Expanded(
                  child: Consumer(
                    builder: (context, ref, _) => Text(
                      '${ref.watch(visibleViolationsProvider).length} rows',
                    ),
                  ),
                ),
                const LintcruxStatusBar(),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('0 rows'), findsOneWidget);

      container.read(_derivedCount.notifier).set(2);
      // No duration: the frame builds before the zero-delay timers Riverpod
      // also arms, so the pending rebuild is flushed from inside the tab
      // scope's build — the path the assertion fires on.
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('2 rows'), findsOneWidget);
      expect(
        find.text('2 total · 0 errors · 2 warnings · 0 notes · 0 waived'),
        findsOneWidget,
      );
    });
  });

  // An educational licence says so at the right end of every bar: a tab's
  // bar, the idle bar, and the bar the imported-report window mounts. The
  // paid tiers and open core get nothing there.
  group('educational licence', () {
    const label = 'Non-commercial use · student@example.edu';

    testWidgets('the bar shows the chip, last in the trailing slot', (
      tester,
    ) async {
      await tester.pumpWidget(_harness(license: _license(LicenseTier.edu)));
      await tester.pump();

      expect(find.text(label), findsOneWidget);
      final bar = tester.widget<CruxStatusBar>(find.byType(CruxStatusBar));
      expect(bar.trailing.last, isA<LintcruxEduStatusChip>());
      expect(tester.takeException(), isNull);
    });

    for (final (name, license) in <(String, CruxLicenseStatus)>[
      ('open core', CruxLicenseStatus.openCore),
      ('Pro', _license(LicenseTier.pro)),
      ('Enterprise', _license(LicenseTier.enterprise)),
    ]) {
      testWidgets('the bar shows nothing at $name', (tester) async {
        await tester.pumpWidget(_harness(license: license));
        await tester.pump();

        expect(find.textContaining('Non-commercial'), findsNothing);
        expect(find.byType(EditionBadge), findsNothing);
      });
    }

    testWidgets('the idle bar shows the chip, last in the trailing slot', (
      tester,
    ) async {
      await tester.pumpWidget(_idle(license: _license(LicenseTier.edu)));
      await tester.pumpAndSettle();

      expect(find.text('No project open'), findsOneWidget);
      expect(find.text(label), findsOneWidget);
      final bar = tester.widget<CruxStatusBar>(find.byType(CruxStatusBar));
      expect(bar.trailing.last, isA<LintcruxEduStatusChip>());
    });

    testWidgets('a tab’s bar reads the licence its tab container inherits '
        'from the root', (tester) async {
      // The tab container overrides no licence; the Pro overlay overrides it
      // at the root, which every tab container is parented to.
      final root = _rootContainer(license: _license(LicenseTier.edu));
      addTearDown(root.dispose);
      final container = _tabContainer(root);

      await tester.pumpWidget(
        _window(
          root,
          UncontrolledProviderScope(
            container: container,
            child: const LintcruxStatusBar(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('demo_soc'), findsOneWidget);
      expect(find.text(label), findsOneWidget);
    });

    for (final locale in L10N.supportedLocales) {
      testWidgets('fits the bar in ${locale.toLanguageTag()}', (tester) async {
        await tester.pumpWidget(
          _harness(
            project: const LintProject(name: 'demo_soc', rootPath: '/w'),
            running: true,
            locale: locale,
            license: _license(LicenseTier.edu),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.textContaining('student@example.edu'), findsOneWidget);
      });
    }
  });
}
