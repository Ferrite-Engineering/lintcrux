// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_window_chrome/crux_window_chrome.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/lintcrux_tab_payload.dart';
import 'package:lintcrux/features/workspace/providers/workspace_provider.dart';
import 'package:lintcrux/services/persistence/restore_tabs_settings_provider.dart';
import 'package:lintcrux/services/workspace/lintcrux_workspace_codec.dart';

import '../../../support/telemetry_test_store.dart';

/// LintCrux remembers its window's size and place on Windows and Linux: the
/// geometry persister calls `setWindowBounds`, and the next launch reads it
/// back with `peekPersistedWindowBounds` before the first frame. The shared
/// half (the peek, the display fitting, the debounce, the platform gate) is
/// tested in `crux_window_chrome`; this pins LintCrux's half, that the two
/// agree on the file and that a launch which kept the last session on disk
/// keeps it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  final containers = <ProviderContainer>[];

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lintcrux_window_bounds_');
  });

  tearDown(() async {
    for (final c in containers.reversed) {
      c.dispose();
    }
    containers.clear();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Best-effort: Windows can briefly hold a handle on a flushed file.
    }
  });

  ProviderContainer launch({bool restore = true}) {
    final dir = tempDir;
    final container = ProviderContainer(
      overrides: [
        ...telemetryDeclinedOverrides(),
        workspaceServiceProvider.overrideWithValue(
          WorkspaceService(
            codec: const LintcruxWorkspaceCodec(),
            directoryFactory: () async => dir,
            logger: (_) {},
          ),
        ),
        launchRestoreDecisionProvider.overrideWithValue(restore),
      ],
    );
    containers.add(container);
    return container;
  }

  Future<WindowBounds?> peek() =>
      peekPersistedWindowBounds(directoryFactory: () async => tempDir);

  LintcruxTabPayload project(String name) =>
      LintcruxTabPayload(projectPath: '${tempDir.path}/$name.lintcrux');

  const bounds = WindowBounds(
    left: -1700,
    top: 0,
    width: 1600,
    height: 1000,
    maximized: true,
  );

  test('the launch-time peek reads back what setWindowBounds saved', () async {
    final c = launch();
    final notifier = c.read(workspaceProvider.notifier);
    await c.read(workspaceProvider.future);

    await notifier.setWindowBounds(bounds);
    await notifier.flushPendingSave();

    expect(await peek(), bounds);
  });

  test('recording the geometry keeps the tabs and a later call wins', () async {
    final c = launch();
    final notifier = c.read(workspaceProvider.notifier);
    await c.read(workspaceProvider.future);
    await notifier.openTab(displayName: 'soc', payload: project('soc'));

    await notifier.setWindowBounds(const WindowBounds(width: 900, height: 600));
    await notifier.setWindowBounds(bounds);
    await notifier.flushPendingSave();

    final ws = c.read(workspaceProvider).requireValue;
    expect(ws.tabs, hasLength(1));
    expect(windowBoundsFromExtras(ws.extras), bounds);
    expect(await peek(), bounds);
  });

  test(
    'a launch that did not restore keeps the last session on disk through '
    'a resize, and records the geometry once the user changes something',
    () async {
      final first = launch();
      final firstNotifier = first.read(workspaceProvider.notifier);
      await first.read(workspaceProvider.future);
      await firstNotifier.openTab(displayName: 'soc', payload: project('soc'));
      await firstNotifier.setWindowBounds(bounds);
      await firstNotifier.flushPendingSave();
      final file = File('${tempDir.path}/workspace.json');
      final kept = file.readAsStringSync();

      // "Restore tabs on launch" off: the resize must not replace it.
      final second = launch(restore: false);
      final notifier = second.read(workspaceProvider.notifier);
      await second.read(workspaceProvider.future);
      await notifier.setWindowBounds(
        const WindowBounds(width: 1000, height: 700),
      );
      await notifier.flushPendingSave();
      expect(file.readAsStringSync(), kept);
      expect(await peek(), bounds);

      // The user opens a project: a new session, and the geometry follows it.
      await notifier.openTab(displayName: 'alu', payload: project('alu'));
      await notifier.setWindowBounds(
        const WindowBounds(width: 1000, height: 700),
      );
      await notifier.flushPendingSave();
      expect(await peek(), const WindowBounds(width: 1000, height: 700));
    },
  );
}
