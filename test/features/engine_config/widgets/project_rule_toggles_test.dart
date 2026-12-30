// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/features/engine_config/widgets/project_rule_toggles.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';
import 'package:path/path.dart' as p;

// Settings > Engines: the switch that turns `netlist/initial-value` on for
// the open project writes the one line a user could write by hand
// (`perEngineOptions.netlist.rules`), and turning it off leaves the file as
// it was.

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
    for (final s in tester.widgetList<Switch>(find.byType(Switch))) {
      expect(s.onChanged, isNull);
    }
    expect(find.byType(Switch), findsNWidgets(2));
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
        ]) {
          expect(find.text(text), findsOneWidget, reason: text);
        }
        expect(l10n.engineConfigRuleInitialValueHelp, contains('EX2478'));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
