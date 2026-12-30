// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Static guard for the suite error-copy opener (audit decision D-32): a failed
// action reads "Could not ...". "Failed to ..." and "Couldn't ..." (straight
// or curly apostrophe) never open an English ARB value. A refusal worded
// "{Product} did not ... because ..." is a different shape and is untouched.
// Keys keep their names; only the English values are covered (translations
// already say "could not").

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _badOpener = RegExp(r'^\s*(Failed to\b|Couldn(\x27|’)t\b)');

void main() {
  test('no English ARB value opens "Failed to" or "Couldn\'t"', () {
    final arb =
        jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync())
            as Map<String, dynamic>;
    final offenders = <String>[
      for (final e in arb.entries)
        if (!e.key.startsWith('@') &&
            e.value is String &&
            _badOpener.hasMatch(e.value as String))
          '${e.key}: ${e.value}',
    ];
    expect(
      offenders,
      isEmpty,
      reason: 'A failed action reads "Could not ...": $offenders',
    );
  });
}
