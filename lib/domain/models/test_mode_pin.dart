// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Pure Dart: the project file codec and the argument parser import this, on
// every platform the app builds for.

/// A plain port name: what a held test pin is, and what checkrtl's
/// `-testmode` and the cdc engine take.
final RegExp kTestModePinNamePattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_$]*$');

/// Why `NAME=VALUE` cannot be a held test pin, or `null` when it can: the
/// name is a port name and the value 0 or 1. Shared by the project file's
/// `testModePins` and `--test-mode`.
String? testModePinProblem(String name, int? value) {
  if (!kTestModePinNamePattern.hasMatch(name)) {
    return 'the test pin "$name" is not a port name';
  }
  if (value != 0 && value != 1) {
    return 'the test pin "$name" must be held at 0 or 1';
  }
  return null;
}
