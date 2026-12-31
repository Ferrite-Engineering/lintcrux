// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_io/crux_io.dart' show CruxSignature;
import 'package:lintcrux/domain/models/relocated_finding_locations.dart';
import 'package:lintcrux/domain/models/reworded_finding_messages.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:meta/meta.dart';

/// Frozen-violation record stored in a [LintBaseline].
///
/// A baseline carries one [BaselineViolation] per active violation at
/// the moment the baseline was set. The full [Violation] record is
/// **not** stored — only the identity-bearing fields needed to match
/// a violation in a future run, plus a stable [fingerprint] hash that
/// shifts only when the violation's semantic meaning shifts, not when
/// surrounding code reshuffles line numbers.
///
/// The fingerprint is a stable hash of `(ruleId, filePath, context)`
/// where `filePath` is the file **relative to the project root** and
/// `context` is the engine-reported message with the project root
/// stripped out (see [BaselineFingerprint.forProject]). Crucially, the
/// fingerprint does **not** include the line number — that is what lets
/// a violation shift down by a few lines (because a preceding `import`
/// was added) and still count as "the same" violation against the
/// baseline — and it does not include where the checkout lives, so a
/// baseline set on one machine matches a CI runner, a teammate's clone,
/// or a Windows checkout of the same project.
///
/// File-path matching is exact within the project: a refactor that
/// moves a file is treated as a baseline-resolved violation in the old
/// location and a new violation in the new location. This is
/// intentional — automatic renames-as-moves would surface false matches.
@immutable
class BaselineViolation {
  /// Creates a [BaselineViolation].
  const BaselineViolation({
    required this.fingerprint,
    required this.ruleId,
    required this.filePath,
    required this.line,
    required this.message,
  });

  /// Computes a [BaselineViolation] for a live [Violation] at the
  /// moment of snapshot, in the project rooted at [projectRoot] (the
  /// open project's `LintProject.rootPath`).
  factory BaselineViolation.fromViolation(
    Violation v, {
    required String projectRoot,
  }) {
    return BaselineViolation(
      fingerprint: BaselineFingerprint.forProject(
        ruleId: v.ruleId,
        filePath: v.location.file,
        message: v.message,
        projectRoot: projectRoot,
      ),
      ruleId: v.ruleId,
      filePath: v.location.file,
      line: v.location.line,
      message: v.message,
    );
  }

  /// Parses a JSON entry. Throws [FormatException] when a required
  /// field is missing or has the wrong type.
  factory BaselineViolation.fromJson(Map<String, dynamic> json) {
    final fingerprint = json['fingerprint'];
    final ruleId = json['ruleId'];
    final filePath = json['filePath'];
    final line = json['line'];
    final message = json['message'];
    if (fingerprint is! String || fingerprint.isEmpty) {
      throw const FormatException(
        "BaselineViolation missing required 'fingerprint' field",
      );
    }
    if (ruleId is! String || ruleId.isEmpty) {
      throw const FormatException(
        "BaselineViolation missing required 'ruleId' field",
      );
    }
    if (filePath is! String || filePath.isEmpty) {
      throw const FormatException(
        "BaselineViolation missing required 'filePath' field",
      );
    }
    if (line is! int || line < 1) {
      throw const FormatException(
        "BaselineViolation 'line' field must be a positive integer",
      );
    }
    if (message is! String) {
      throw const FormatException(
        "BaselineViolation 'message' field must be a string",
      );
    }
    return BaselineViolation(
      fingerprint: fingerprint,
      ruleId: ruleId,
      filePath: filePath,
      line: line,
      message: message,
    );
  }

  /// Stable hash of `(ruleId, root-relative filePath, normalized-context)`.
  /// Two violations with the same fingerprint represent the same defect
  /// even if their surrounding code changed enough to shift line
  /// numbers, and wherever the project is checked out. The hash is
  /// computed by [BaselineFingerprint.forProject]; tests rely on its
  /// determinism.
  final String fingerprint;

  /// Engine-namespaced rule id, e.g. `verilator/UNUSEDSIGNAL`.
  final String ruleId;

  /// The source file as the engine reported it — an absolute path on
  /// the machine the baseline was set on (or a signal context when the
  /// violation is signal-scoped rather than file-scoped). Recorded for
  /// display; matching uses the root-relative [fingerprint].
  final String filePath;

  /// 1-based line at the time the baseline was set. Recorded for
  /// display in the comparison screen — line shifts are tolerated by
  /// the fingerprint match.
  final int line;

  /// Engine-reported message at the time the baseline was set.
  /// Recorded so the comparison screen can show "resolved violations"
  /// even though the live run no longer reports them.
  final String message;

