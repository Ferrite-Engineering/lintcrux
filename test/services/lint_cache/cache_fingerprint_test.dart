// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/lint_cache/cache_fingerprint.dart';

void main() {
  group('CacheFingerprint.sourceOfBytes', () {
    test('produces a 64-char hex digest', () {
      final fp = CacheFingerprint.sourceOfBytes('hello'.codeUnits);
      expect(fp.length, equals(64));
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(fp), isTrue);
    });

    test('normalizes CRLF to LF (CRLF and LF produce same digest)', () {
      final lf = CacheFingerprint.sourceOfBytes('a\nb\n'.codeUnits);
      final crlf = CacheFingerprint.sourceOfBytes('a\r\nb\r\n'.codeUnits);
      expect(lf, equals(crlf));
    });

    test('different contents produce different digests', () {
      expect(
        CacheFingerprint.sourceOfBytes('a'.codeUnits),
        isNot(equals(CacheFingerprint.sourceOfBytes('b'.codeUnits))),
      );
    });
  });

  group('CacheFingerprint.sourceOf (file I/O)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('lintcrux_cache_fp');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('reads file and returns its digest', () async {
      final f = File('${tmp.path}/a.sv')
        ..writeAsStringSync('module a;\nendmodule\n');
      final got = await CacheFingerprint.sourceOf(f.path);
      expect(
        got,
        equals(
          CacheFingerprint.sourceOfBytes('module a;\nendmodule\n'.codeUnits),
        ),
      );
    });

    test('returns null when the file does not exist', () async {
      final got = await CacheFingerprint.sourceOf('${tmp.path}/nope.sv');
      expect(got, isNull);
    });
  });

  group('CacheFingerprint.configOf', () {
    LintRunRequest req({
      List<String> sourceFiles = const ['/a.sv'],
      List<String> includePaths = const ['/inc'],
      Map<String, String> defines = const {'X': '1', 'Y': '2'},
      String? topModule,
      HdlLanguage language = HdlLanguage.systemVerilog,
      String? binaryPath = '/usr/bin/verilator',
      EngineBinarySource binarySource = EngineBinarySource.system,
      Map<String, Object?> options = const {},
    }) => LintRunRequest(
      sourceFiles: sourceFiles,
      includePaths: includePaths,
      defines: defines,
      topModule: topModule,
      language: language,
      binary: EngineBinaryConfig(
        source: binarySource,
        path: binaryPath,
      ),
      options: options,
    );

    test('deterministic — same input produces same hash', () {
      final a = CacheFingerprint.configOf(req());
      final b = CacheFingerprint.configOf(req());
      expect(a, equals(b));
      expect(a.length, equals(64));
    });

    test('map key order does not change the hash', () {
      // Same logical map, different declaration order. Canonical
      // JSON sorts keys before hashing → identical digests.
      final a = CacheFingerprint.configOf(
        req(defines: const {'A': '1', 'B': '2', 'C': '3'}),
      );
      final b = CacheFingerprint.configOf(
        req(defines: const {'C': '3', 'A': '1', 'B': '2'}),
      );
      expect(a, equals(b));
    });

    test('a parameter override changes the hash; none leaves it as it was', () {
      // A cached result for one configuration of a core must not answer for
      // another.
      final none = CacheFingerprint.configOf(req());
      final one = CacheFingerprint.configOf(
        req().copyWith(parameters: const {'EN_WAIT4REGS': '1'}),
      );
      final zero = CacheFingerprint.configOf(
        req().copyWith(parameters: const {'EN_WAIT4REGS': '0'}),
      );
      expect(one, isNot(none));
      expect(one, isNot(zero));
      expect(
        CacheFingerprint.configOf(req().copyWith(parameters: const {})),
        none,
      );
    });

    test('source file ORDER affects the hash (order is significant)', () {
      final a = CacheFingerprint.configOf(
        req(sourceFiles: const ['/a.sv', '/b.sv']),
      );
      final b = CacheFingerprint.configOf(
        req(sourceFiles: const ['/b.sv', '/a.sv']),
      );
      expect(a, isNot(equals(b)));
    });

    test('include path ORDER affects the hash', () {
      final a = CacheFingerprint.configOf(
        req(includePaths: const ['/x', '/y']),
      );
      final b = CacheFingerprint.configOf(
        req(includePaths: const ['/y', '/x']),
      );
      expect(a, isNot(equals(b)));
    });

    test('language change invalidates the hash', () {
      // Default is HdlLanguage.systemVerilog; compare against vhdl.
      final a = CacheFingerprint.configOf(req());
      final b = CacheFingerprint.configOf(
        req(language: HdlLanguage.vhdl),
      );
      expect(a, isNot(equals(b)));
    });

    test('top module change invalidates the hash', () {
      final a = CacheFingerprint.configOf(req(topModule: 'top'));
      final b = CacheFingerprint.configOf(req(topModule: 'other'));
      expect(a, isNot(equals(b)));
    });

    test('binary source change invalidates the hash', () {
      // Default is EngineBinarySource.system; compare against custom.
      final a = CacheFingerprint.configOf(req());
      final b = CacheFingerprint.configOf(
        req(binarySource: EngineBinarySource.custom),
      );
      expect(a, isNot(equals(b)));
    });

    test('options bag changes invalidate the hash', () {
      final a = CacheFingerprint.configOf(
        req(options: const {'foo': 1}),
      );
      final b = CacheFingerprint.configOf(
        req(options: const {'foo': 2}),
      );
      expect(a, isNot(equals(b)));
    });

    test('null options values are dropped (do not affect hash)', () {
      final a = CacheFingerprint.configOf(req());
      final b = CacheFingerprint.configOf(
        req(options: const {'unused': null}),
      );
      expect(a, equals(b));
    });
  });
  group('CacheFingerprint.configOf engine config files', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('lintcrux_cache_cfg_');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    LintRunRequest request({Map<String, Object?> options = const {}}) =>
        LintRunRequest(
          sourceFiles: ['${root.path}/top.sv'],
          binary: const EngineBinaryConfig.system(),
          language: HdlLanguage.systemVerilog,
          projectRoot: root.path,
          options: options,
        );

    test('editing .rules.verible_lint changes the Verible key', () {
      final rules = File('${root.path}/.rules.verible_lint')
        ..writeAsStringSync('-line-length\n');
      final before = CacheFingerprint.configOf(request(), engineId: 'verible');
      rules.writeAsStringSync('+line-length=length:120\n');
      final after = CacheFingerprint.configOf(request(), engineId: 'verible');
      expect(after, isNot(before));
    });

    test('creating .svlint.toml changes the Svlint key', () {
      final before = CacheFingerprint.configOf(request(), engineId: 'svlint');
      File('${root.path}/.svlint.toml').writeAsStringSync('[option]\n');
      final after = CacheFingerprint.configOf(request(), engineId: 'svlint');
      expect(after, isNot(before));
    });

    // With no configuration svlint runs LintCrux's default rule set, so what
    // the project is linted with changed when that default was introduced: a
    // result cached before must not replay as if nothing had changed.
    test('the default Svlint rule set is part of the key when it applies', () {
      final proj = Directory('${root.path}/proj')..createSync();
      final req = LintRunRequest(
        sourceFiles: ['${proj.path}/top.sv'],
        binary: const EngineBinaryConfig.system(),
        language: HdlLanguage.systemVerilog,
        projectRoot: proj.path,
      );
      final withDefault = CacheFingerprint.configOf(req, engineId: 'svlint');
      // A .svlint.toml above the project is found by svlint itself, so the
      // default no longer applies and the key must say so.
      File('${root.path}/.svlint.toml').writeAsStringSync('[option]\n');
      final withAncestor = CacheFingerprint.configOf(req, engineId: 'svlint');
      expect(withAncestor, isNot(withDefault));
      File('${root.path}/.svlint.toml').deleteSync();
      expect(CacheFingerprint.configOf(req, engineId: 'svlint'), withDefault);
    });

    test('other engines do not see the default Svlint rule set', () {
      final proj = Directory('${root.path}/proj')..createSync();
      final req = LintRunRequest(
        sourceFiles: ['${proj.path}/top.sv'],
        binary: const EngineBinaryConfig.system(),
        language: HdlLanguage.systemVerilog,
        projectRoot: proj.path,
      );
      // Verilator's key also carries its parser revision (tested below), so
      // the rule set is checked for an engine with neither.
      expect(
        CacheFingerprint.configOf(req, engineId: 'slang'),
        CacheFingerprint.configOf(req),
      );
    });

    test('an explicit Svlint configPath is the file that is hashed', () {
      final custom = File('${root.path}/lint/custom.toml')
        ..createSync(recursive: true)
        ..writeAsStringSync('a');
      final req = request(options: {'configPath': custom.path});
      final before = CacheFingerprint.configOf(req, engineId: 'svlint');
      custom.writeAsStringSync('b');
      expect(CacheFingerprint.configOf(req, engineId: 'svlint'), isNot(before));
    });

    test('an engine with no config file keeps the key it had', () {
      File('${root.path}/.svlint.toml').writeAsStringSync('[option]\n');
      final slang = CacheFingerprint.configOf(request(), engineId: 'slang');
      expect(slang, CacheFingerprint.configOf(request()));
    });

    // The Yosys check reads the run's Liberty files before the sources.
    group('the yosys key and Liberty files', () {
      LintRunRequest withLiberty(Map<String, List<String>> groups) =>
          request().copyWith(libertyGroups: groups);

      test('a run with no Liberty file adds no config files to the key', () {
        // The Yosys key also carries the check's parser revision (the
        // `parser revision` group below), so it is compared with itself.
        expect(CacheFingerprint.configFilesOf('yosys', request()), isEmpty);
        expect(
          CacheFingerprint.configOf(
            withLiberty(const <String, List<String>>{}),
            engineId: 'yosys',
          ),
          CacheFingerprint.configOf(request(), engineId: 'yosys'),
        );
      });

      test('adding a Liberty file changes the key, and editing it does', () {
        final lib = File('${root.path}/cells.lib')..writeAsStringSync('a');
        final groups = <String, List<String>>{
          'default': <String>[lib.path],
        };
        final without = CacheFingerprint.configOf(request(), engineId: 'yosys');
        final first = CacheFingerprint.configOf(
          withLiberty(groups),
          engineId: 'yosys',
        );
        expect(first, isNot(without));
        lib.writeAsStringSync('b');
        expect(
          CacheFingerprint.configOf(withLiberty(groups), engineId: 'yosys'),
          isNot(first),
        );
      });

      test('group names stay out of the key; files enter once', () {
        final lib = File('${root.path}/cells.lib')..writeAsStringSync('a');
        final sram = File('${root.path}/sram.lib')..writeAsStringSync('s');
        final one = CacheFingerprint.configOf(
          withLiberty(<String, List<String>>{
            'default': <String>[lib.path, sram.path],
          }),
          engineId: 'yosys',
        );
        final two = CacheFingerprint.configOf(
          withLiberty(<String, List<String>>{
            'std': <String>[lib.path],
            'macro': <String>[sram.path, lib.path],
          }),
          engineId: 'yosys',
        );
        expect(two, one);
      });

      test('other engines do not see the Liberty files', () {
        final lib = File('${root.path}/cells.lib')..writeAsStringSync('a');
        final req = withLiberty(<String, List<String>>{
          'default': <String>[lib.path],
        });
        expect(
          CacheFingerprint.configOf(req, engineId: 'slang'),
          CacheFingerprint.configOf(request(), engineId: 'slang'),
        );
        expect(CacheFingerprint.configFilesOf('cdc', req), isEmpty);
      });
    });
  });

  group('parser revision', () {
    LintRunRequest request() => const LintRunRequest(
      sourceFiles: ['/work/top.sv'],
      binary: EngineBinaryConfig.system(),
      language: HdlLanguage.systemVerilog,
      projectRoot: '/work',
    );

    // Before the revision existed, Verilator's key was the engine-neutral
    // key: it has no config file and no default rule set (the tests above
    // held it equal to `configOf(request)`). That is the key every entry
    // stored by an earlier LintCrux carries.
    test('a Verilator key differs from the key entries stored before '
        'the parser revision carry', () {
      expect(CacheFingerprint.parserRevisionOf('verilator'), isNotNull);
      expect(
        CacheFingerprint.configOf(request(), engineId: 'verilator'),
        isNot(CacheFingerprint.configOf(request())),
      );
    });

    // The Yosys check's key before its revision existed: the engine-neutral
    // key of [request] (no Liberty file, no revision), as LintCrux 2.0
    // stored it. Pinned so that dropping the revision, or a revision that
    // stops reaching the key, goes red: an entry stored by 2.0 on a Yosys
    // that only logs a latch (0.52) holds the run without its latch
    // (lintcrux#81) and must never be replayed.
    const yosysKeyBeforeRevision =
        '99efe55f8a3cef5ded71f30c125bd8a2c02ac7ce4fa86f7b513264d3610c4e0e';

    test('the pinned key is the one entries stored before carry', () {
      expect(CacheFingerprint.configOf(request()), yosysKeyBeforeRevision);
    });

    test('a Yosys key differs from the key entries stored before '
        'the latch warning carry', () {
      expect(CacheFingerprint.parserRevisionOf('yosys'), isNotNull);
      expect(
        CacheFingerprint.configOf(request(), engineId: 'yosys'),
        isNot(yosysKeyBeforeRevision),
      );
    });

    test('an engine with no parser revision keeps its key', () {
      expect(CacheFingerprint.parserRevisionOf('slang'), isNull);
      expect(CacheFingerprint.parserRevisionOf('netlist'), isNull);
      expect(
        CacheFingerprint.configOf(request(), engineId: 'slang'),
        CacheFingerprint.configOf(request()),
      );
    });
  });
}
