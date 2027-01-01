// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crux_a11y/crux_a11y.dart';
import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/features/engine_config/widgets/project_rule_toggles.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';
import 'package:path/path.dart' as p;

// Settings > Engines: the switch that turns `netlist/initial-value` on for
// the open project writes the one line a user could write by hand
// (`perEngineOptions.netlist.rules`), and turning it off leaves the file as
// it was. The settings of lintcrux#72's rules (`strobeNames`,
// `enableFanOut`) are fields that write their own line the same way.

void main() {
  late Directory tmp;
  late String projectFile;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_rule_toggles_');
    projectFile = p.join(tmp.path, 'soc.lintcrux');
    File(projectFile).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': 'soc',
        'rootPath': '.',
        'perEngineOptions': <String, Object?>{
          'verilator': <String, Object?>{'wall': true},
        },
      }),
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    bool withProject = true,
  }) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    if (withProject) {
      container
          .read(currentProjectProvider.notifier)
          .load(
            LintProject(
              name: 'soc',
              rootPath: tmp.path,
              perEngineOptions: const {
                'verilator': <String, Object?>{'wall': true},
              },
            ),
            projectFilePath: projectFile,
          );
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: const [
            L10N.delegate,
            cruxMaterialLocalizationsDelegate,
            GlobalWidgetsLocalizations.delegate,
            cruxCupertinoLocalizationsDelegate,
          ],
          supportedLocales: L10N.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(child: ProjectRuleToggles()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// Waits until every queued project-file write has closed (writes are
  /// serialized, so an unchanged update queued last completes after them).
  Future<void> settleWrites(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    var saved = false;
    unawaited(
      container
          .read(currentProjectProvider.notifier)
          .updateProjectFile((authored) => authored)
          .whenComplete(() => saved = true),
    );
    for (var i = 0; i < 100 && !saved; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(saved, isTrue, reason: 'the save never completed');
  }

  Map<String, dynamic> onDisk() =>
      jsonDecode(File(projectFile).readAsStringSync()) as Map<String, dynamic>;

  final toggle = find.byKey(
    const ValueKey('projectRule-netlist/initial-value'),
  );
  final unresetToggle = find.byKey(
    const ValueKey('projectRule-netlist/unreset-control'),
  );
  Finder switchIn(Finder row) =>
      find.descendant(of: row, matching: find.byType(Switch));
  final namesField = find.descendant(
    of: find.byKey(const ValueKey('projectOption-strobeNames')),
    matching: find.byType(TextField),
  );
  final fanOutField = find.descendant(
    of: find.byKey(const ValueKey('projectOption-enableFanOut')),
    matching: find.byType(TextField),
  );

  testWidgets('the rule starts off, and its switch writes it to the project '
      'file and back', (tester) async {
    final container = await pump(tester);
    expect(find.text('netlist/initial-value'), findsOneWidget);
    expect(tester.widget<Switch>(switchIn(toggle)).value, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(
      container.read(currentProjectProvider)!.perEngineOptions['netlist'],
      <String, Object?>{
        'rules': <String>['initial-value'],
      },
    );
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
      'netlist': <String, Object?>{
        'rules': <String>['initial-value'],
      },
    });
    expect(tester.widget<Switch>(switchIn(toggle)).value, isTrue);
    expect(tester.widget<Switch>(switchIn(unresetToggle)).value, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(
      container.read(currentProjectProvider)!.perEngineOptions,
      isNot(contains('netlist')),
    );
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('netlist/unreset-control has its own switch, and both rules '
      'are written to the list in the order they were turned on', (
    tester,
  ) async {
    final container = await pump(tester);
    expect(find.text('netlist/unreset-control'), findsOneWidget);
    expect(tester.widget<Switch>(switchIn(unresetToggle)).value, isFalse);

    await tester.tap(unresetToggle);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
      'netlist': <String, Object?>{
        'rules': <String>['unreset-control', 'initial-value'],
      },
    });
    expect(tester.widget<Switch>(switchIn(unresetToggle)).value, isTrue);
    expect(tester.widget<Switch>(switchIn(toggle)).value, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a project the switches are disabled and say why', (
    tester,
  ) async {
    await pump(tester, withProject: false);
    final l10n = L10N.of(tester.element(find.byType(ProjectRuleToggles)));
    expect(find.text(l10n.engineConfigProjectRulesNoProject), findsOneWidget);
    expect(find.byType(Switch), findsNWidgets(6));
    for (final s in tester.widgetList<Switch>(find.byType(Switch))) {
      expect(s.onChanged, isNull);
    }
    expect(tester.widget<TextField>(namesField).enabled, isFalse);
    expect(tester.widget<TextField>(fanOutField).enabled, isFalse);
  });

  testWidgets('without a project the target family pop-up is disabled: it '
      'is announced as not enabled and opens no menu', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, withProject: false);
    final l10n = L10N.of(tester.element(find.byType(ProjectRuleToggles)));
    final picker = find.byKey(const ValueKey('projectRule-targetFamily'));
    expect(
      tester.widget<CruxPopUpButton<NetlistTargetFamily?>>(picker).onChanged,
      isNull,
    );
    await tester.ensureVisible(picker);
    await tester.pumpAndSettle();
    final button = find
        .descendant(of: picker, matching: find.byType(CruxPressable))
        .first;
    expect(
      tester.getSemantics(button),
      isSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );

    await tester.tap(picker, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text(l10n.engineConfigTargetFamilyXilinx), findsNothing);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });

  testWidgets('the lintcrux#72 rules have a switch each, and their settings '
      'a field beside them', (tester) async {
    await pump(tester);
    expect(find.text('netlist/strobe-from-logic'), findsOneWidget);
    expect(find.text('netlist/enable-from-logic'), findsOneWidget);
    // Empty fields: the hints show the defaults the rules then use.
    expect(
      tester.widget<TextField>(namesField).decoration?.hintText,
      'tick, *_tick, strobe*, *_stb, *_ce, clk_en',
    );
    expect(tester.widget<TextField>(fanOutField).decoration?.hintText, '4');
  });

  testWidgets('the fan-out threshold is saved as a number, and clearing it '
      'removes the line', (tester) async {
    final container = await pump(tester);
    await tester.enterText(fanOutField, '12');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(
      container.read(currentProjectProvider)!.perEngineOptions['netlist'],
      <String, Object?>{'enableFanOut': 12},
    );
    expect(
      (onDisk()['perEngineOptions'] as Map<String, dynamic>)['netlist'],
      <String, Object?>{'enableFanOut': 12},
    );

    await tester.enterText(fanOutField, '');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('a threshold that is not a whole number of 1 or more is not '
      'saved, and the field says why', (tester) async {
    final container = await pump(tester);
    final l10n = L10N.of(tester.element(find.byType(ProjectRuleToggles)));
    for (final bad in <String>['0', '-3', '2.5', 'many']) {
      await tester.enterText(fanOutField, bad);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await settleWrites(tester, container);
      expect(
        find.text(l10n.engineConfigEnableFanOutInvalid),
        findsOneWidget,
        reason: bad,
      );
      expect(
        container.read(currentProjectProvider)!.perEngineOptions,
        isNot(contains('netlist')),
        reason: bad,
      );
    }
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
    });
  });

  testWidgets('the signal names are saved as a list of patterns', (
    tester,
  ) async {
    final container = await pump(tester);
    await tester.enterText(namesField, 'tick, *_stb  pulse');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(
      (onDisk()['perEngineOptions'] as Map<String, dynamic>)['netlist'],
      <String, Object?>{
        'strobeNames': <String>['tick', '*_stb', 'pulse'],
      },
    );
  });

  testWidgets('text typed into a field that goes away while it has focus '
      '(Settings closed) is still saved', (tester) async {
    final container = await pump(tester);
    await tester.enterText(fanOutField, '9');
    await tester.enterText(namesField, 'pulse');
    await tester.pump();
    // Settings closes: the toggles leave the tree, the names field focused.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SizedBox())),
      ),
    );
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(
      (onDisk()['perEngineOptions'] as Map<String, dynamic>)['netlist'],
      <String, Object?>{
        'enableFanOut': 9,
        'strobeNames': <String>['pulse'],
      },
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('text the setting cannot take is not saved when the field goes '
      'away', (tester) async {
    final container = await pump(tester);
    await tester.enterText(fanOutField, 'many');
    await tester.pump();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SizedBox())),
      ),
    );
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
    });
  });

  testWidgets('a switch per netlist rule, lintcrux#63 rules included', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byType(Switch), findsNWidgets(6));
    expect(find.text('netlist/iob-flop'), findsOneWidget);
    expect(find.text('netlist/sync-in-srl'), findsOneWidget);
  });

  testWidgets('the target family pop-up writes the netlist targetFamily '
      'option and removes it again', (tester) async {
    final container = await pump(tester);
    final l10n = L10N.of(tester.element(find.byType(ProjectRuleToggles)));
    final picker = find.byKey(const ValueKey('projectRule-targetFamily'));
    expect(
      find.descendant(
        of: picker,
        matching: find.text(l10n.engineConfigTargetFamilyNone),
      ),
      findsOneWidget,
    );

    await tester.ensureVisible(picker);
    await tester.pumpAndSettle();
    // The same node the no-project test reads: here enabled, with a tap.
    final handle = tester.ensureSemantics();
    await tester.pump();
    expect(
      tester.getSemantics(
        find.descendant(of: picker, matching: find.byType(CruxPressable)).first,
      ),
      isSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.engineConfigTargetFamilyXilinx).last);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
      'netlist': <String, Object?>{'targetFamily': 'xilinx'},
    });

    await tester.ensureVisible(picker);
    await tester.pumpAndSettle();
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.engineConfigTargetFamilyNone).last);
    await tester.pumpAndSettle();
    await settleWrites(tester, container);
    expect(onDisk()['perEngineOptions'], <String, Object?>{
      'verilator': <String, Object?>{'wall': true},
    });
    expect(tester.takeException(), isNull);
  });

  group('locale sweep', () {
    for (final locale in const [
      Locale('en'),
      Locale('zh', 'CN'),
      Locale('zh'),
      Locale('ja'),
      Locale('ko'),
    ]) {
      testWidgets('renders its strings in $locale', (tester) async {
        await pump(tester, locale: locale);
        final l10n = L10N.of(tester.element(find.byType(ProjectRuleToggles)));
        for (final text in <String>[
          l10n.engineConfigProjectRulesHeader,
          l10n.engineConfigProjectRulesHelp,
          l10n.engineConfigRuleInitialValueHelp,
          l10n.engineConfigRuleUnresetControlHelp,
          l10n.engineConfigRuleStrobeFromLogicHelp,
          l10n.engineConfigRuleEnableFromLogicHelp,
          l10n.engineConfigStrobeNamesLabel,
          l10n.engineConfigStrobeNamesHelp,
          l10n.engineConfigEnableFanOutLabel,
          l10n.engineConfigEnableFanOutHelp(4),
          l10n.engineConfigRuleIobFlopHelp,
          l10n.engineConfigRuleSyncInSrlHelp,
          l10n.engineConfigTargetFamilyLabel,
          l10n.engineConfigTargetFamilyHelp,
        ]) {
          expect(find.text(text), findsOneWidget, reason: text);
          expect(text, isNot(contains('—')), reason: 'no em dashes');
        }
        expect(l10n.engineConfigEnableFanOutHelp(4), contains('4'));
        expect(l10n.engineConfigRuleInitialValueHelp, contains('EX2478'));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