  /// Round-trippable JSON view.
  ///
  /// With [projectRoot], the entry is written portably: [filePath] relative
  /// to the root (`/`-separated) when the file lies inside it, and the root
  /// removed from [message] where it quotes a path. The [fingerprint] is
  /// unchanged, because it is computed over exactly those root-relative
  /// forms. A baseline file is committed and shared, so it must not carry
  /// the checkout location of the machine that wrote it.
  Map<String, Object?> toJson({String? projectRoot}) => <String, Object?>{
    'fingerprint': fingerprint,
    'ruleId': ruleId,
    'filePath': projectRoot == null
        ? filePath
        : BaselineFingerprint.projectRelativePath(filePath, projectRoot),
    'line': line,
    'message': projectRoot == null
        ? message
        : BaselineFingerprint.projectRelativeMessage(message, projectRoot),
  };

  /// A copy whose [fingerprint] is recomputed from the stored fields
  /// against [projectRoot].
  ///
  /// The migration path for a record written before fingerprints were
  /// root-relative: every input the new fingerprint needs — the rule, the
  /// absolute file, the message — was stored alongside the old hash, so
  /// the upgrade loses nothing.
  BaselineViolation withProjectFingerprint(String projectRoot) =>
      BaselineViolation(
        fingerprint: BaselineFingerprint.forProject(
          ruleId: ruleId,
          filePath: filePath,
          message: message,
          projectRoot: projectRoot,
        ),
        ruleId: ruleId,
        filePath: filePath,
        line: line,
        message: message,
      );

