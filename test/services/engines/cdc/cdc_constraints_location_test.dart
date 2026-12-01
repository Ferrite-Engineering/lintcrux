// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The one rule for where a CDC constraints file is: the directory of the
// first Verilog or SystemVerilog source, as the CDC engine receives them.
// Expected values are written from that rule, not computed.

@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/domain/models/project_source_file.dart';
import 'package:lintcrux/services/engines/cdc/cdc_constraints_location.dart';
import 'package:path/path.dart' as p;

void main() {
  final root = p.join(p.rootPrefix(p.current), 'proj');

  LintProject project(
    List<String> sources, {
    Map<String, ProjectSourceFileLanguage> languages =
        const <String, ProjectSourceFileLanguage>{},
  }) => LintProject(
    name: 'p',
    rootPath: root,
    sourceFiles: sources,
    sourceFileLanguages: languages,
  );

  test('beside the first source the engine receives', () {
    expect(
      cdcConstraintsPathFor(<String>[
        p.join(root, 'rtl', 'a.sv'),
        p.join(root, 'ip', 'b.v'),
      ]),
      p.join(root, 'rtl', 'cdc.yaml'),
    );
    expect(cdcConstraintsPathFor(const <String>[]), isNull);
  });

  test('a project: never the root unless a source is there', () {
    expect(
      cdcConstraintsPathForProject(project(<String>[p.join('rtl', 'a.sv')])),
      p.join(root, 'rtl', 'cdc.yaml'),
    );
    expect(
      cdcConstraintsPathForProject(project(<String>['top.sv'])),
      p.join(root, 'cdc.yaml'),
    );
  });

  test('a VHDL first source is skipped, as the engine never gets it', () {
    expect(
      cdcConstraintsPathForProject(
        project(<String>[
          p.join(root, 'vhdl', 'top.vhd'),
          p.join(root, 'rtl', 'a.sv'),
        ]),
      ),
      p.join(root, 'rtl', 'cdc.yaml'),
    );
    expect(
      cdcConstraintsPathForProject(
        project(<String>[p.join(root, 'vhdl', 'top.vhd')]),
      ),
      isNull,
    );
  });

  test('a per-file language declaration decides, as it does for routing', () {
    final declared = p.join(root, 'gen', 'wrapper.v');
    expect(
      cdcConstraintsPathForProject(
        project(
          <String>[declared, p.join(root, 'rtl', 'a.sv')],
          languages: <String, ProjectSourceFileLanguage>{
            declared: ProjectSourceFileLanguage.vhdl,
          },
        ),
      ),
      p.join(root, 'rtl', 'cdc.yaml'),
    );
  });
}
