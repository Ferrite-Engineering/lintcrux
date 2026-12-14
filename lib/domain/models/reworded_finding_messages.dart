// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

/// Finding messages LintCrux has reworded since an earlier release, and how
/// each one reads now.
///
/// A finding's message is part of its baseline fingerprint
/// (`BaselineFingerprint.forProject`), so rewording a message would make every
/// finding a baseline froze in the old words count as new against a run that
/// reports the same finding in the new words, and a CI gate would fail on code
/// nobody changed. So a baseline or a bookmark read from disk passes each
/// stored message through [currentFindingMessage], and an entry in old words
/// is re-keyed to the fingerprint its current words have. A message that was
/// never reworded is left alone, and so is its fingerprint.
///
/// The fingerprint scheme itself is unchanged: hashing a normalized message
/// instead would have moved the fingerprint of every finding whose message
/// merely contains the characters being folded, including messages quoted
/// from the engines' own output.
library;

/// One reworded message: the old text is [oldPrefix], a variable part (a
/// signal, a clock, a count) and [oldSuffix]; the new text is [newPrefix], the
/// same variable part and [newSuffix]. Matched only for [ruleId].
class _Rewording {
  const _Rewording({
    required this.ruleId,
    required this.oldPrefix,
    required this.oldSuffix,
    required this.newPrefix,
    required this.newSuffix,
  });

  final String ruleId;
  final String oldPrefix;
  final String oldSuffix;
  final String newPrefix;
  final String newSuffix;
}

/// The CDC messages of LintCrux 1.2, which used em dashes, and the messages
/// 1.2 spelled the British way, with their 2.0 words. The old text is exactly
/// what `cdc_engine.dart`, `cdc_domain_analysis.dart` and
/// `constraint_checks.dart` produced at the v1.2.0 tag.
const List<_Rewording> _rewordings = <_Rewording>[
  _Rewording(
    ruleId: 'cdc/combo-in-sync',
    oldPrefix: 'Combinational logic inside the synchronizer between ',
    oldSuffix:
        ' — the two-flop chain no longer provides the settling time it '
        'exists for.',
    newPrefix: 'Combinational logic inside the synchronizer between ',
    newSuffix:
        '. The two-flop chain no longer provides the settling time it exists '
        'for.',
  ),
  _Rewording(
    ruleId: 'cdc/per-bit-sync-bus',
    oldPrefix: '',
    oldSuffix:
        ' with a separate two-flop synchronizer per bit. Each bit is safe; '
        'the bus is not — bits can resolve in different cycles and the '
        'receiver sees a value that never existed. Use a handshake or an '
        'async FIFO.',
    newPrefix: '',
    newSuffix:
        ' with a separate two-flop synchronizer per bit. Each bit is safe, '
        'but the bus is not. Bits can resolve in different cycles and the '
        'receiver sees a value that never existed. Use a handshake or an '
        'async FIFO.',
  ),
  _Rewording(
    ruleId: 'cdc/unsync-multi-bit',
    oldPrefix: '',
    oldSuffix:
        ' with no synchronizer. The destination can latch a mix of old and '
        'new bits — a value never present in the source domain.',
    newPrefix: '',
    newSuffix:
        ' with no synchronizer. The destination can latch a mix of old and '
        'new bits, a value never present in the source domain.',
  ),
  _Rewording(
    ruleId: 'cdc/analysis-note',
    oldPrefix: 'only ',
    oldSuffix: ' clock domain(s) found — no crossings possible',
    newPrefix: 'only ',
    newSuffix: ' clock domain(s) found, so no crossings are possible',
  ),
  // British spellings, 1.2 to 2.0.0-beta.1, in American English from 2.0.
  _Rewording(
    ruleId: 'cdc/summary',
    oldPrefix: 'CDC analysed ',
    oldSuffix: '',
    newPrefix: 'CDC analyzed ',
    newSuffix: '',
  ),
  _Rewording(
    ruleId: 'cdc/analysis-note',
    oldPrefix: 'no top module to analyse',
    oldSuffix: '',
    newPrefix: 'no top module to analyze',
    newSuffix: '',
  ),
  _Rewording(
    ruleId: 'constraints/unparsed-line',
    oldPrefix: 'Line not recognised, so it was not checked: ',
    oldSuffix: '',
    newPrefix: 'Line not recognized, so it was not checked: ',
    newSuffix: '',
  ),
];

/// [message] in its current words when it is an earlier release's wording
/// of a [ruleId] finding that has since been reworded; otherwise `null`.
///
/// Matches the whole stored message (its fixed start and end, for that rule
/// only), so a message that merely contains an old phrase is not touched.
String? currentFindingMessage(String ruleId, String message) {
  for (final r in _rewordings) {
    if (r.ruleId != ruleId) continue;
    if (message.length < r.oldPrefix.length + r.oldSuffix.length) continue;
    if (!message.startsWith(r.oldPrefix) || !message.endsWith(r.oldSuffix)) {
      continue;
    }
    final variable = message.substring(
      r.oldPrefix.length,
      message.length - r.oldSuffix.length,
    );
    return '${r.newPrefix}$variable${r.newSuffix}';
  }
  return null;
}
