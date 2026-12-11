// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// A violation LintCrux selects because a peer asked for it is not sent back
// out as LintCrux's own selection: over real loopback sockets, a peer that
// subscribed to `notify_selection` sends a `request_highlight` and sees only
// the acknowledgement, while a selection the user makes afterwards still
// reaches it.

import 'dart:async';
import 'dart:io';

import 'package:crux_cxp/crux_cxp.dart';
import 'package:crux_cxp_ui/crux_cxp_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/features/remote/providers/cxp_request_handler_provider.dart';
import 'package:lintcrux/features/remote/providers/violation_selection_emitter.dart';
import 'package:lintcrux/features/violations/providers/selected_violation_provider.dart';
import 'package:lintcrux/services/remote/cxp/cxp_project_open_handle.dart';
import 'package:lintcrux/services/remote/cxp/lintcrux_cxp_binding.dart';
import 'package:lintcrux/services/remote/cxp/lintcrux_name_resolver.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';
import 'package:lintcrux/services/violations/violation_store_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/host_absolute_path.dart';
import '../../support/telemetry_test_store.dart';

const Violation _probed = Violation(
  engineId: 'verilator',
  ruleId: 'verilator/UNUSEDSIGNAL',
  severity: Severity.warning,
  message: 'unused',
  location: SourceLocation(file: '/proj/cpu.sv', line: 42, column: 7),
);

const Violation _other = Violation(
  engineId: 'verilator',
  ruleId: 'verilator/WIDTH',
  severity: Severity.warning,
  message: 'width',
  location: SourceLocation(file: '/proj/cpu.sv', line: 50, column: 3),
);

Future<void> _pumpUntil(bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('predicate not satisfied within 3 s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late ProviderContainer container;
  late LocalCxpClient client;
  late List<CxpMessage> frames;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempDir = Directory.systemTemp.createTempSync('lintcrux_cxp_echo_');
    final store = InMemoryViolationStore()
      ..replaceFromEngine('verilator', <Violation>[_probed, _other]);
    container = ProviderContainer(
      overrides: <Override>[
        ...telemetryDeclinedOverrides(),
        cruxCxpProductBindingProvider.overrideWithValue(kLintcruxCxpBinding),
        // Broadcast selection is on by default, as in the report.
        cruxCxpLaunchSettingsProvider.overrideWithValue(
          const CruxCxpSettings(enabled: true, port: 0),
        ),
        cruxCxpTransportAvailableProvider.overrideWithValue(true),
        cruxCxpRequestHandlerProvider.overrideWith(
          LintCruxCxpWrappedHandler.new,
        ),
        cruxCxpManifestDirectoryProvider.overrideWith(
          (ref) async => tempDir.path,
        ),
        cxpProjectOpenHandleProvider.overrideWithValue(
          CxpProjectOpenHandle()
            ..projectPaths = () => <String>[
              hostAbsolute('/proj/project.lintcrux'),
            ],
        ),
        violationStoreProvider.overrideWithValue(store),
      ],
    );
    final runtime = await container.read(cruxCxpRuntimeProvider.future);
    client = LocalCxpClient(
      selfIdentity: const PeerIdentity(
        peerId: 'peer-wavecrux',
        productName: 'wavecrux',
        productVersion: '0.5.0',
      ),
    );
    frames = <CxpMessage>[];
    client.inbound.listen((m) => frames.add(m.message));
    await client.connect(
      host: '127.0.0.1',
      port: runtime!.boundPort!,
      token: cxpProcessAuthToken,
    );
    client.send(
      const Subscribe(
        subscriptions: <CxpSubscription>[
          CxpSubscription(messageKind: CxpMessageKind.notifySelection),
        ],
      ),
    );
    // The server applies a Subscribe with no reply to wait for (see
    // violation_selection_emitter_test.dart).
    await Future<void>.delayed(const Duration(milliseconds: 100));
    container.read(violationSelectionEmitterProvider);
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    try {
      await client.disconnect();
    } on Object {
      // Best effort.
    }
    container.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  List<String> broadcastPaths() => <String>[
    for (final f in frames)
      if (f is NotifySelection)
        for (final e in f.elements) e.path,
  ];

  /// The peer asks LintCrux to show [_probed], and waits for the ack.
  Future<void> peerHighlights() async {
    client.send(
      RequestHighlight(
        element: ElementId(
          kind: ElementKind.rule,
          path: LintCruxNameResolver.encodeViolationAsRulePath(_probed)!,
        ),
      ),
    );
    await _pumpUntil(() => frames.any((f) => f is RequestHighlightAck));
    expect(frames.whereType<RequestHighlightAck>().single.honored, isTrue);
    expect(container.read(selectedViolationProvider), _probed);
  }

  test('a violation selected for a peer is not broadcast; a user selection '
      'afterwards is', () async {
    await peerHighlights();

    // The same socket carries the user's broadcast after anything the
    // highlight could have sent, so once it is here nothing else is coming.
    container.read(selectedViolationProvider.notifier).select(_other);
    await _pumpUntil(() => frames.any((f) => f is NotifySelection));

    expect(broadcastPaths(), <String>[cxpPathFor(_other)]);
  });

  test('a user selection of the violation the peer selected, after another '
      'one, still goes out', () async {
    await peerHighlights();
    final notifier = container.read(selectedViolationProvider.notifier)
      ..select(_other);
    await _pumpUntil(() => frames.whereType<NotifySelection>().isNotEmpty);
    notifier.select(_probed);
    await _pumpUntil(() => frames.whereType<NotifySelection>().length >= 2);

    expect(broadcastPaths(), <String>[
      cxpPathFor(_other),
      cxpPathFor(_probed),
    ]);
  });
}
