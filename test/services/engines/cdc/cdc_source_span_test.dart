// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';

// The position a CDC finding (and the waiver written against it) anchors to.
// Amaranth netlists carry `src` spans in Python libraries next to, or instead
// of, the design's own; Yosys's techmap libraries do the same for
// mapped cells. A span in a library is never the answer.

void main() {
  group('a span in a library is never taken', () {
    test('the Python standard library alone is no position', () {
      expect(
        CdcSourceSpan.parse('/usr/lib/python3.12/contextlib.py:148'),
        isNull,
      );
      expect(
        CdcSourceSpan.parse('/usr/lib64/python3.9/contextlib.py:10.1-10.2'),
        isNull,
      );
    });

    test('a site-packages or dist-packages file alone is no position', () {
      expect(
        CdcSourceSpan.parse(
          '/home/dev/.venv/lib/python3.12/site-packages/amaranth/hdl/_dsl.py'
          ':486.5-486.9',
        ),
        isNull,
      );
      expect(
        CdcSourceSpan.parse(
          '/usr/lib/python3/dist-packages/amaranth/hdl/_ir.py:12',
        ),
        isNull,
      );
    });

    test('a Windows Python library alone is no position', () {
      expect(
        CdcSourceSpan.parse(
          r'C:\Python312\Lib\site-packages\amaranth\x.py:4',
        ),
        isNull,
      );
      expect(
        CdcSourceSpan.parse(r'C:\Python312\Lib\contextlib.py:148'),
        isNull,
      );
    });

    test('the design span after a library span is the one taken', () {
      expect(
        CdcSourceSpan.parse(
          '/usr/lib/python3.12/contextlib.py:148|design.py:12.3-12.9',
        ),
        const CdcSourceSpan(file: 'design.py', line: 12, column: 3),
      );
      expect(
        CdcSourceSpan.parse(
          '/opt/oss/share/yosys/ice40/cells_sim.v:10.1-10.5|rtl/top.v:4.2-4.9',
        ),
        const CdcSourceSpan(file: 'rtl/top.v', line: 4, column: 2),
      );
    });

    test("Yosys's own libraries are libraries", () {
      expect(CdcSourceSpan.parse('<yosys-share>/ice40/cells_map.v:5'), isNull);
      expect(
        CdcSourceSpan.parse('/src/yosys/techlibs/common/simlib.v:3.1-3.4'),
        isNull,
      );
      expect(
        CdcSourceSpan.parse(r'C:\oss\share\yosys\gowin\arith_map.v:7'),
        isNull,
      );
    });

    test('a design directory with a library-like name is still the design', () {
      for (final file in <String>[
        'rtl/lib/top.v',
        'rtl/share/top.v',
        'hw/python/top.py',
        '/home/dev/proj/lib/sync.sv',
        'Lib/top.v',
      ]) {
        expect(
          CdcSourceSpan.parse('$file:3.1-3.4'),
          CdcSourceSpan(file: file, line: 3, column: 1),
          reason: file,
        );
      }
    });
  });

  group('parsing is otherwise unchanged', () {
    test('a Windows drive letter stays in the file', () {
      expect(
        CdcSourceSpan.parse(r'C:\rtl\top.v:12.3-14.5'),
        const CdcSourceSpan(file: r'C:\rtl\top.v', line: 12, column: 3),
      );
    });

    test('the short file:line form is column 1', () {
      expect(
        CdcSourceSpan.parse('top.v:7'),
        const CdcSourceSpan(file: 'top.v', line: 7, column: 1),
      );
    });

    test('a line below 1 is refused', () {
      expect(CdcSourceSpan.parse('top.v:0.1-0.4'), isNull);
    });

    test('the first span wins when it is the design', () {
      expect(
        CdcSourceSpan.parse('a.v:3.1-3.4|b.v:9.1-9.2'),
        const CdcSourceSpan(file: 'a.v', line: 3, column: 1),
      );
    });

    test('nothing, or no position, is no span', () {
      expect(CdcSourceSpan.parse(null), isNull);
      expect(CdcSourceSpan.parse(''), isNull);
      expect(CdcSourceSpan.parse('top.v'), isNull);
      expect(CdcSourceSpan.parse('top.v:'), isNull);
    });
  });
}
