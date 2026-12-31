// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/sarif_source_context.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/source_preview/source_preview_provider.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';

/// Serves nothing, as the browser's reader does.
class _NoFileSystem implements SourceReader {
  @override
  Future<List<String>?> readLines(String file) async => null;
}

Violation _finding({
  String? uriBaseId = '%SRCROOT%',
  String context = 'module top;\n  logic spare;\nendmodule',
  SarifSourceContext? sourceContext = const SarifSourceContext(
    originalUriBaseIds: {
      '%SRCROOT%': SarifArtifactBase(uri: 'file:///ci/work/'),
    },
    reportDirectory: '/ci/reports',
  ),
}) => Violation(
  engineId: 'verilator',
  ruleId: 'verilator/UNUSED',
  severity: Severity.warning,
  message: 'Signal is not used: spare',
  location: SourceLocation(
    file: 'rtl/top.sv',
    line: 2,
    column: 3,
    uriBaseId: uriBaseId,
    contextRegion: SourceContextRegion(
      startLine: 1,
      endLine: 3,
      snippet: context,
    ),
  ),
  sourceContext: sourceContext,
);

/// The preview cache key: equal only when everything the window is made
/// from is equal, though the findings are equal by identity regardless.
void main() {
  test('the same finding from the same report is the same request', () {
    expect(SourcePreviewRequest(_finding()), SourcePreviewRequest(_finding()));
    expect(
      SourcePreviewRequest(_finding()).hashCode,
      SourcePreviewRequest(_finding()).hashCode,
    );
  });

  final variants = <String, Violation>{
    'another excerpt': _finding(
      context: 'module top;\n  wire spare;\nendmodule',
    ),
    'another base id': _finding(uriBaseId: 'REPO'),
    'another report directory': _finding(
      sourceContext: const SarifSourceContext(
        originalUriBaseIds: {
          '%SRCROOT%': SarifArtifactBase(uri: 'file:///ci/work/'),
        },
        reportDirectory: '/elsewhere',
      ),
    ),
    'another base table': _finding(
      sourceContext: const SarifSourceContext(
        originalUriBaseIds: {
          '%SRCROOT%': SarifArtifactBase(uri: 'file:///home/ada/work/'),
        },
        reportDirectory: '/ci/reports',
      ),
    ),
    'no report': _finding(sourceContext: null),
  };
  for (final MapEntry(key: what, value: other) in variants.entries) {
    test('$what is another request, though the finding is equal', () {
      expect(other, _finding(), reason: 'identity must not change');
      expect(
        SourcePreviewRequest(other),
        isNot(SourcePreviewRequest(_finding())),
      );
    });
  }

  test(
    'a finding equal to one already previewed shows its own excerpt',
    () async {
      final container = ProviderContainer(
        overrides: [
          sourcePreviewServiceProvider.overrideWithValue(
            SourcePreviewService(reader: _NoFileSystem()),
          ),
        ],
      );
      addTearDown(container.dispose);
      Future<List<String>> lines(Violation v) async => (await container.read(
        sourcePreviewWindowProvider(SourcePreviewRequest(v)).future,
      ))!.lines;

      expect(await lines(_finding()), contains('  logic spare;'));
      expect(
        await lines(_finding(context: 'module top;\n  wire spare;\nendmodule')),
        contains('  wire spare;'),
      );
    },
  );
}
