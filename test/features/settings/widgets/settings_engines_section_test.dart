// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_theme/crux_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/elaboration_time_limit.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_binary_override.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/features/settings/providers/app_settings_provider.dart';
import 'package:lintcrux/features/settings/widgets/settings_engines_section.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/default_engine_registry.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/engine_registry_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Widget coverage for [SettingsEnginesSection] — the Settings → Engines
/// section: per-engine binary-source segmented controls, the custom-path
/// field + live probe (success / not-detected / thrown error), settings
/// persistence, and the standard locale sweep.
/// (`settings_screen_test.dart` only exercises the General / Appearance /
/// Editors rails; this file owns the Engines content.)
/// The engine row's path field: the first text field of the section. The
/// netlist rule settings further down (Signal names, Fan-out threshold) are
/// text fields too.
final Finder _pathField = find.byType(CruxTextField).first;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Widget wrap(
    Widget child, {
    Locale locale = const Locale('en'),
    List<Override> overrides = const [],
    ThemeData? theme,
  }) {
    return ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: theme,
        locale: locale,
        localizationsDelegates: const [
          L10N.delegate,
          cruxMaterialLocalizationsDelegate,
          GlobalWidgetsLocalizations.delegate,
          cruxCupertinoLocalizationsDelegate,
        ],
        supportedLocales: L10N.supportedLocales,
        home: Scaffold(body: child),
      ),
    );
  }

  L10N l10nOf(WidgetTester tester) =>
      L10N.of(tester.element(find.byType(SettingsEnginesSection)));

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(
        tester.element(find.byType(SettingsEnginesSection)),
      );

  Override registryWith(LintEngine engine) =>
      engineRegistryProvider.overrideWithValue(EngineRegistry([engine]));

  /// Switches the fake engine's row to the Custom source and reveals the
  /// path field + probe button.
  Future<void> switchToCustom(WidgetTester tester) async {
    await tester.tap(find.text(l10nOf(tester).engineConfigBinarySourceCustom));
    await tester.pump();
  }

  group('SettingsEnginesSection', () {
    testWidgets(
      'renders the binary-overrides header and one row per registered '
      'engine with the two source choices',
      (tester) async {
        await tester.pumpWidget(wrap(const SettingsEnginesSection()));
        await tester.pump();
        final l10n = l10nOf(tester);
        expect(
          find.text(l10n.engineConfigBinaryOverridesHeader),
          findsOneWidget,
        );
        // The default registry ships nine open-core engines, six binaries
        // and one plugin (checkrtl); each of those seven rows renders the
        // engine display name plus the segmented choices.
        //
        // CDC has no row: it has no binary of its own — it runs yosys, the
        // binary the Yosys check row configures — so a CDC row would offer a
        // path nothing reads.
        expect(find.text('Verilator'), findsOneWidget);
        expect(find.text('Verible'), findsOneWidget);
        expect(find.text('Slang'), findsOneWidget);
        expect(find.text('Yosys check'), findsOneWidget);
        expect(find.text('CDC'), findsNothing);
        // The plugin row says what it is.
        expect(find.text('checkrtl'), findsOneWidget);
        expect(find.text(l10n.engineConfigPluginHelp), findsOneWidget);
        expect(
          find.text(l10n.engineConfigBinarySourceAuto),
          findsNWidgets(7),
        );
        // No Bundled choice: no engine binaries ship, so it would resolve
        // exactly as Auto-detect does.
        for (final button
            in tester.widgetList<CruxSegmentedControl<EngineBinarySource>>(
              find.byType(CruxSegmentedControl<EngineBinarySource>),
            )) {
          expect(
            button.segments.map((s) => s.value),
            [EngineBinarySource.system, EngineBinarySource.custom],
          );
        }
        expect(
          find.text(l10n.engineConfigBinarySourceCustom),
          findsNWidgets(7),
        );
        // Regression: the severity-override list at the bottom of the
        // card must lay out inside the section's unbounded scrollable
        // once the rule database resolves (its Expanded used to throw
        // RenderFlex-unbounded here and blank the whole section).
        await tester.pump();
        expect(
          find.text(l10n.engineConfigSeverityOverridesHeader),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a setting saved as Bundled shows as Auto-detect and is kept',
      (tester) async {
        final engine = _FakeEngine();
        await tester.pumpWidget(
          wrap(
            const SettingsEnginesSection(),
            overrides: [registryWith(engine)],
          ),
        );
        await tester.pump();
        containerOf(tester)
            .read(appSettingsProvider.notifier)
            .setEngineBinaryOverride(
              engine.id,
              const EngineBinaryOverride(source: EngineBinarySource.bundled),
            );
        await tester.pump();

        final button = tester.widget<CruxSegmentedControl<EngineBinarySource>>(
          find.byType(CruxSegmentedControl<EngineBinarySource>),
        );
        expect(button.selected, EngineBinarySource.system);
        // Only the display maps it; the saved value is untouched.
        expect(
          containerOf(
            tester,
          ).read(appSettingsProvider).engineBinaryOverrideFor(engine.id).source,
          EngineBinarySource.bundled,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'the checkrtl row names a plugin file and probes it in Yosys',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const SettingsEnginesSection(),
            overrides: [registryWith(CheckrtlEngine())],
          ),
        );
        await tester.pump();
        final l10n = l10nOf(tester);
        expect(find.text(l10n.engineConfigPluginHelp), findsOneWidget);

        await switchToCustom(tester);
        expect(find.text(l10n.engineConfigPluginPathLabel), findsOneWidget);
        expect(find.text(l10n.engineConfigBinaryPathLabel), findsNothing);

        // No file named yet: the probe says so without starting Yosys.
        await tester.tap(find.text(l10n.engineConfigBinaryProbeButton));
        await tester.pump();
        await tester.pump();
        expect(find.text('no checkrtl plugin is configured'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'selecting Custom reveals the path field and persists the override',
      (tester) async {
        final engine = _FakeEngine();
        await tester.pumpWidget(
          wrap(
            const SettingsEnginesSection(),
            overrides: [registryWith(engine)],
          ),
        );
        await tester.pump();
        final l10n = l10nOf(tester);
        expect(find.text(l10n.engineConfigBinaryPathLabel), findsNothing);

        await switchToCustom(tester);
        expect(find.text(l10n.engineConfigBinaryPathLabel), findsOneWidget);
        expect(find.text(l10n.engineConfigBinaryProbeButton), findsOneWidget);
        expect(
          containerOf(
            tester,
          ).read(appSettingsProvider).engineBinaryOverrideFor(engine.id).source,
          EngineBinarySource.custom,
        );
      },
    );

    testWidgets(
      'probing a custom path persists the path and surfaces the detected '
      'version',
      (tester) async {
        final engine = _FakeEngine();
        await tester.pumpWidget(
          wrap(
            const SettingsEnginesSection(),
            overrides: [registryWith(engine)],
          ),
        );
        await tester.pump();
        await switchToCustom(tester);

        await tester.enterText(_pathField, '/opt/fake/bin/fake');
        await tester.tap(
          find.text(l10nOf(tester).engineConfigBinaryProbeButton),
        );
        await tester.pump();
        await tester.pump();

        expect(engine.probedConfigs, hasLength(1));
        expect(
          find.text(l10nOf(tester).engineConfigBinaryProbeSuccess('5.020')),
          findsOneWidget,
        );
        final persisted = containerOf(
          tester,
        ).read(appSettingsProvider).engineBinaryOverrideFor(engine.id);
        expect(persisted.source, EngineBinarySource.custom);
        expect(persisted.path, '/opt/fake/bin/fake');
      },
    );

    testWidgets(
      'under the Crux Desktop theme the path label stays visible while the '
      'field holds a path, and names the field',
      (tester) async {
        final semantics = tester.ensureSemantics();
        // The test font's glyphs are far wider than a real UI font, so the
        // Yosys time-limit control (not under test) overflows its row here;
        // any other error still fails the test.
        final previousOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          if (details.exceptionAsString().contains('overflowed')) return;
          previousOnError?.call(details);
        };
        addTearDown(() => FlutterError.onError = previousOnError);
        final engine = _FakeEngine();
        await tester.pumpWidget(
          wrap(
            const SettingsEnginesSection(),
            overrides: [registryWith(engine)],
            theme: cruxThemeForDevice(
              colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
              highContrast: false,
              mobile: ThemeData.new,
              platform: TargetPlatform.macOS,
              isWeb: false,
            ),
          ),
        );
        await tester.pump();
        await switchToCustom(tester);
        await tester.enterText(_pathField, '/opt/fake/bin/fake');
        await tester.pump();

        final label = l10nOf(tester).engineConfigBinaryPathLabel;
        // The row's own label: the field carries no labelText of its own,
        // which the desktop theme would hide once it holds a value.
        expect(find.text(label), findsOneWidget);
        // The accessible name is the same label the field had.
        final node = tester.getSemantics(
          find.descendant(of: _pathField, matching: find.byType(EditableText)),
        );
        expect(node.label, contains(label));
        expect(node.value, '/opt/fake/bin/fake');
        semantics.dispose();
      },
    );

    testWidgets('an undetected binary surfaces the probe-failure hint', (
      tester,
    ) async {
      final engine = _FakeEngine(version: null);
      await tester.pumpWidget(
        wrap(
          const SettingsEnginesSection(),
          overrides: [registryWith(engine)],
        ),
      );
      await tester.pump();
      await switchToCustom(tester);

      await tester.tap(find.text(l10nOf(tester).engineConfigBinaryProbeButton));
      await tester.pump();
      await tester.pump();

      expect(
        find.text(l10nOf(tester).engineConfigBinaryProbeFailure),
        findsOneWidget,
      );
    });

    testWidgets('a probe that throws surfaces the thrown error text', (
      tester,
    ) async {
      final engine = _FakeEngine(throwOnDetect: true);
      await tester.pumpWidget(
        wrap(
          const SettingsEnginesSection(),
          overrides: [registryWith(engine)],
        ),
      );
      await tester.pump();
      await switchToCustom(tester);

      await tester.tap(find.text(l10nOf(tester).engineConfigBinaryProbeButton));
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('probe exploded'), findsOneWidget);
    });

    testWidgets(
      'the Yosys time limit offers Automatic, Extended and No limit, starts '
      'at Automatic, and saves a choice',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const SettingsEnginesSection(),
            overrides: [registryWith(_FakeEngine())],
          ),
        );
        await tester.pump();
        final l10n = l10nOf(tester);
        expect(
          find.text(l10n.settingsElaborationTimeLimitLabel),
          findsOneWidget,
        );
        expect(
          find.text(l10n.settingsElaborationTimeLimitDescription),
          findsOneWidget,
        );
        final control = find.byType(
          CruxSegmentedControl<ElaborationTimeLimit>,
        );
        expect(
          tester
              .widget<CruxSegmentedControl<ElaborationTimeLimit>>(control)
              .segments
              .map((s) => s.value),
          ElaborationTimeLimit.values,
        );
        expect(
          tester
              .widget<CruxSegmentedControl<ElaborationTimeLimit>>(control)
              .selected,
          ElaborationTimeLimit.automatic,
        );

        await tester.tap(find.text(l10n.settingsElaborationTimeLimitExtended));
        await tester.pump();
        expect(
          containerOf(tester).read(appSettingsProvider).elaborationTimeLimit,
          ElaborationTimeLimit.extended,
        );
        expect(
          tester
              .widget<CruxSegmentedControl<ElaborationTimeLimit>>(control)
              .selected,
          ElaborationTimeLimit.extended,
        );

        await tester.tap(find.text(l10n.settingsElaborationTimeLimitNone));
        await tester.pump();
        expect(
          containerOf(tester).read(appSettingsProvider).elaborationTimeLimit,
          ElaborationTimeLimit.none,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('SettingsEnginesSection locale sweep', () {
    for (final locale in const [
      Locale('en'),
      Locale('zh', 'CN'),
      Locale('zh'),
      Locale('ja'),
      Locale('ko'),
    ]) {
      testWidgets('renders localized chrome without exceptions in $locale', (
        tester,
      ) async {
        final engine = _FakeEngine();
        await tester.pumpWidget(
          wrap(
            const SettingsEnginesSection(),
            locale: locale,
            overrides: [registryWith(engine)],
          ),
        );
        await tester.pump();
        final l10n = l10nOf(tester);
        expect(
          find.text(l10n.engineConfigBinaryOverridesHeader),
          findsOneWidget,
        );
        expect(find.text(l10n.engineConfigBinarySourceAuto), findsOneWidget);
        expect(find.text(l10n.engineConfigBinarySourceCustom), findsOneWidget);
        for (final label in <String>[
          l10n.settingsElaborationTimeLimitLabel,
          l10n.settingsElaborationTimeLimitAutomatic,
          l10n.settingsElaborationTimeLimitExtended,
          l10n.settingsElaborationTimeLimitNone,
        ]) {
          expect(find.text(label), findsOneWidget, reason: label);
        }

        // The help text names exactly the engines the control governs: the
        // ones that elaborate with Yosys (ParallelEngineRunner.timeoutFor).
        // Engine names stay untranslated in every locale.
        final description = l10n.settingsElaborationTimeLimitDescription;
        for (final e in defaultEngineRegistry().engines) {
          expect(
            description.contains(e.displayName),
            e.capabilities.elaboratesWithYosys,
            reason:
                '$locale: ${e.displayName} '
                '(elaboratesWithYosys: ${e.capabilities.elaboratesWithYosys})',
          );
        }

        await switchToCustom(tester);
        expect(find.text(l10n.engineConfigBinaryPathLabel), findsOneWidget);
        expect(find.text(l10n.engineConfigBinaryProbeButton), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

/// Deterministic [LintEngine] double for the probe flows.
class _FakeEngine extends LintEngine {
  _FakeEngine({this.version = '5.020', this.throwOnDetect = false});

  final String? version;
  final bool throwOnDetect;
  final List<EngineBinaryConfig> probedConfigs = [];

  @override
  String get id => 'fakeengine';

  @override
  String get displayName => 'Fake Engine';

  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async {
    probedConfigs.add(config);
    if (throwOnDetect) throw StateError('probe exploded');
    return version;
  }

  @override
  Stream<Violation> run(LintRunRequest request) =>
      const Stream<Violation>.empty();

  @override
  void cancel() {}

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.systemVerilog},
  );
}
