// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Wording canon for the labels the 2026-11 suite audit found worded
// differently across the four products (D05, D44, D48, D51, D52, D54). A
// label that opens a dialog ends in the ellipsis character in every locale;
// the Reset Workspace confirmation says what it replaces and does not
// contradict itself; an open-core action whose opener is missing says "is not
// available in this build" and never promises a future.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _locales = ['en', 'zh_CN', 'zh', 'ja', 'ko'];

/// Labels that open a dialog or a picker.
const _dialogOpeners = <String>[
  'actionSaveSession',
  'actionCrossProbeSelection',
  'aboutButtonSubmitIssue',
];

Map<String, dynamic> _load(String locale) {
  final file = File('lib/l10n/app_$locale.arb');
  if (!file.existsSync()) {
    throw StateError('missing ${file.path}');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  final arbs = {for (final l in _locales) l: _load(l)};
  final en = arbs['en']!;

  for (final locale in _locales) {
    test('$locale: dialog-opening labels end in an ellipsis', () {
      for (final key in _dialogOpeners) {
        expect(
          (arbs[locale]![key] as String).endsWith('…'),
          isTrue,
          reason: '$key in app_$locale.arb is "${arbs[locale]![key]}"',
        );
      }
    });

    test('$locale: the not-available notice is the "in this build" key', () {
      expect(arbs[locale]!.containsKey('snackFeatureNotAvailableYet'), isFalse);
      expect(
        arbs[locale]!['snackActionUnavailableInThisBuild'],
        contains('{action}'),
      );
    });
  }

  test('en: session save is worded as the Save As dialog it opens', () {
    expect(en['actionSaveSession'], 'Save Session As…');
  });

  test('en: Cross-Probe Selection… is hyphenated and capitalised', () {
    expect(en['actionCrossProbeSelection'], 'Cross-Probe Selection…');
  });

  test('en: the About issue button reads as the Help menu item does', () {
    expect(en['aboutButtonSubmitIssue'], 'Submit Issue…');
    expect(en['aboutButtonSubmitIssue'], en['actionSubmitIssue']);
  });

  test('en: the not-available notice names the build, not a future', () {
    expect(
      en['snackActionUnavailableInThisBuild'],
      '{action} is not available in this build.',
    );
  });

  test('en: the Reset Workspace confirmation does not contradict itself', () {
    expect(en['workspaceResetConfirmTitle'], 'Reset workspace?');
    final body = en['workspaceResetConfirmBody'] as String;
    expect(body, startsWith('All open tabs will be closed.'));
    expect(body, contains('This cannot be undone.'));
    expect(body, isNot(contains('but')));
  });

  test('en: no user-visible string spells "licence"', () {
    final offenders = <String>[
      for (final e in en.entries)
        if (!e.key.startsWith('@') &&
            e.value is String &&
            (e.value as String).toLowerCase().contains('licence'))
          e.key,
    ];
    expect(offenders, isEmpty);
  });

  test('en: no user-visible string is spelled the British way', () {
    final offenders = <String>[
      for (final e in en.entries)
        if (!e.key.startsWith('@') &&
            e.value is String &&
            _british.hasMatch(_prose(e.value as String)))
          '${e.key}: ${_british.firstMatch(_prose(e.value as String))![0]}',
    ];
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('en: no em dash in an English value (a lone dash glyph aside)', () {
    final offenders = <String>[
      for (final e in en.entries)
        if (!e.key.startsWith('@') &&
            e.value is String &&
            e.value != '—' &&
            (e.value as String).contains('—'))
          e.key,
    ];
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('lib/: no string literal is spelled the British way', () {
    // Help text, finding messages, errors and documents the command line and
    // the MCP server write are user-facing too. Wire values, codes and file
    // names keep their spelling (`licence_error`, `engine.cancelled`,
    // `cancelled`): a literal with no space in it is one, and so is a dotted
    // or underscored token inside a sentence.
    final literal = RegExp(r"'((?:[^'\\\n]|\\.)*)'");
    final offenders = <String>[];
    var scanned = 0;
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final path = file.path.replaceAll(r'\', '/');
      if (path.contains('/l10n/generated/') || path.endsWith('.g.dart')) {
        continue;
      }
      // The old words a stored baseline may hold, kept so it still matches.
      if (path.endsWith('/reworded_finding_messages.dart')) continue;
      scanned++;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        for (final m in literal.allMatches(line)) {
          final text = m[1]!;
          if (!text.contains(' ')) continue;
          final hit = _british.firstMatch(_prose(text));
          if (hit != null) offenders.add('$path:${i + 1}: ${hit[0]}');
        }
      }
    }
    expect(scanned, greaterThan(100));
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}

/// British forms decision 1 (2026-11-30) replaced. "analyses" is left out:
/// the noun's plural is American too.
final _british = RegExp(
  r'\b(?:[Ll]icences?|[Oo]rganis(?:e|ed|es|ing|ation|ations)|'
  '[Aa]nalys(?:e|ed|ing)|[Cc]ancell(?:ed|ing)|[Rr]ecognis(?:e|ed|es|ing)|'
  '[Hh]onour(?:ed|ing|s)?|[Bb]ehaviours?|'
  '[Cc]olours?|[Ii]nitialis(?:e|ed|es|ing)|'
  '[Nn]ormalis(?:e|ed|es|ing)|[Pp]arameteris(?:e|ed|ing)|[Ll]abell(?:ed|ing)|'
  '[Gg]rey(?:ed)?|[Cc]atalogue[ds]?|[Ss]ignall(?:ed|ing)|'
  '[Aa]uthoris(?:e|ed|es|ing)|[Cc]entre[ds]?|[Mm]isspelt|'
  '[Uu]tilis(?:e|ed|es|ing)|[Ss]ummaris(?:e|ed|es|ing)|[Aa]rtefacts?|'
  r'[Ff]avour(?:s|ed|ite)?|[Aa]cknowledgement)\b',
);

/// [text] without its inline code and its dotted or underscored tokens,
/// which are wire values and identifiers, never prose.
String _prose(String text) => text
    .replaceAll(RegExp('`[^`]*`'), ' ')
    .replaceAll(RegExp(r'[\w-]*[._/][\w./-]*'), ' ');