  /// This entry in its current words, when its [message] is an earlier
  /// release's wording of a finding LintCrux has since reworded
  /// ([currentFindingMessage]); otherwise this entry unchanged.
  ///
  /// The upgraded entry carries the fingerprint the current words have
  /// against [projectRoot] (the root the baseline was set against), so the
  /// finding a run reports in those words still matches it. The upgrade is
  /// made only when the stored [fingerprint] is the one the stored fields
  /// give against [projectRoot]; an entry that does not check out keeps its
  /// stored fingerprint, so it can never come to match something it did not
  /// match before.
  BaselineViolation withCurrentWording(String projectRoot) {
    final current = currentFindingMessage(ruleId, message);
    if (current == null) return this;
    final stored = BaselineFingerprint.forProject(
      ruleId: ruleId,
      filePath: filePath,
      message: message,
      projectRoot: projectRoot,
    );
    if (stored != fingerprint) return this;
    return BaselineViolation(
      fingerprint: BaselineFingerprint.forProject(
        ruleId: ruleId,
        filePath: filePath,
        message: current,
        projectRoot: projectRoot,
      ),
      ruleId: ruleId,
      filePath: filePath,
      line: line,
      message: current,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BaselineViolation &&
        other.fingerprint == fingerprint &&
        other.ruleId == ruleId &&
        other.filePath == filePath &&
        other.line == line &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(fingerprint, ruleId, filePath, line, message);

  @override
  String toString() =>
      'BaselineViolation($ruleId, $filePath:$line, $fingerprint)';
}

/// Static helper for computing the stable fingerprint hash used by
/// [BaselineViolation].
///
/// The hash itself is the suite's shared `crux-fnv1a64/1` signature
/// ([CruxSignature], in `crux_io`); this class fixes the field layout LintCrux
/// feeds it and keeps the instrumentation for this product's cache.
///
/// * The signature is FNV-1a 64-bit over
///   `'<ruleId>|<filePath>|<normalized-message>'`, where `normalized-message`
///   collapses runs of whitespace to a single space and strips leading /
///   trailing whitespace. Reflowing a wrapped error message or trimming
///   trailing newlines doesn't move the fingerprint.
/// * The hash is rendered as an unsigned 16-character lowercase hex string.
/// * The output is byte-for-byte what this class computed before the scheme
///   moved to `crux_io`, pinned by
///   `test/domain/models/baseline_fingerprint_migration_test.dart`.
class BaselineFingerprint {
  const BaselineFingerprint._();

  static int _computeCount = 0;

  /// Test / diagnostic instrumentation: how many times [compute] has hashed
  /// an input since the process started. Never reset; callers read it before
  /// and after the work they measure and assert on the difference.
  ///
  /// This is the deterministic, CPU-contention-immune proxy the "Only new"
  /// guard asserts on instead of wall-clock time. At the 50,000-violation
  /// design point one uncached pass hashes every live violation — about
  /// 150 million limb operations — so a filter keystroke that reached
  /// [compute] instead of [baselineFingerprintFor]'s cache would read off
  /// this counter as 50,000 rather than 0.
  @visibleForTesting
  static int get computeCount => _computeCount;

  /// Computes the stable fingerprint hash: an unsigned FNV-1a 64-bit of
  /// `'<ruleId>|<filePath>|<normalized-message>'`, rendered as a 16-character
  /// lowercase hex string.
  static String compute({
    required String ruleId,
    required String filePath,
    required String message,
  }) {
    _computeCount++;
    return CruxSignature.compute(<String>[ruleId, filePath], message);
  }

  /// The fingerprint of a finding in the project rooted at [projectRoot].
  ///
  /// This is the identity baselines and bookmarks match on. It is
  /// [compute] over checkout-independent inputs: [filePath] made relative
  /// to [projectRoot] ([projectRelativePath]) and [message] with the root
  /// stripped out ([projectRelativeMessage]). Engines report absolute
  /// paths, and hashing those made a baseline set at `/Users/alice/soc`
  /// match nothing in a CI job checked out at `/home/runner/work/soc/soc`.
  static String forProject({
    required String ruleId,
    required String filePath,
    required String message,
    required String projectRoot,
  }) => compute(
    ruleId: ruleId,
    filePath: projectRelativePath(filePath, projectRoot),
    message: projectRelativeMessage(message, projectRoot),
  );

  /// [filePath] relative to [projectRoot], `/`-separated, when the file
  /// lies inside the root; otherwise [filePath] unchanged (a source
  /// outside the project, or a synthetic location such as
  /// `<module:top>`).
  ///
  /// The path style follows [projectRoot] rather than the host, so a
  /// baseline written on Windows is read identically on Linux and back.
  static String projectRelativePath(String filePath, String projectRoot) =>
      CruxSignature.projectRelativePath(filePath, projectRoot);

  /// [message] with every `<projectRoot><separator>` prefix removed, so a
  /// message that quotes a path in the project (a Yosys elaboration
  /// error, a multiply-driven net's other driver) hashes the same in any
  /// checkout.
  static String projectRelativeMessage(String message, String projectRoot) =>
      CruxSignature.projectRelativeMessage(message, projectRoot);
}

/// Per-[Violation] identity-memoized view of [BaselineFingerprint.forProject].
///
/// The "Only new" view mode needs the fingerprint of every live violation on
/// every derive — each applied filter change and every store event (see
/// `violation_table_provider`) — and the same violation instances persist
/// across those derives. Caching by instance identity means each instance is
/// hashed once, on the first derive that sees it; every later derive is a
/// lookup (at 50,000 violations: ~2 ms instead of 170-370 ms). The cache is an [Expando] (weak on its key), so
/// it never keeps a [Violation] alive and needs no invalidation — a new lint
/// run produces new instances that fall out of the cache with the old ones.
/// The entry records the root it was computed against, so the same instance
/// asked about a different root is recomputed rather than answered stale.
final Expando<(String, String)> _fingerprintCache = Expando<(String, String)>(
  'baselineFingerprint',
);

/// Returns the baseline fingerprint of [v] in the project rooted at
/// [projectRoot], memoized per instance. Prefer this over calling
/// [BaselineFingerprint.forProject] directly on live violations in hot
/// paths.
String baselineFingerprintFor(Violation v, {required String projectRoot}) {
  final cached = _fingerprintCache[v];
  if (cached != null && cached.$1 == projectRoot) return cached.$2;
  final fingerprint = BaselineFingerprint.forProject(
    ruleId: v.ruleId,
    filePath: v.location.file,
    message: v.message,
    projectRoot: projectRoot,
  );
  _fingerprintCache[v] = (projectRoot, fingerprint);
  return fingerprint;
}

/// The fingerprint [v] had in an earlier release, in the project rooted at
/// [projectRoot], when its finding has since moved off a synthetic location
/// or been renamed ([earlierFindingIdentity]) and [v] is not still under that
/// identity; otherwise `null`.
///
/// A baseline frozen by that release holds this fingerprint for the finding,
/// and a bookmark made in it is keyed by it, so a match tries it after
/// [baselineFingerprintFor]. Rules that never changed return `null` without
/// hashing anything, and a changed one is memoized per instance like
/// [baselineFingerprintFor], so the "Only new" derive hashes nothing on a
/// filter keystroke.
String? earlierBaselineFingerprintFor(
  Violation v, {
  required String projectRoot,
}) {
  final earlier = earlierFindingIdentity(v.ruleId, v.message);
  if (earlier == null) return null;
  if (earlier.ruleId == v.ruleId && earlier.file == v.location.file) {
    return null;
  }
  final cached = _earlierFingerprintCache[v];
  if (cached != null && cached.$1 == projectRoot) return cached.$2;
  final fingerprint = BaselineFingerprint.forProject(
    ruleId: earlier.ruleId,
    filePath: earlier.file,
    message: v.message,
    projectRoot: projectRoot,
  );
  _earlierFingerprintCache[v] = (projectRoot, fingerprint);
  return fingerprint;
}

/// Per-[Violation] memo of [earlierBaselineFingerprintFor], as
/// [_fingerprintCache] is for [baselineFingerprintFor].
final Expando<(String, String)> _earlierFingerprintCache =
    Expando<(String, String)>('earlierBaselineFingerprint');
