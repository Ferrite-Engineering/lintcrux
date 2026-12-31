// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:crux_linux_integration/crux_linux_integration.dart'
    show LinuxDesktopApp;
import 'package:crux_single_instance/crux_single_instance.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:lintcrux/services/platform/incoming_file_source.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

final Logger _log = Logger('lintcrux.platform');

/// Whether this host opens a file by starting a new process: Windows and
/// Linux. macOS hands the file to the running application itself
/// ([MacosIncomingFileSource]), and the browser has no command line.
bool get handsFilesToRunningInstance =>
    !kIsWeb && (Platform.isWindows || Platform.isLinux);

/// The extensions a launch may hand to the running instance, lowercase and
/// without the leading `.`: the files a file manager opens LintCrux with
/// (the types `kLintcruxFileTypes` names for the desktop entry, the Linux
/// half of the macOS document types).
///
/// `.f` is left out on purpose. The desktop entry does not claim it (every
/// Linux desktop types it as Fortran), so only a typed command line names
/// one, and a filelist handed over would write a `.lintcrux` beside it; such
/// a launch runs on its own instead, as every launch did before.
const List<String> kLintcruxHandedOverExtensions = <String>[
  'lintcrux',
  'crux-project',
  'lintcrux-workspace',
  'lintcrux-session',
  'sarif',
  'v',
  'vh',
  'sv',
  'svh',
  'vhd',
  'vhdl',
];

/// What the running instance accepts as files from a later launch: absolute
/// paths of existing regular files named with [kLintcruxHandedOverExtensions].
/// The package checks it on both sides; the running instance's answer
/// decides. What is in the files is checked by the path that opens them.
SingleInstanceFilePolicy lintcruxSingleInstanceFilePolicy() =>
    SingleInstanceFilePolicy(extensions: kLintcruxHandedOverExtensions);

/// The link policy the package requires of every running instance.
///
/// LintCrux registers no URL scheme, so no launch carries a link. A link
/// another process delivers anyway is dropped
/// ([singleInstanceFilesToOpen]); the scheme only keeps the policy valid.
SingleInstanceLinkPolicy lintcruxSingleInstanceLinkPolicy() =>
    SingleInstanceLinkPolicy(schemes: const <String>['lintcrux']);

/// The claim for the build whose freedesktop identity is [desktopApp]: the
/// rendezvous is named by its application id, so the open-core build and the
/// Pro build, which keep separate settings, each have their own.
SingleInstance lintcruxSingleInstance(LinuxDesktopApp desktopApp) =>
    SingleInstance(
      appId: desktopApp.appId,
      policy: lintcruxSingleInstanceLinkPolicy(),
      filePolicy: lintcruxSingleInstanceFilePolicy(),
    );

/// The files this launch hands to a running instance: every argument made
/// absolute against [workingDirectory], when every argument names a file.
/// Empty otherwise, and the launch then hands nothing over.
///
/// A launch that carries any option (`--reset`, `--workspace`,
/// `--import-filelist`, `--no-restore`, a `--` separator, ...) asks for
/// something the running instance would not do with the files alone, so it
/// runs on its own, exactly as before. Relative paths are made absolute here
/// because the running instance has a different working directory.
List<String> singleInstanceLaunchFiles(
  List<String> args, {
  required String workingDirectory,
}) {
  if (args.isEmpty) return const <String>[];
  for (final arg in args) {
    if (arg.isEmpty || arg.startsWith('-')) return const <String>[];
  }
  // join keeps an absolute argument as it is and puts a relative one under
  // the working directory.
  return List<String>.unmodifiable(<String>[
    for (final arg in args) p.join(workingDirectory, arg),
  ]);
}

/// The files the running instance opens for [delivery]: the paths of a
/// files delivery, in order; nothing for a link (LintCrux has no scheme) or
/// an activation request (LintCrux never asks for one).
List<String> singleInstanceFilesToOpen(SingleInstanceDelivery delivery) =>
    switch (delivery) {
      SingleInstanceFiles(:final paths) => paths,
      SingleInstanceLink() => const <String>[],
      SingleInstanceActivate() => const <String>[],
    };

