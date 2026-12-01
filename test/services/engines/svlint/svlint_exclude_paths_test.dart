// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/svlint/svlint_exclude_paths.dart';

// The expected patterns are the strings as TOML defines them (toml.io,
// v1.0.0: basic strings take escapes, literal strings take none), written
// out by hand.
List<String>? _patterns(String toml) => SvlintExcludePaths.parse(
  toml,
)?.patterns.map((r) => r.pattern).toList();

void main() {
  group('SvlintExcludePaths.parse', () {
    test('reads the [option] table key', () {
      expect(
        _patterns('[option]\nexclude_paths = ["external_lib/", "ip/"]\n'),
        <String>['external_lib/', 'ip/'],
      );
    });

    test('reads a dotted key at the top level', () {
      expect(
        _patterns('option.exclude_paths = ["external_lib/"]\n[rules]\n'),
        <String>['external_lib/'],
      );
    });

    test('reads a multi-line array with comments and a trailing comma', () {
      expect(
        _patterns(r'''
# svlint configuration
[option]
prefix_label = "lab_"
exclude_paths = [
  "external_lib/",   # vendor code
  # "commented/",
  'ip/.*\.sv',
]

[rules]
non_blocking_assignment_in_always_comb = true
'''),
        <String>['external_lib/', r'ip/.*\.sv'],
      );
    });

    test('decodes the escapes of a basic string', () {
      // A backslash, spelled by its code point so the TOML text below holds
      // the escapes exactly as a user writes them.
      final bs = String.fromCharCode(0x5C);
      expect(
        _patterns(
          '[option]\n'
          'exclude_paths = ["ip/.*$bs$bs.sv", "${bs}u0041${bs}t"]\n',
        ),
        <String>['ip/.*$bs.sv', 'A\t'],
      );
    });

    test('no key, no table, or another table: nothing excluded', () {
      expect(_patterns(''), isEmpty);
      expect(_patterns('[option]\nprefix_label = "x"\n'), isEmpty);
      expect(_patterns('[rules]\nexclude_paths = ["a/"]\n'), isEmpty);
      expect(_patterns('exclude_paths = ["a/"]\n'), isEmpty);
      expect(_patterns('[option]\nexclude_paths_extra = ["a/"]\n'), isEmpty);
      expect(_patterns('[[option]]\nexclude_paths = ["a/"]\n'), isEmpty);
    });

    test('anything not read with certainty is null', () {
      for (final toml in <String>[
        '[option]\nexclude_paths = ["a/"\n',
        '[option]\nexclude_paths = "a/"\n',
        '[option]\nexclude_paths = ["a/" "b/"]\n',
        '[option]\nexclude_paths = ["""a/"""]\n',
        '[option]\nexclude_paths = ["a\\q"]\n',
        '[option]\nexclude_paths = ["unterminated]\n',
        '[option]\nexclude_paths = ["a/("]\n',
        '[option\nexclude_paths = ["a/"]\n',
      ]) {
        expect(SvlintExcludePaths.parse(toml), isNull, reason: toml);
      }
    });

    test('a pattern matches anywhere in the path, as svlint does', () {
      final exclude = SvlintExcludePaths.parse(
        '[option]\nexclude_paths = ["external_lib/"]\n',
      )!;
      expect(exclude.excludes('1.hw/external_lib/fifo.sv'), isTrue);
      expect(exclude.excludes('external_lib/fifo.sv'), isTrue);
      expect(exclude.excludes('1.hw/rtl/top.sv'), isFalse);
    });
  });
}
