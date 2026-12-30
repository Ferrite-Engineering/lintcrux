// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/sarif_source_context.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/sarif/sarif_file_loader.dart';
import 'package:lintcrux/services/sarif/sarif_reader.dart';
import 'package:lintcrux/services/sarif/streaming_sarif_reader.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';

/// A one-result SARIF document whose location is relative to `%SRCROOT%`,
/// with region text and context, and `originalUriBaseIds` placed before or
/// after `results` (SARIF puts no order on an object's properties).
String _doc({
  bool basesAfterResults = false,
  bool withText = true,
  bool suppressed = false,
}) {
  final bases = <String, dynamic>{
    '%SRCROOT%': <String, dynamic>{'uri': 'file:///home/ada/design/'},
    'RTL': <String, dynamic>{'uri': 'rtl/', 'uriBaseId': '%SRCROOT%'},
    'UNKNOWN': <String, dynamic>{'description': <String, dynamic>{}},
  };
  final result = <String, dynamic>{
    'ruleId': 'WIDTH',
    'level': 'warning',
    'message': <String, dynamic>{'text': 'width mismatch'},
    'locations': [
      <String, dynamic>{
        'physicalLocation': <String, dynamic>{
          'artifactLocation': <String, dynamic>{
            'uri': 'top.sv',
            'uriBaseId': 'RTL',
          },
          'region': <String, dynamic>{
            'startLine': 9,
            'startColumn': 3,
            if (withText) 'snippet': <String, dynamic>{'text': 'assign y = x;'},
          },
          if (withText)
            'contextRegion': <String, dynamic>{
              'startLine': 8,
              'endLine': 10,
              'snippet': <String, dynamic>{
                'text': 'wire y;\n  assign y = x;\nendmodule',
              },
            },
        },
      },
    ],
    if (suppressed)
      'suppressions': [
        <String, dynamic>{'kind': 'external', 'status': 'accepted'},
      ],
  };
  final run = <String, dynamic>{
    'tool': <String, dynamic>{
      'driver': <String, dynamic>{'name': 'verilator'},
    },
    if (!basesAfterResults) 'originalUriBaseIds': bases,
    'results': [result],
    if (basesAfterResults) 'originalUriBaseIds': bases,
  };
  return jsonEncode(<String, dynamic>{
    'version': '2.1.0',
    'runs': [run],
  });
}

void main() {
  const expectedBases = <String, SarifArtifactBase>{
    '%SRCROOT%': SarifArtifactBase(uri: 'file:///home/ada/design/'),
    'RTL': SarifArtifactBase(uri: 'rtl/', uriBaseId: '%SRCROOT%'),
  };

  group('SarifReader keeps the location as written', () {
    final v = const SarifReader().read(_doc()).runs.single.violations.single;

    test('file is the uri, uriBaseId rides along', () {
      expect(v.location.file, 'top.sv');
      expect(v.location.uriBaseId, 'RTL');
    });

    test('the region text and the context are kept', () {
      expect(v.location.snippet, 'assign y = x;');
      expect(
        v.location.contextRegion,
        const SourceContextRegion(
          startLine: 8,
          endLine: 10,
          snippet: 'wire y;\n  assign y = x;\nendmodule',
        ),
      );
    });

    test('the run base table reaches the finding; an entry with no uri is '
        'left out', () {
      expect(v.sourceContext?.originalUriBaseIds, expectedBases);
      expect(v.sourceContext?.reportDirectory, isNull);
    });

    test('identity is unchanged by base, text and context', () {
      final bare = const SarifReader()
          .read(_doc(withText: false))
          .runs
          .single
          .violations
          .single;
      const plain = SourceLocation(file: 'top.sv', line: 9, column: 3);
      expect(v.location, plain);
      expect(v.location.hashCode, plain.hashCode);
      expect(v, bare);
      expect(v.hashCode, bare.hashCode);
      expect(v.copyWith(sourceContext: const SarifSourceContext()), v);
    });

    test('a waiver read with the result keeps the path as written', () {
      final waived = const SarifReader()
          .read(_doc(suppressed: true))
          .runs
          .single
          .violations
          .single;
      expect(waived.suppression!.filePath, 'top.sv');
      expect(waived.suppression!.id, 'sarif:external:top.sv:9:verilator/WIDTH');
    });

    test('a run with no base table gives no context', () {
      final doc = jsonDecode(_doc()) as Map<String, dynamic>;
      ((doc['runs'] as List).single as Map).remove('originalUriBaseIds');
      final read = const SarifReader().readMap(doc);
      expect(read.runs.single.violations.single.sourceContext, isNull);
    });
  });

  group('StreamingSarifReader', () {
    Future<Violation> readOne(String json) async {
      final report = await const StreamingSarifReader().readAll(
        Stream<List<int>>.value(utf8.encode(json)),
      );
      return report.runs.single.violations.single;
    }

    test('reads the same location as the tree reader', () async {
      final v = await readOne(_doc());
      expect(v.location.file, 'top.sv');
      expect(v.location.uriBaseId, 'RTL');
      expect(v.location.snippet, 'assign y = x;');
      expect(v.location.contextRegion?.startLine, 8);
      expect(v.sourceContext?.originalUriBaseIds, expectedBases);
    });

    test('a base table after the results still reaches the findings', () async {
      final v = await readOne(_doc(basesAfterResults: true));
      expect(v.sourceContext?.originalUriBaseIds, expectedBases);
    });

    test('the loader gives every imported finding a context', () async {
      for (final after in [false, true]) {
        final store = InMemoryViolationStore();
        final loader = SarifFileLoader();
        await loader.loadFromString(
          _doc(basesAfterResults: after),
          store: store,
        );
        final v = store.all.single;
        expect(v.sourceContext?.originalUriBaseIds, expectedBases);
        // A string has no directory.
        expect(v.sourceContext?.reportDirectory, isNull);
        loader.dispose();
        await store.dispose();
      }
    });
  });
}
