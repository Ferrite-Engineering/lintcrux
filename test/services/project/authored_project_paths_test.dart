// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// What the desktop app writes into a project file it creates or adds to,
// under Windows and POSIX path rules on every host.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/project/authored_project_paths.dart';
import 'package:lintcrux/services/project/project_file_service.dart';
import 'package:lintcrux/services/project/project_path_resolver.dart';
import 'package:path/path.dart' as p;

void main() {
  group('mergeAuthoredEntries under Windows rules', () {
    const dir = r'C:\work\proj';
    List<String> merge(List<String> authored, List<String> picked) =>
        mergeAuthoredEntries(authored, picked, dir, context: p.windows);

    test('an older backslash entry is rewritten, not listed twice', () {
      expect(
        merge(<String>[r'rtl\top.sv'], <String>[r'C:\work\proj\rtl\top.sv']),
        <String>['rtl/top.sv'],
      );
    });

    test('the match ignores case, as the file system does', () {
      expect(
        merge(<String>[r'RTL\Top.sv'], <String>[r'C:\work\proj\rtl\top.sv']),
        <String>['rtl/top.sv'],
      );
    });

    test('a new file is appended and the order is kept', () {
      expect(
        merge(
          <String>['a.sv', r'rtl\top.sv', 'z.sv'],
          <String>[r'C:\work\proj\rtl\uart.sv', r'C:\work\proj\rtl\top.sv'],
        ),
        <String>['a.sv', 'rtl/top.sv', 'z.sv', 'rtl/uart.sv'],
      );
    });

    test('a file on another drive stays absolute', () {
      expect(
        merge(<String>[], <String>[r'D:\ip\fifo.sv']),
        <String>[r'D:\ip\fifo.sv'],
      );
    });
  });

  group('mergeAuthoredEntries under POSIX rules', () {
    const dir = '/work/proj';
    List<String> merge(List<String> authored, List<String> picked) =>
        mergeAuthoredEntries(authored, picked, dir, context: p.posix);

    test('a project saved on Windows: its backslash entry is matched', () {
      expect(
        merge(<String>[r'rtl\top.sv'], <String>['/work/proj/rtl/top.sv']),
        <String>['rtl/top.sv'],
      );
    });

    test('a twin from an earlier merge is not added again', () {
      expect(
        merge(<String>['rtl/top.sv'], <String>['/work/proj/rtl/top.sv']),
        <String>['rtl/top.sv'],
      );
    });

    test('an absolute entry for the same file is matched too', () {
      expect(
        merge(
          <String>['/work/proj/rtl/top.sv'],
          <String>[
            '/work/proj/rtl/./top.sv',
          ],
        ),
        <String>['rtl/top.sv'],
      );
    });

    test('a new file is appended; entries nothing names are untouched', () {
      expect(
        merge(
          <String>[r'lib\pkg.sv', 'rtl/top.sv'],
          <String>['/work/proj/rtl/uart.sv'],
        ),
        <String>[r'lib\pkg.sv', 'rtl/top.sv', 'rtl/uart.sv'],
      );
    });

    test('picking the same file twice adds it once', () {
      expect(
        merge(<String>[], <String>[
          '/work/proj/rtl/top.sv',
          '/work/proj/rtl/top.sv',
        ]),
        <String>['rtl/top.sv'],
      );
    });

    test('a file outside the project is written relative to it', () {
      expect(
        merge(<String>[], <String>['/work/ip/fifo.sv']),
        <String>['../ip/fifo.sv'],
      );
    });
  });

  group('newProjectFile', () {
    test('writes the root as `.`, never the folder it was made in', () {
      final made = newProjectFile('/home/alice/soc/soc');
      expect(made.path, '/home/alice/soc/soc.lintcrux');
      expect(made.project.name, 'soc');
      expect(made.project.rootPath, '.');
    });

    test('keeps an extension the dialog already added', () {
      expect(newProjectFile('/x/p.lintcrux').path, '/x/p.lintcrux');
    });

    test(
      'a project made here and copied elsewhere opens with the new folder as '
      'its root',
      () async {
        final tmp = Directory.systemTemp.createTempSync('lintcrux_new_proj_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final made = newProjectFile(p.join(tmp.path, 'a', 'soc'));
        Directory(p.dirname(made.path)).createSync(recursive: true);
        const service = ProjectFileService();
        await service.write(made.path, made.project);

        final copyDir = Directory(p.join(tmp.path, 'b'))..createSync();
        final copy = File(
          made.path,
        ).copySync(p.join(copyDir.path, 'soc.lintcrux'));
        final read = await service.read(copy.path);
        expect(read.rootPath, '.');
        final resolved = resolveProjectPaths(read, copyDir.path);
        expect(resolved.rootPath, p.normalize(copyDir.path));
      },
    );
  });
}