/// Claims the single running instance, or hands this launch's files to it.
///
/// Returns null on a host that delivers files to the running application
/// already (macOS) or has no command line (the browser), where nothing is
/// claimed. Otherwise the claim: [SingleInstanceDelivered] means the running
/// instance has the files and this process should exit;
/// [SingleInstancePrimary] means this is the running instance;
/// [SingleInstanceStandalone] means carry on as a launch that knows nothing
/// of any other. A launch with no [launchFiles] never waits and never hands
/// anything over: it becomes the running instance, or opens a second window
/// as before.
///
/// [singleInstance] replaces the platform's claim and, being given, switches
/// the claim on for any host; it exists for tests.
Future<SingleInstanceClaim?> claimSingleInstance({
  required LinuxDesktopApp desktopApp,
  required List<String> launchFiles,
  SingleInstance? singleInstance,
}) async {
  if (singleInstance == null && !handsFilesToRunningInstance) return null;
  final instance = singleInstance ?? lintcruxSingleInstance(desktopApp);
  return await instance.claim(files: launchFiles.isEmpty ? null : launchFiles);
}

/// The [IncomingFileSource] of a running instance on Windows and Linux: the
/// files later launches hand over, each through the path a file macOS opens
/// the app with takes.
///
/// It listens to [deliveries] at once and holds what arrives until the app
/// listens to [files], so files handed over during startup wait rather than
/// being lost; a later listener (a second mount of the app) picks up from
/// there.
///
/// Used only where the runner delivers no files itself, so there is no
/// platform source to merge with: [initialFile] is always null, because what
/// this process was launched with is on its own command line.
class ForwardedIncomingFileSource implements IncomingFileSource {
  /// Receives the files in [deliveries].
  ForwardedIncomingFileSource(
    Stream<SingleInstanceDelivery> deliveries, {
    this.onFiles,
  }) {
    _subscription = deliveries.listen(_take);
  }

  /// Runs once per delivery that carries files, before they are passed on:
  /// the app brings its window forward here.
  final void Function()? onFiles;
  late final StreamSubscription<SingleInstanceDelivery> _subscription;
  final List<String> _pending = <String>[];
  MultiStreamController<String>? _listener;

  void _take(SingleInstanceDelivery delivery) {
    final paths = singleInstanceFilesToOpen(delivery);
    if (paths.isEmpty) {
      _log.info('Ignored a single-instance delivery LintCrux does not take.');
      return;
    }
    onFiles?.call();
    final listener = _listener;
    if (listener == null) {
      _pending.addAll(paths);
    } else {
      paths.forEach(listener.add);
    }
  }

  @override
  Future<String?> initialFile() async => null;

  @override
  Stream<String> get files => Stream<String>.multi((controller) {
    _listener = controller;
    _pending
      ..forEach(controller.add)
      ..clear();
    controller.onCancel = () {
      if (identical(_listener, controller)) _listener = null;
    };
  });

  /// Stops receiving; files still held are dropped. For tests.
  Future<void> close() => _subscription.cancel();
}

/// The overrides that route what later launches hand over into the app.
///
/// For the running instance ([SingleInstancePrimary]): one override binding
/// [incomingFileSourceProvider] to a [ForwardedIncomingFileSource] over the
/// claim's deliveries, which calls [onFiles] once per delivery that carries
/// files. For any other claim, or none (macOS and the browser), nothing: the
/// platform's own source stays. Call once per claim; the deliveries stream
/// takes one listener.
List<Override> singleInstancePrimaryOverrides(
  SingleInstanceClaim? claim, {
  void Function()? onFiles,
}) => switch (claim) {
  SingleInstancePrimary(:final deliveries) => <Override>[
    incomingFileSourceProvider.overrideWithValue(
      ForwardedIncomingFileSource(deliveries, onFiles: onFiles),
    ),
  ],
  SingleInstanceDelivered() ||
  SingleInstanceStandalone() ||
  null => const <Override>[],
};

/// How long an exit request waits for the claim to be released.
const Duration _releaseBudget = Duration(seconds: 2);

/// Releases [primary] when the app is asked to exit, then lets the exit go
/// ahead. Never vetoes.
///
/// An orderly quit (a window close, a quit from the system, and on Linux
/// SIGTERM and SIGHUP, which reach Dart as the same request) closes the claim
/// here, which removes the socket, the advert and the lock file instead of
/// leaving them for the next launch to clear.
///
/// Needs the widgets binding. Returns the listener, which stays registered
/// with the binding until disposed.
AppLifecycleListener releaseSingleInstanceOnExit(
  SingleInstancePrimary primary,
) => AppLifecycleListener(
  onExitRequested: () async {
    try {
      await primary.close().timeout(_releaseBudget);
    } on Object {
      // Best effort: the process ending releases the lock as well.
    }
    return AppExitResponse.exit;
  },
);
