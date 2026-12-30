// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:crux_single_instance/crux_single_instance.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/app.dart';
import 'package:lintcrux/core/platform/linux_desktop_identity.dart';
import 'package:lintcrux/features/workspace/services/incoming_file_kind.dart';
import 'package:lintcrux/services/platform/incoming_file_source.dart';
import 'package:lintcrux/services/platform/single_instance_handoff.dart';
import 'package:path/path.dart' as p;

/// On Windows and Linux every file a file manager opens starts a new process.
/// A launch that names only files hands them to the running instance and
/// ends; the running instance opens them through the path a file macOS opens
/// the app with takes. Run over a real claim in a private directory, on the
/// transport this host has.

/// A claim in a private directory of its own. The id is short because a Unix
/// socket path must fit `sun_path`.
SingleInstance _instance(String directory) => SingleInstance(
  appId: 'lc.test',
  policy: lintcruxSingleInstanceLinkPolicy(),
  filePolicy: lintcruxSingleInstanceFilePolicy(),
  directory: directory,
  transport: Platform.isWindows
      ? SingleInstanceTransport.loopbackTcp
      : SingleInstanceTransport.unixSocket,
);

void main() {
  late Directory tmp;
  late String dir;
  late String project;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lcsi');
    dir = p.join(tmp.path, 'd');
    project = p.join(tmp.path, 'top.lintcrux');
    File(project).writeAsStringSync('{}');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A socket still closing; the directory is in the system temp.
    }
  });

  group('what a launch hands over', () {
    // Expected values are written out by hand from the rule: every argument
    // a file, made absolute against the launch's working directory.
    final base = p.join(Directory.systemTemp.path, 'w');
    final absolute = p.join(Directory.systemTemp.path, 'a', 'x.lintcrux');

    test('every argument a file: all of them, absolute', () {
      expect(
        singleInstanceLaunchFiles(<String>[
          absolute,
          'top.sv',
        ], workingDirectory: base),
        <String>[absolute, p.join(base, 'top.sv')],
      );
    });

    test('nothing named: nothing handed over', () {
      expect(
        singleInstanceLaunchFiles(const <String>[], workingDirectory: base),
        isEmpty,
      );
    });

    for (final args in <List<String>>[
      <String>['--reset', 'x.lintcrux'],
      <String>['x.lintcrux', '--no-restore'],
      <String>['--workspace', 'team.lintcrux-workspace'],
      <String>['--import-filelist', 'files.f'],
      <String>['--', 'x.lintcrux'],
      <String>['-h'],
      <String>[''],
    ]) {
      test('$args carries more than files: nothing handed over', () {
        expect(
          singleInstanceLaunchFiles(args, workingDirectory: base),
          isEmpty,
        );
      });
    }
  });

  group('what the running instance opens', () {
    test('the paths of a files delivery, in order', () {
      expect(
        singleInstanceFilesToOpen(
          SingleInstanceFiles(const <String>['/w/b.lintcrux', '/w/a.sv']),
        ),
        <String>['/w/b.lintcrux', '/w/a.sv'],
      );
    });

    test('nothing for a link: LintCrux registers no scheme', () {
      expect(
        singleInstanceFilesToOpen(
          const SingleInstanceLink('lintcrux://open?file=/w/top.lintcrux'),
        ),
        isEmpty,
      );
    });

    test('nothing for an activation request: LintCrux never asks for one', () {
      expect(
        singleInstanceFilesToOpen(const SingleInstanceActivate()),
        isEmpty,
      );
    });
  });

  group('the file policy', () {
    test('every extension it accepts routes to an existing open path', () {
      for (final extension in kLintcruxHandedOverExtensions) {
        expect(
          classifyIncomingFile('/p/design.$extension'),
          isNotNull,
          reason: '.$extension is handed over, but nothing opens it',
        );
      }
    });

    test('every kind the desktop entry opens is accepted', () {
      final policy = lintcruxSingleInstanceFilePolicy();
      // One file of each kind but the filelist, which the desktop entry does
      // not claim (see kLintcruxHandedOverExtensions).
      for (final name in <String>[
        'top.lintcrux',
        'soc.crux-project',
        'team.lintcrux-workspace',
        'review.lintcrux-session',
        'ci.sarif',
        'top.v',
        'defs.vh',
        'top.sv',
        'pkg.svh',
        'top.vhd',
        'top.vhdl',
      ]) {
        final file = File(p.join(tmp.path, name))..writeAsStringSync('x');
        expect(policy.check(<String>[file.path]), isNull, reason: name);
      }
    });

    test('a filelist, a stranger and a missing file are refused', () {
      final policy = lintcruxSingleInstanceFilePolicy();
      final filelist = File(p.join(tmp.path, 'files.f'))
        ..writeAsStringSync('top.sv\n');
      final notes = File(p.join(tmp.path, 'notes.txt'))..writeAsStringSync('x');
      expect(
        policy.check(<String>[filelist.path]),
        SingleInstanceFileRejection.extensionNotDeclared,
      );
      expect(
        policy.check(<String>[notes.path]),
        SingleInstanceFileRejection.extensionNotDeclared,
      );
      expect(
        policy.check(<String>[p.join(tmp.path, 'gone.lintcrux')]),
        SingleInstanceFileRejection.notFound,
      );
    });
  });

  test('the rendezvous is named by the desktop identity', () {
    expect(
      lintcruxSingleInstance(kLintcruxLinuxDesktopApp).appId,
      'com.ferriteengineering.lintcrux',
    );
  });

  test('a launch naming a file hands it over and ends before a window, '
      'with exit status 0', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final running = await _instance(dir).claim() as SingleInstancePrimary;
    addTearDown(running.close);
    final received = <SingleInstanceDelivery>[];
    final sub = running.deliveries.listen(received.add);
    addTearDown(sub.cancel);

    final handled = await bootstrap(
      args: <String>[project],
      singleInstance: _instance(dir),
    );

    expect(handled, isTrue, reason: 'the process ends; no app is mounted');
    expect(exitCode, 0);
    await _until(() => received.isNotEmpty);
    expect(received, <SingleInstanceDelivery>[
      SingleInstanceFiles(<String>[project]),
    ]);
  });

  test('a launch with no files is not delivered anywhere', () async {
    final running = await _instance(dir).claim() as SingleInstancePrimary;
    addTearDown(running.close);

    final claim = await claimSingleInstance(
      desktopApp: kLintcruxLinuxDesktopApp,
      launchFiles: const <String>[],
      singleInstance: _instance(dir),
    );

    expect(claim, isA<SingleInstanceStandalone>());
    expect(
      (claim! as SingleInstanceStandalone).reason,
      SingleInstanceStandaloneReason.anotherInstanceRuns,
    );
  });

  test('a launch with an option beside its file runs on its own', () async {
    final running = await _instance(dir).claim() as SingleInstancePrimary;
    addTearDown(running.close);

    final claim = await claimSingleInstance(
      desktopApp: kLintcruxLinuxDesktopApp,
      launchFiles: singleInstanceLaunchFiles(<String>[
        '--reset',
        project,
      ], workingDirectory: tmp.path),
      singleInstance: _instance(dir),
    );

    expect(claim, isA<SingleInstanceStandalone>());
  });

  test('a missing file is not handed over: the launch opens it itself and '
      'reports it', () async {
    final running = await _instance(dir).claim() as SingleInstancePrimary;
    addTearDown(running.close);
    final received = <SingleInstanceDelivery>[];
    final sub = running.deliveries.listen(received.add);
    addTearDown(sub.cancel);

    final claim = await claimSingleInstance(
      desktopApp: kLintcruxLinuxDesktopApp,
      launchFiles: <String>[p.join(tmp.path, 'gone.lintcrux')],
      singleInstance: _instance(dir),
    );

    expect(claim, isA<SingleInstanceStandalone>());
    expect(
      (claim! as SingleInstanceStandalone).reason,
      SingleInstanceStandaloneReason.filesRejected,
    );
    expect(received, isEmpty);
  });

  test('macOS and the browser make no claim', () async {
    // On a Windows or Linux host the real claim would take this machine's
    // lock, so only a host that delivers files itself runs the check.
    if (handsFilesToRunningInstance) return;
    expect(
      await claimSingleInstance(
        desktopApp: kLintcruxLinuxDesktopApp,
        launchFiles: <String>[project],
      ),
      isNull,
    );
  });

  group('ForwardedIncomingFileSource', () {
    test('files handed over before anyone listens are held, not lost, and '
        'each delivery brings the window forward once', () async {
      final deliveries = StreamController<SingleInstanceDelivery>();
      var forward = 0;
      final source = ForwardedIncomingFileSource(
        deliveries.stream,
        onFiles: () => forward++,
      );
      addTearDown(source.close);

      deliveries
        ..add(SingleInstanceFiles(const <String>['/w/a.lintcrux', '/w/b.sv']))
        ..add(const SingleInstanceLink('lintcrux://x'))
        ..add(const SingleInstanceActivate());
      await _until(() => forward > 0);

      expect(await source.initialFile(), isNull);
      final seen = <String>[];
      final sub = source.files.listen(seen.add);
      await _until(() => seen.length >= 2);
      expect(seen, <String>['/w/a.lintcrux', '/w/b.sv']);
      expect(forward, 1, reason: 'the link and the activation open nothing');

      // A second mount of the app listens again and gets what comes next.
      await sub.cancel();
      final later = <String>[];
      final again = source.files.listen(later.add);
      addTearDown(again.cancel);
      deliveries.add(SingleInstanceFiles(const <String>['/w/c.lintcrux']));
      await _until(() => later.isNotEmpty);
      expect(later, <String>['/w/c.lintcrux']);
      expect(seen, hasLength(2));
    });

    test("a real hand-over arrives on the running instance's files", () async {
      final primary = await _instance(dir).claim() as SingleInstancePrimary;
      addTearDown(primary.close);
      final source = ForwardedIncomingFileSource(primary.deliveries);
      addTearDown(source.close);
      final arrived = source.files.first;

      final second = await claimSingleInstance(
        desktopApp: kLintcruxLinuxDesktopApp,
        launchFiles: <String>[project],
        singleInstance: _instance(dir),
      );

      expect(second, isA<SingleInstanceDelivered>());
      expect(await arrived.timeout(const Duration(seconds: 5)), project);
    });
  });

  test('an exit request releases the running instance and lets the exit go '
      'ahead', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final primary = await _instance(dir).claim() as SingleInstancePrimary;
    addTearDown(primary.close);
    final listener = releaseSingleInstanceOnExit(primary);
    addTearDown(listener.dispose);
    final advert = File(p.join(dir, 'lc.test.json'));
    expect(advert.existsSync(), isTrue);

    // What the engine sends Dart when it is asked to quit.
    final reply = Completer<Object?>();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          SystemChannels.platform.name,
          SystemChannels.platform.codec.encodeMethodCall(
            const MethodCall('System.requestAppExit'),
          ),
          (data) => reply.complete(
            data == null
                ? null
                : SystemChannels.platform.codec.decodeEnvelope(data),
          ),
        );

    expect(await reply.future, <String, Object?>{'response': 'exit'});
    expect(advert.existsSync(), isFalse, reason: 'the advert left with it');
    // The lock is free again: the next launch becomes the running instance.
    final next = await _instance(dir).claim();
    expect(next, isA<SingleInstancePrimary>());
    await (next as SingleInstancePrimary).close();
  });

  group('the overrides the running instance launches with', () {
    test('the running instance routes what later launches hand over into '
        "the app's incoming files, and brings the window forward", () async {
      final primary = await _instance(dir).claim() as SingleInstancePrimary;
      addTearDown(primary.close);
      var forward = 0;

      final overrides = singleInstancePrimaryOverrides(
        primary,
        onFiles: () => forward++,
      );

      expect(overrides, hasLength(1));
      final container = ProviderContainer(overrides: overrides);
      addTearDown(container.dispose);
      final source = container.read(incomingFileSourceProvider);
      expect(source, isA<ForwardedIncomingFileSource>());
      final arrived = source.files.first;

      final second = await claimSingleInstance(
        desktopApp: kLintcruxLinuxDesktopApp,
        launchFiles: <String>[project],
        singleInstance: _instance(dir),
      );

      expect(second, isA<SingleInstanceDelivered>());
      expect(await arrived.timeout(const Duration(seconds: 5)), project);
      expect(forward, 1);
    });

    test('a launch that handed its files over adds nothing', () async {
      final running = await _instance(dir).claim() as SingleInstancePrimary;
      addTearDown(running.close);
      final sub = running.deliveries.listen((_) {});
      addTearDown(sub.cancel);

      final claim = await claimSingleInstance(
        desktopApp: kLintcruxLinuxDesktopApp,
        launchFiles: <String>[project],
        singleInstance: _instance(dir),
      );

      expect(claim, isA<SingleInstanceDelivered>());
      expect(singleInstancePrimaryOverrides(claim), isEmpty);
    });

    test('a second window on its own keeps the platform source', () async {
      final running = await _instance(dir).claim() as SingleInstancePrimary;
      addTearDown(running.close);

      final claim = await claimSingleInstance(
        desktopApp: kLintcruxLinuxDesktopApp,
        launchFiles: const <String>[],
        singleInstance: _instance(dir),
      );

      expect(claim, isA<SingleInstanceStandalone>());
      expect(singleInstancePrimaryOverrides(claim), isEmpty);
    });

    test('no claim (macOS, the browser) keeps the platform source', () {
      expect(singleInstancePrimaryOverrides(null), isEmpty);
    });
  });

  // The rest of the wiring cannot run end to end in a test (it ends in
  // runApp), so its shape is checked: the claim is made from the launch's own
  // arguments, a delivered launch ends, the running instance releases on
  // exit, and the overrides tested above reach the app's scope.
  test(
    'bootstrap claims, ends a delivered launch, and routes what arrives',
    () {
      final app = File('lib/app.dart').readAsStringSync();
      expect(app, contains('claimSingleInstance('));
      expect(
        app,
        matches(RegExp(r'singleInstanceLaunchFiles\(\s*launchArgs,')),
        reason: 'the claim is made from the launch arguments',
      );
      expect(app, contains('is SingleInstanceDelivered'));
      expect(app, contains('releaseSingleInstanceOnExit(claim)'));
      expect(
        app,
        matches(RegExp(r'singleInstancePrimaryOverrides\(\s*claim,')),
      );
      expect(app, contains('...singleInstanceOverrides,'));
      expect(app, contains('desktopApp: linuxDesktopApp ?? '));
    },
  );
}

/// Waits on the real event loop, a few milliseconds at a time, until [done]
/// holds or five seconds pass.
Future<void> _until(bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
