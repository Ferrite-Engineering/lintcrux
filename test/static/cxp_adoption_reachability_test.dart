// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The shared CXP lifecycle, the cross-probe surfaces and the shared Recent
// list are built, tested and green in crux-shared. A shared widget or provider
// that nothing here binds or calls is a promise the suite is not keeping, and
// the package's own suite cannot see it. Each claim is checked against the
// sources the running app is built from.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _read(String path) {
  final file = File(path);
  expect(file.existsSync(), isTrue, reason: '$path: run this from the root');
  return file.readAsStringSync();
}

List<String> _libSources() => <String>[
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
    if (f.path.endsWith('.dart') && !p.split(f.path).contains('generated'))
      f.readAsStringSync(),
];

void main() {
  test('bootstrap installs the CXP binding and the request handler', () {
    final app = _read('lib/app.dart');
    expect(
      app,
      contains('lintcruxCxpOverrides('),
      reason: 'bootstrap() does not install the CXP overrides',
    );
    final overrides = _read(
      'lib/features/remote/providers/lintcrux_cxp_overrides.dart',
    );
    for (final installed in const <String>[
      'cruxCxpProductBindingProvider.overrideWithValue(kLintcruxCxpBinding)',
      'cruxCxpLaunchSettingsProvider.overrideWithValue(launchSettings)',
      'cruxCxpRequestHandlerProvider.overrideWith(LintCruxCxpWrappedHandler.new)',
      'crossProbeSendObserverProvider.overrideWith',
    ]) {
      expect(overrides, contains(installed), reason: 'missing: $installed');
    }
  });

  test('the foreground hand-off is wired and every platform answers it', () {
    final overrides = _read(
      'lib/features/remote/providers/lintcrux_cxp_overrides.dart',
    );
    // crux_cxp_ui's desktop hand-off is over crux_window_chrome's
    // windowForegroundHandoff; its own tests hold that half.
    for (final needle in const <String>[
      'cruxCxpForegroundHandoffProvider.overrideWith(',
      'cruxCxpDesktopForegroundHandoff()',
    ]) {
      expect(overrides, contains(needle), reason: needle);
    }
    // The Dart side hands over through `crux_window_chrome/foreground`; a
    // platform that does not answer it degrades to "no hand-off" in silence.
    for (final runner in const <String>[
      'windows/runner/flutter_window.cpp',
      'linux/runner/my_application.cc',
    ]) {
      final source = _read(runner);
      expect(
        source,
        contains('"crux_window_chrome/foreground"'),
        reason: '$runner does not register the foreground channel',
      );
      expect(source, contains('yieldForeground'), reason: runner);
      expect(source, contains('takeForeground'), reason: runner);
    }
    // macOS: crux_window_chrome's own plugin answers it, and Flutter's
    // generated registrant registers it. A runner copy would be a second
    // handler on the same channel.
    expect(
      _read('macos/Flutter/GeneratedPluginRegistrant.swift'),
      contains('CruxWindowChromePlugin.register('),
      reason: 'the generated registrant does not register crux_window_chrome',
    );
    expect(
      _read('macos/Runner/MainFlutterWindow.swift'),
      contains('RegisterGeneratedPlugins(registry:'),
      reason: 'the runner never registers the generated plugins',
    );
    expect(
      File('macos/Runner/WindowForegroundPlugin.swift').existsSync(),
      isFalse,
      reason: 'the runner carries its own foreground plugin again',
    );
    expect(
      _read('macos/Runner.xcodeproj/project.pbxproj'),
      isNot(contains('WindowForegroundPlugin')),
      reason: 'the Runner target still compiles a foreground plugin of its own',
    );
  });

  test('every desktop runner answers the request-attention channel', () {
    // `requestUserAttention` swallows a missing handler, so a runner that
    // does not answer `crux_window_chrome/attention` leaves "Request
    // attention on cross-probe" doing nothing in silence.
    for (final runner in const <String>[
      'windows/runner/flutter_window.cpp',
      'linux/runner/my_application.cc',
    ]) {
      final source = _read(runner);
      expect(
        source,
        contains('"crux_window_chrome/attention"'),
        reason: '$runner does not register the attention channel',
      );
      expect(source, contains('requestUserAttention'), reason: runner);
    }
    // macOS: crux_window_chrome's own plugin answers it (the same plugin as
    // the foreground channel), and Flutter's generated registrant registers
    // it. A runner copy would be a second handler on the same channel.
    expect(
      _read('macos/Flutter/GeneratedPluginRegistrant.swift'),
      contains('CruxWindowChromePlugin.register('),
      reason: 'the generated registrant does not register crux_window_chrome',
    );
    expect(
      File('macos/Runner/WindowAttentionPlugin.swift').existsSync(),
      isFalse,
      reason: 'the runner carries its own attention plugin again',
    );
    expect(
      _read('macos/Runner/MainFlutterWindow.swift'),
      isNot(contains('WindowAttentionPlugin')),
      reason: 'the runner registers an attention plugin of its own again',
    );
    expect(
      _read('macos/Runner.xcodeproj/project.pbxproj'),
      isNot(contains('WindowAttentionPlugin')),
      reason: 'the Runner target still compiles an attention plugin of its own',
    );
    expect(
      _read('windows/runner/flutter_window.cpp'),
      contains('FlashWindowEx'),
      reason: 'the Windows runner must flash the taskbar button',
    );
    expect(
      _read('linux/runner/my_application.cc'),
      contains('gtk_window_set_urgency_hint'),
      reason: 'the Linux runner must set the window urgency hint',
    );
  });

  test(
    'the app watches the shared runtime, so the server starts at launch',
    () {
      expect(_read('lib/app.dart'), contains('cruxCxpRuntimeProvider'));
    },
  );

  test('every cross-probe surface is called from lib/', () {
    final sources = _libSources().join('\n');
    for (final call in const <String>[
      'crossProbeMenuEntry(',
      'runCrossProbeSelection(',
      'clearCruxRecentList(',
      'CruxCrossProbePanel(',
      'CruxCxpSettingsSection(',
      'CruxRecentListSection(',
      'broadcastCruxCxpSelection(',
      'cruxCxpConnectedPeerCountProvider',
    ]) {
      expect(sources, contains(call), reason: 'nothing in lib/ uses $call');
    }
  });

  test('no second path: the product keeps no CXP lifecycle of its own', () {
    final sources = _libSources().join('\n');
    for (final gone in const <String>[
      'LintCruxCxpServer',
      'cxpServerLifecycleProvider',
      'cxpServerHandleProvider',
      'recentProjectsListProvider',
      'launchCxpSettingsProvider',
    ]) {
      expect(sources, isNot(contains(gone)), reason: '$gone came back');
    }
  });
}
