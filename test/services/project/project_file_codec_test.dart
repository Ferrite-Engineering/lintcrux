// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/custom_regex_rule.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/domain/models/named_filter_preset.dart';
import 'package:lintcrux/domain/models/project_source_file.dart';
import 'package:lintcrux/services/project/project_file_codec.dart';

void main() {
  group('ProjectFileCodec', () {
    const codec = ProjectFileCodec();

    test('round-trips a minimal project unchanged', () {
      const project = LintProject(name: 'minimal', rootPath: '/tmp/minimal');
      final encoded = codec.encode(project);
      final decoded = codec.decode(encoded);
      expect(decoded, project);
    });

    test('round-trips a fully populated project unchanged', () {
      const project = LintProject(
        name: 'soc',
        rootPath: '/work/soc',
        sourceFiles: ['/work/soc/a.sv', '/work/soc/b.sv'],
        includePaths: ['/work/soc/inc'],
        defines: {'WIDTH': '32', 'DEBUG': '1'},
        topModule: 'soc_top',
        enabledEngineIds: ['verilator', 'verible'],
        severityOverrides: {
          'verilator/UNUSEDSIGNAL': Severity.error,
          'verible/no-tabs': Severity.note,
        },
        perEngineOptions: {
          'verilator': {'extraArgs': '-Wall -Wpedantic'},
          'verible': {'rulesConfigSearch': true},
        },
      );
      final decoded = codec.decode(codec.encode(project));
      expect(decoded, project);
    });

    test('writes a stable version field', () {
      const project = LintProject(name: 'x', rootPath: '/y');
      final encoded = codec.encode(project);
      expect(encoded, contains('"version": 1'));
    });

    test('preserves source-file order', () {
      const project = LintProject(
        name: 'p',
        rootPath: '/r',
        sourceFiles: ['/r/c.v', '/r/a.v', '/r/b.v'],
      );
      final decoded = codec.decode(codec.encode(project));
      expect(decoded.sourceFiles, ['/r/c.v', '/r/a.v', '/r/b.v']);
    });

    test('decode silently ignores unknown top-level keys', () {
      const jsonStr = '''
{
  "version": 1,
  "name": "x",
  "rootPath": "/y",
  "futureField": "ignored",
  "experimentalFlag": true
}
''';
      final decoded = codec.decode(jsonStr);
      expect(decoded.name, 'x');
      expect(decoded.rootPath, '/y');
    });

    test('decode silently ignores unknown keys in nested options bags', () {
      const jsonStr = '''
{
  "version": 1,
  "name": "x",
  "rootPath": "/y",
  "perEngineOptions": {
    "verilator": {"knownKey": 1, "futureKey": [1, 2, 3]}
  }
}
''';
      final decoded = codec.decode(jsonStr);
      expect(decoded.perEngineOptions['verilator']?['knownKey'], 1);
      expect(decoded.perEngineOptions['verilator']?['futureKey'], [1, 2, 3]);
    });

    test('decode rejects malformed JSON', () {
      expect(
        () => codec.decode('{not json'),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects non-object top level', () {
      expect(
        () => codec.decode('[]'),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects missing version', () {
      expect(
        () => codec.decode('{"name": "x", "rootPath": "/y"}'),
        throwsA(
          isA<ProjectFileException>().having(
            (e) => e.message,
            'message',
            contains('version'),
          ),
        ),
      );
    });

    test('decode rejects unknown major version', () {
      expect(
        () => codec.decode(
          '{"version": 99, "name": "x", "rootPath": "/y"}',
        ),
        throwsA(
          isA<ProjectFileException>().having(
            (e) => e.message,
            'message',
            contains('unsupported schema version 99'),
          ),
        ),
      );
    });

    test('decode rejects missing name', () {
      expect(
        () => codec.decode('{"version": 1, "rootPath": "/y"}'),
        throwsA(
          isA<ProjectFileException>().having(
            (e) => e.message,
            'message',
            contains('name'),
          ),
        ),
      );
    });

    test('decode rejects missing rootPath', () {
      expect(
        () => codec.decode('{"version": 1, "name": "x"}'),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects empty name', () {
      expect(
        () => codec.decode(
          '{"version": 1, "name": "", "rootPath": "/y"}',
        ),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects wrong types for list fields', () {
      expect(
        () => codec.decode(
          '{"version": 1, "name": "x", "rootPath": "/y", '
          '"sourceFiles": "not a list"}',
        ),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects unknown language', () {
      expect(
        () => codec.decode(
          '{"version": 1, "name": "x", "rootPath": "/y", '
          '"language": "klingon"}',
        ),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects unknown severity', () {
      expect(
        () => codec.decode(
          '{"version": 1, "name": "x", "rootPath": "/y", '
          '"severityOverrides": {"r/x": "critical"}}',
        ),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('encode emits pretty-printed JSON', () {
      const project = LintProject(name: 'x', rootPath: '/y');
      final encoded = codec.encode(project);
      expect(encoded, contains('\n'));
      expect(encoded, contains('  ')); // 2-space indent
    });

    test('decode treats missing language as systemVerilog (the default)', () {
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y"}
''';
      final decoded = codec.decode(jsonStr);
      expect(decoded.language, HdlLanguage.systemVerilog);
    });

    test('decode handles every supported language', () {
      for (final lang in HdlLanguage.values) {
        const project = LintProject(name: 'x', rootPath: '/y');
        final encoded = codec.encode(project.copyWith(language: lang));
        expect(codec.decode(encoded).language, lang);
      }
    });

    test('decode handles every supported severity', () {
      for (final sev in Severity.values) {
        const project = LintProject(name: 'x', rootPath: '/y');
        final encoded = codec.encode(
          project.copyWith(
            severityOverrides: {'engine/rule': sev},
          ),
        );
        expect(codec.decode(encoded).severityOverrides['engine/rule'], sev);
      }
    });

    test('empty topModule string round-trips as null', () {
      // We never *encode* an empty topModule, but if some upstream tool
      // writes one, the decoder normalizes it to null.
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y", "topModule": ""}
''';
      final decoded = codec.decode(jsonStr);
      expect(decoded.topModule, isNull);
    });

    test('round-trips filterPresets unchanged', () {
      const project = LintProject(
        name: 'p',
        rootPath: '/r',
        filterPresets: [
          NamedFilterPreset(name: 'WIDTHs only', severities: {Severity.error}),
          NamedFilterPreset(name: 'Just verilator', engineIds: {'verilator'}),
        ],
      );
      final decoded = codec.decode(codec.encode(project));
      expect(decoded.filterPresets, hasLength(2));
      expect(decoded.filterPresets[0].name, 'WIDTHs only');
      expect(decoded.filterPresets[0].severities, {Severity.error});
      expect(decoded.filterPresets[1].name, 'Just verilator');
      expect(decoded.filterPresets[1].engineIds, {'verilator'});
    });

    test('decode of older file without filterPresets defaults to empty', () {
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y"}
''';
      final decoded = codec.decode(jsonStr);
      expect(decoded.filterPresets, isEmpty);
    });

    test('decode silently drops malformed filter-preset entries', () {
      const jsonStr = '''
{
  "version": 1,
  "name": "x",
  "rootPath": "/y",
  "filterPresets": [
    {"name": "good"},
    {"name": ""},
    {}
  ]
}
''';
      final decoded = codec.decode(jsonStr);
      expect(decoded.filterPresets, hasLength(1));
      expect(decoded.filterPresets.single.name, 'good');
    });

    test('round-trips sourceFileLanguages unchanged', () {
      const project = LintProject(
        name: 'mixed',
        rootPath: '/r',
        sourceFiles: ['/r/top.sv', '/r/legacy.v', '/r/dut.vhd'],
        sourceFileLanguages: {
          '/r/top.sv': ProjectSourceFileLanguage.systemVerilog,
          '/r/legacy.v': ProjectSourceFileLanguage.verilog,
          '/r/dut.vhd': ProjectSourceFileLanguage.vhdl,
        },
      );
      final decoded = codec.decode(codec.encode(project));
      expect(decoded.sourceFileLanguages, project.sourceFileLanguages);
    });

    test('round-trips sourceFileProvenance unchanged', () {
      const project = LintProject(
        name: 'edam',
        rootPath: '/r',
        sourceFiles: ['/r/src/serv_top.v'],
        sourceFileProvenance: {
          '/r/src/serv_top.v': 'award-winning:serv:serv:1.4.0',
        },
      );
      final decoded = codec.decode(codec.encode(project));
      expect(decoded.sourceFileProvenance, project.sourceFileProvenance);
    });

    test('round-trips constraintFiles unchanged', () {
      const project = LintProject(
        name: 'board',
        rootPath: '/r',
        sourceFiles: ['/r/top.v'],
        constraintFiles: ['/r/pins.pcf', '/r/board.cst'],
      );
      final decoded = codec.decode(codec.encode(project));
      expect(decoded.constraintFiles, ['/r/pins.pcf', '/r/board.cst']);
      expect(decoded, project);
    });

    test('a project without constraint files encodes without the key', () {
      const project = LintProject(name: 'p', rootPath: '/r');
      expect(codec.encode(project), isNot(contains('constraintFiles')));
    });

    group('Liberty files', () {
      test('round-trip libertyFiles and libertyGroups, order kept', () {
        const project = LintProject(
          name: 'lib',
          rootPath: '/r',
          libertyFiles: ['/r/tt.lib', '/r/ss.lib.gz'],
          libertyGroups: {
            'sram': ['/r/sram_tt.lib', '/r/sram_ss.lib'],
            'io': ['/r/io.liberty'],
          },
        );
        final decoded = codec.decode(codec.encode(project));
        expect(decoded.libertyFiles, project.libertyFiles);
        expect(decoded.libertyGroups.keys, <String>['sram', 'io']);
        expect(decoded.libertyGroups['sram'], project.libertyGroups['sram']);
        expect(decoded, project);
      });

      test('a project without Liberty files encodes without the keys', () {
        const project = LintProject(name: 'p', rootPath: '/r');
        final json = codec.encode(project);
        expect(json, isNot(contains('libertyFiles')));
        expect(json, isNot(contains('libertyGroups')));
      });

      test('the order of a group decides equality: it names the reference', () {
        const a = LintProject(
          name: 'p',
          rootPath: '/r',
          libertyGroups: {
            'g': ['/r/a.lib', '/r/b.lib'],
          },
        );
        const b = LintProject(
          name: 'p',
          rootPath: '/r',
          libertyGroups: {
            'g': ['/r/b.lib', '/r/a.lib'],
          },
        );
        expect(a, isNot(b));
      });

      test('decode rejects a malformed libertyGroups', () {
        for (final value in <String>[
          '"tt.lib"',
          '{"g": "tt.lib"}',
          '{"g": [3]}',
          '{"": ["tt.lib"]}',
        ]) {
          expect(
            () => codec.decode(
              '{"version": 1, "name": "x", "rootPath": "/y", '
              '"libertyGroups": $value}',
            ),
            throwsA(isA<ProjectFileException>()),
            reason: value,
          );
        }
      });
    });

    test(
      'decode of an older file without constraintFiles defaults to empty',
      () {
        const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "sourceFiles": ["/y/a.sv"]}
''';
        final decoded = codec.decode(jsonStr);
        expect(decoded.constraintFiles, isEmpty);
        expect(
          codec.decode(codec.encode(decoded)),
          decoded,
          reason: 'an old project round-trips to itself',
        );
      },
    );

    group('parameters', () {
      test('round-trip unchanged', () {
        const project = LintProject(
          name: 'edubos5',
          rootPath: '/r',
          parameters: {'EN_WAIT4REGS': '1', 'W': "8'hff"},
        );
        final decoded = codec.decode(codec.encode(project));
        expect(decoded.parameters, project.parameters);
        expect(decoded, project);
      });

      test('a project without parameters encodes without the key', () {
        const project = LintProject(name: 'p', rootPath: '/r');
        expect(codec.encode(project), isNot(contains('parameters')));
        expect(codec.decode(codec.encode(project)).parameters, isEmpty);
      });

      test('a whole-number JSON value reads as its digits', () {
        final decoded = codec.decode(
          '{"version": 1, "name": "x", "rootPath": "/y", '
          '"parameters": {"EN_WAIT4REGS": 1}}',
        );
        expect(decoded.parameters, {'EN_WAIT4REGS': '1'});
      });

      test('a value or name no engine could take fails the load', () {
        for (final bad in <String>[
          '{"W": "a b"}',
          r'{"W": "\"str\""}',
          '{"W": "1;x"}',
          '{"W": ""}',
          '{"W": 1.5}',
          '{"W": true}',
          '{"1W": "1"}',
          '[1]',
        ]) {
          expect(
            () => codec.decode(
              '{"version": 1, "name": "x", "rootPath": "/y", '
              '"parameters": $bad}',
            ),
            throwsA(isA<ProjectFileException>()),
            reason: bad,
          );
        }
      });
    });

    group('testModePins', () {
      test('round-trip unchanged', () {
        const project = LintProject(
          name: 'p',
          rootPath: '/r',
          testModePins: {'test_mode': 0, 'scan_en': 1},
        );
        final decoded = codec.decode(codec.encode(project));
        expect(decoded.testModePins, project.testModePins);
        expect(decoded, project);
      });

      test('a project without held pins encodes without the key', () {
        const project = LintProject(name: 'p', rootPath: '/r');
        expect(codec.encode(project), isNot(contains('testModePins')));
        expect(codec.decode(codec.encode(project)).testModePins, isEmpty);
      });

      test('a pin that is not a port name or not 0 or 1 fails the load', () {
        for (final bad in <String>[
          '{"test_mode": 2}',
          '{"test_mode": "0"}',
          '{"test_mode": true}',
          '{"t[0]": 1}',
          '{"1t": 1}',
          '[1]',
        ]) {
          expect(
            () => codec.decode(
              '{"version": 1, "name": "x", "rootPath": "/y", '
              '"testModePins": $bad}',
            ),
            throwsA(isA<ProjectFileException>()),
            reason: bad,
          );
        }
      });
    });

    group('gate-level inputs', () {
      test('round-trip unchanged', () {
        const project = LintProject(
          name: 'p',
          rootPath: '/r',
          dontUseCellLists: <String>['pdk/drc_exclude.cells'],
          tieCells: <String>['MYTIE*'],
          supplyNets: <String>['VCCIO', 'VDD?'],
        );
        final decoded = codec.decode(codec.encode(project));
        expect(decoded.dontUseCellLists, project.dontUseCellLists);
        expect(decoded.tieCells, project.tieCells);
        expect(decoded.supplyNets, project.supplyNets);
        expect(decoded, project);
        expect(decoded.hashCode, project.hashCode);
        expect(decoded, isNot(project.copyWith(supplyNets: <String>[])));
      });

      test('a project without them encodes without the keys', () {
        const project = LintProject(name: 'p', rootPath: '/r');
        final text = codec.encode(project);
        expect(text, isNot(contains('dontUseCellLists')));
        expect(text, isNot(contains('tieCells')));
        expect(text, isNot(contains('supplyNets')));
        final decoded = codec.decode(text);
        expect(decoded.dontUseCellLists, isEmpty);
        expect(decoded.supplyNets, isEmpty);
      });
    });

    test('decode rejects a constraintFiles that is not a list of strings', () {
      expect(
        () => codec.decode(
          '{"version": 1, "name": "x", "rootPath": "/y", '
          '"constraintFiles": "pins.pcf"}',
        ),
        throwsA(isA<ProjectFileException>()),
      );
      expect(
        () => codec.decode(
          '{"version": 1, "name": "x", "rootPath": "/y", '
          '"constraintFiles": [3]}',
        ),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test(
      'decode of an older file without sourceFileProvenance defaults to '
      'empty',
      () {
        const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "sourceFiles": ["/y/a.sv"]}
''';
        expect(codec.decode(jsonStr).sourceFileProvenance, isEmpty);
      },
    );

    test(
      'decode of an older file without sourceFileLanguages defaults to empty',
      () {
        const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "sourceFiles": ["/y/a.sv", "/y/b.v"]}
''';
        final decoded = codec.decode(jsonStr);
        expect(decoded.sourceFileLanguages, isEmpty);
        // The typed getter falls back to extension-based detection for
        // every file.
        final typed = decoded.sourceFilesTyped;
        expect(typed[0].language, ProjectSourceFileLanguage.auto);
        expect(typed[0].resolveLanguage(), HdlLanguage.systemVerilog);
        expect(typed[1].resolveLanguage(), HdlLanguage.verilog);
      },
    );

    test('decode rejects an unknown sourceFileLanguages value', () {
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "sourceFileLanguages": {"/y/a.sv": "klingon"}}
''';
      expect(() => codec.decode(jsonStr), throwsA(isA<ProjectFileException>()));
    });

    test('sourceFilesTyped respects explicit per-file language overrides', () {
      const project = LintProject(
        name: 'mixed',
        rootPath: '/r',
        sourceFiles: ['/r/legacy.v'],
        sourceFileLanguages: {
          '/r/legacy.v': ProjectSourceFileLanguage.systemVerilog,
        },
      );
      final typed = project.sourceFilesTyped;
      expect(typed.single.language, ProjectSourceFileLanguage.systemVerilog);
      expect(typed.single.resolveLanguage(), HdlLanguage.systemVerilog);
    });

    test('round-trips customRegexRules unchanged', () {
      const project = LintProject(
        name: 'p',
        rootPath: '/r',
        customRegexRules: [
          CustomRegexRule(
            id: 'no-todo',
            severity: Severity.warning,
            pattern: 'TODO',
            messageTemplate: 'TODO comment at {file}:{line}',
          ),
          CustomRegexRule(
            id: 'no-defparam',
            severity: Severity.error,
            pattern: r'\bdefparam\b',
            patternKind: CustomRulePatternKind.identifier,
            messageTemplate: 'defparam is forbidden',
            filePathGlob: '**/*.sv',
            enabled: false,
          ),
        ],
      );
      final decoded = codec.decode(codec.encode(project));
      expect(decoded.customRegexRules, project.customRegexRules);
    });

    test(
      'decode of an older file without customRegexRules defaults to empty',
      () {
        const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y"}
''';
        final decoded = codec.decode(jsonStr);
        expect(decoded.customRegexRules, isEmpty);
      },
    );

    test('decode rejects a customRegexRules entry with no id', () {
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "customRegexRules": [
   {"severity": "warning", "pattern": "x", "messageTemplate": "x"}
 ]}
''';
      expect(
        () => codec.decode(jsonStr),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects a customRegexRules entry with no pattern', () {
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "customRegexRules": [
   {"id": "r", "severity": "warning", "messageTemplate": "x"}
 ]}
''';
      expect(
        () => codec.decode(jsonStr),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode rejects a customRegexRules entry with an unknown '
        'patternKind value', () {
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "customRegexRules": [
   {"id": "r", "severity": "warning", "pattern": "x",
    "messageTemplate": "x", "patternKind": "klingon"}
 ]}
''';
      expect(
        () => codec.decode(jsonStr),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('decode of a customRegexRules entry without patternKind defaults '
        'to source_text and enabled defaults to true', () {
      const jsonStr = '''
{"version": 1, "name": "x", "rootPath": "/y",
 "customRegexRules": [
   {"id": "r", "severity": "warning", "pattern": "x",
    "messageTemplate": "x"}
 ]}
''';
      final decoded = codec.decode(jsonStr);
      expect(decoded.customRegexRules, hasLength(1));
      expect(
        decoded.customRegexRules.single.patternKind,
        CustomRulePatternKind.sourceText,
      );
      expect(decoded.customRegexRules.single.enabled, isTrue);
    });
  });

  group('projectId', () {
    const codec = ProjectFileCodec();
    const base = LintProject(name: 'soc', rootPath: '.');

    test('round-trips through encode and decode', () {
      final project = base.copyWith(projectId: 'soc-top');
      final decoded = codec.decode(codec.encode(project));
      expect(decoded.projectId, 'soc-top');
      expect(decoded, project);
    });

    test('is absent from the file when the project has none', () {
      expect(codec.encode(base), isNot(contains('projectId')));
      expect(codec.decode(codec.encode(base)).projectId, isNull);
    });

    test('a file written before the key existed decodes to no id', () {
      final decoded = codec.decode(
        '{"version": 1, "name": "soc", "rootPath": "."}',
      );
      expect(decoded.projectId, isNull);
    });

    test('an id outside the pattern is rejected with the rule', () {
      for (final bad in <String>['has space', 'a/b', 'x' * 65, r'a$b']) {
        expect(
          () => codec.decode(
            '{"version": 1, "name": "soc", "rootPath": ".", '
            '"projectId": ${_quote(bad)}}',
          ),
          throwsA(
            isA<ProjectFileException>().having(
              (e) => e.message,
              'message',
              contains('not a valid project id'),
            ),
          ),
          reason: bad,
        );
      }
    });

    test('a non-string id is rejected', () {
      expect(
        () => codec.decode(
          '{"version": 1, "name": "soc", "rootPath": ".", "projectId": 7}',
        ),
        throwsA(isA<ProjectFileException>()),
      );
    });

    test('is compared by value', () {
      expect(
        base.copyWith(projectId: 'a') == base.copyWith(projectId: 'b'),
        isFalse,
      );
      expect(
        base.copyWith(projectId: 'a').hashCode,
        base.copyWith(projectId: 'a').hashCode,
      );
    });

    group('readProjectId', () {
      test('reads the declared id without loading the project', () {
        expect(
          ProjectFileCodec.readProjectId('{"projectId": "soc-top"}'),
          'soc-top',
        );
      });

      test('reads no id from anything unusable', () {
        for (final text in <String>[
          '',
          'not json',
          '[]',
          '{}',
          '{"projectId": 3}',
          '{"projectId": "has space"}',
          '{"projectId": ""}',
        ]) {
          expect(ProjectFileCodec.readProjectId(text), isNull, reason: text);
        }
      });
    });
  });

  group('kProjectFileSchemaVersion', () {
    test('is 1 for the original schema', () {
      expect(kProjectFileSchemaVersion, 1);
    });
  });
}

String _quote(String s) =>
    '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
