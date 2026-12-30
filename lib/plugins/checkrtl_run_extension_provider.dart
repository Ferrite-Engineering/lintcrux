// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/domain/interfaces/checkrtl_run_extension.dart';

/// What an edition adds to every checkrtl run: arguments, files the engine
/// writes into the run's scratch directory, and notes (see
/// [CheckrtlRunExtension]).
///
/// Open core ships the seam with `null`, and the checkrtl engine runs as the
/// open core documents it. `engineRegistryProvider` hands the value to
/// `defaultEngineRegistry(checkrtlRunExtension: ...)`, which gives it to the
/// one `CheckrtlEngine` the registry holds. The headless binary has the same
/// seam as that `defaultEngineRegistry` argument; both surfaces must pass the
/// same extension, or a CI gate and the desktop disagree about a project.
///
/// Root-scoped: the extension reads what it needs from each run's request,
/// so one value serves every tab.
final Provider<CheckrtlRunExtension?> checkrtlRunExtensionProvider =
    Provider<CheckrtlRunExtension?>((ref) => null);
