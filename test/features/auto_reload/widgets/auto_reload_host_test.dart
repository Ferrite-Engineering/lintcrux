// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_material/crux_material_localizations.dart';
import 'package:crux_settings/crux_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/features/auto_reload/providers/auto_reload_controller.dart';
import 'package:lintcrux/features/auto_reload/widgets/auto_reload_host.dart';
import 'package:lintcrux/features/run/providers/lint_run_notifier.dart';
import 'package:lintcrux/features/settings/providers/app_settings_provider.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/engine_registry_provider.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';

import '../../../support/telemetry_test_store.dart';

/// Records every path the controller watches and lets a test fire a
/// modification on it.
class _FakeWatch {
  final List<String> requested = <String>[];
  final Map<String, StreamController<FileSystemEvent>> _streams =
      <String, StreamController<FileSystemEvent>>{};

  Stream<FileSystemEvent> call(String path) {
    requested.add(path);
    return (_streams[path] = StreamController<FileSystemEvent>.broadcast())
        .stream;
  }

  void modify(String path) =>
      _streams[path]?.add(FileSystemModifyEvent(path, false, true));
}

const _project = LintProject(
  name: 'demo',
  rootPath: '/proj',
  sourceFiles: <String>['/proj/a.sv'],
);

void main() {
  late _FakeWatch watch;
  late ValueNotifier<bool> hostMounted;

  setUp(() {
    watch = _FakeWatch();
    hostMounted = ValueNotifier<bool>(true);
  });
  tearDown(() => hostMounted.dispose());

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    AutoReloadMode mode = AutoReloadMode.prompt,
    Locale locale = const Locale('en'),
    bool screenReader = false,
  }) async {
    if (screenReader) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
    }
    final container = ProviderContainer(
      overrides: [
        ...telemetryDeclinedOverrides(),
        engineRegistryProvider.overrideWithValue(EngineRegistry(const [])),
        autoReloadWatchFactoryProvider.overrideWithValue(watch.call),
        // Only the scripted events: no polling backstop.
        autoReloadPollIntervalProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    container.read(currentProjectProvider.notifier).load(_project);
    container.read(appSettingsProvider.notifier).setAutoReloadMode(mode);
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
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: hostMounted,
              builder: (_, mounted, _) => mounted
                  ? const AutoReloadHost(child: SizedBox())
                  : const SizedBox(),
            ),
          ),
        ),
      ),
    );
    return container;
  }

  /// Advances past the watcher's debounce and the controller's coalesce
  /// window, then lets the resulting frame build.
  Future<void> settleWatch(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
  }

  testWidgets('mounting the host starts watching the project sources', (
    tester,
  ) async {
    await pump(tester);
    expect(watch.requested, ['/proj/a.sv']);
  });

  testWidgets('Do nothing in Settings starts no watcher', (tester) async {
    await pump(tester, mode: AutoReloadMode.off);
    expect(watch.requested, isEmpty);
  });

  testWidgets('prompt mode offers Re-run now, which runs the engines', (
    tester,
  ) async {
    final container = await pump(tester);
    watch.modify('/proj/a.sv');
    await settleWatch(tester);
    // Let the banner finish sliding in before tapping its action.
    await tester.pump(const Duration(seconds: 1));

    final l10n = L10N.of(tester.element(find.byType(AutoReloadHost)));
    expect(find.text(l10n.autoReloadPromptMessage), findsOneWidget);
    expect(container.read(lintRunProvider).runFinishedAt, isNull);

    await tester.tap(find.text(l10n.autoReloadActionRerun));
    await tester.pumpAndSettle();
    expect(container.read(lintRunProvider).runFinishedAt, isNotNull);
    expect(container.read(pendingReloadProvider), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('prompt mode can be declined: Ignore closes it and runs '
      'nothing', (tester) async {
    // The prompt used to be a snack bar whose only button was Re-run, which
    // never timed out and could not be declined.
    final container = await pump(tester);
    watch.modify('/proj/a.sv');
    await settleWatch(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(kCruxReloadPromptKey), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    await tester.tap(find.byKey(kCruxReloadPromptIgnoreKey));
    await tester.pumpAndSettle();
    expect(find.byKey(kCruxReloadPromptKey), findsNothing);
    expect(container.read(pendingReloadProvider), isFalse);
    expect(container.read(lintRunProvider).runFinishedAt, isNull);
    expect(tester.takeException(), isNull);
  });

  group('the banner follows its host', () {
    Future<void> raise(WidgetTester tester) async {
      watch.modify('/proj/a.sv');
      await settleWatch(tester);
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('shown when pending turns true', (tester) async {
      final container = await pump(tester);
      await raise(tester);
      expect(find.byKey(kCruxReloadPromptKey), findsOneWidget);
      expect(container.read(pendingReloadProvider), isTrue);
    });

    testWidgets('hidden when pending clears elsewhere', (tester) async {
      final container = await pump(tester);
      await raise(tester);
      expect(find.byKey(kCruxReloadPromptKey), findsOneWidget);

      container
          .read(pendingReloadProvider.notifier)
          .markPending(pending: false);
      await tester.pumpAndSettle();
      expect(find.byKey(kCruxReloadPromptKey), findsNothing);
      expect(container.read(lintRunProvider).runFinishedAt, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a manual run closes the banner, so Re-run cannot start a '
        'second run', (tester) async {
      final container = await pump(tester);
      await raise(tester);
      expect(find.byKey(kCruxReloadPromptKey), findsOneWidget);

      // The toolbar's Run path: nothing but the run itself touches the flag.
      await container.read(lintRunProvider.notifier).runAll(_project);
      await tester.pumpAndSettle();
      expect(container.read(pendingReloadProvider), isFalse);
      expect(find.byKey(kCruxReloadPromptKey), findsNothing);
      expect(container.read(lintRunProvider).runFinishedAt, isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hidden when the host unmounts', (tester) async {
      await pump(tester);
      await raise(tester);
      expect(find.byKey(kCruxReloadPromptKey), findsOneWidget);

      hostMounted.value = false;
      await tester.pumpAndSettle();
      expect(find.byKey(kCruxReloadPromptKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hidden when the host unmounts with a screen reader on '
        '(the banner closes without animating, inside the dispose)', (
      tester,
    ) async {
      await pump(tester, screenReader: true);
      await raise(tester);
      expect(find.byKey(kCruxReloadPromptKey), findsOneWidget);

      hostMounted.value = false;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(kCruxReloadPromptKey), findsNothing);
    });

    testWidgets("another tab's banner stays when this host clears or "
        'unmounts', (tester) async {
      final container = await pump(tester);
      // Another tab's host got there first.
      final context = tester.element(find.byType(AutoReloadHost));
      expect(
        showCruxReloadPrompt(
          context,
          message: 'other tab',
          reloadLabel: 'Re-run',
          ignoreLabel: 'Ignore',
          onReload: () {},
          onIgnore: () {},
        ),
        isTrue,
      );
      await raise(tester);
      expect(find.text('other tab'), findsOneWidget);

      container
          .read(pendingReloadProvider.notifier)
          .markPending(pending: false);
      await tester.pumpAndSettle();
      expect(find.text('other tab'), findsOneWidget);

      hostMounted.value = false;
      await tester.pumpAndSettle();
      expect(find.text('other tab'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a banner already used is not hidden again on unmount', (
      tester,
    ) async {
      await pump(tester);
      await raise(tester);
      await tester.tap(find.byKey(kCruxReloadPromptIgnoreKey));
      await tester.pumpAndSettle();
      expect(find.byKey(kCruxReloadPromptKey), findsNothing);

      hostMounted.value = false;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('auto mode re-runs without asking', (tester) async {
    final container = await pump(tester, mode: AutoReloadMode.auto);
    watch.modify('/proj/a.sv');
    await settleWatch(tester);
    await tester.pumpAndSettle();
    final l10n = L10N.of(tester.element(find.byType(AutoReloadHost)));
    expect(find.text(l10n.autoReloadPromptMessage), findsNothing);
    expect(container.read(lintRunProvider).runFinishedAt, isNotNull);
  });

  group('locale sweep', () {
    for (final locale in const [
      Locale('en'),
      Locale('zh', 'CN'),
      Locale('zh'),
      Locale('ja'),
      Locale('ko'),
    ]) {
      testWidgets('the prompt renders in $locale', (tester) async {
        await pump(tester, locale: locale);
        watch.modify('/proj/a.sv');
        await settleWatch(tester);
        await tester.pump();
        final l10n = L10N.of(tester.element(find.byType(AutoReloadHost)));
        expect(find.text(l10n.autoReloadPromptMessage), findsOneWidget);
        expect(tester.takeException(), isNull);
        // Let the snackbar time out so no timer outlives the test.
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      });
    }
  });
}
