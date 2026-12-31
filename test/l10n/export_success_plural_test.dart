// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// exportSuccess is an ICU plural in every shipped locale, so a count of one
// reads "1 violation" in English and every locale renders the count and path.

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';

void main() {
  L10N en() => lookupL10N(const Locale('en'));

  test('English: one violation is singular', () {
    expect(
      en().exportSuccess(1, '/x.sarif'),
      'Exported 1 violation to /x.sarif',
    );
  });

  test('English: two violations are plural', () {
    expect(
      en().exportSuccess(2, '/x.sarif'),
      'Exported 2 violations to /x.sarif',
    );
  });

  test('English: zero is plural', () {
    expect(
      en().exportSuccess(0, '/x.sarif'),
      'Exported 0 violations to /x.sarif',
    );
  });

  for (final locale in const [
    Locale('zh', 'CN'),
    Locale('zh'),
    Locale('ja'),
    Locale('ko'),
  ]) {
    test('$locale renders the count and the path for 1 and 2', () {
      final l10n = lookupL10N(locale);
      for (final n in [1, 2]) {
        final text = l10n.exportSuccess(n, '/x.sarif');
        expect(text, contains('$n'));
        expect(text, contains('/x.sarif'));
      }
    });
  }
}
