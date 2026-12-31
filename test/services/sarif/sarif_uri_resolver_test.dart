// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/sarif_source_context.dart';
import 'package:lintcrux/services/sarif/sarif_uri_resolver.dart';
import 'package:path/path.dart' as p;

/// Pure path logic: every expectation is derived by hand from SARIF 2.1.0
/// §3.4.4 (a relative `uri` is resolved against the base its `uriBaseId`
/// names), SARIF §3.14.14 (`originalUriBaseIds`, whose entries may be
/// relative to another base) and RFC 3986 §5.2 (reference resolution), and
/// none touches the file system, so the suite runs the same on Linux, macOS
/// and Windows. Windows behaviour is checked through `p.windows`.
void main() {
  final posix = SarifUriResolver(context: p.posix);
  final windows = SarifUriResolver(context: p.windows);

  const srcRoot = <String, SarifArtifactBase>{
    '%SRCROOT%': SarifArtifactBase(uri: 'file:///home/ada/design/'),
  };

  group('%SRCROOT% with originalUriBaseIds', () {
    test('a relative uri resolves through its base', () {
      expect(
        posix.resolveThroughBase('rtl/top.sv', '%SRCROOT%', srcRoot),
        '/home/ada/design/rtl/top.sv',
      );
    });

    test('the resolved path is the first candidate', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/top.sv',
          uriBaseId: '%SRCROOT%',
          sourceContext: const SarifSourceContext(
            originalUriBaseIds: srcRoot,
            reportDirectory: '/srv/ci/reports',
          ),
        ),
        <String>['/home/ada/design/rtl/top.sv', '/srv/ci/reports/rtl/top.sv'],
      );
    });

    test('a base without the trailing slash is still a directory', () {
      expect(
        posix.resolveThroughBase('rtl/top.sv', 'ROOT', const {
          'ROOT': SarifArtifactBase(uri: 'file:///home/ada/design'),
        }),
        '/home/ada/design/rtl/top.sv',
      );
    });

    test('a base written as a plain absolute path is accepted', () {
      expect(
        posix.resolveThroughBase('rtl/top.sv', 'ROOT', const {
          'ROOT': SarifArtifactBase(uri: '/home/ada/design/'),
        }),
        '/home/ada/design/rtl/top.sv',
      );
    });

    test('percent-encoding is decoded in the uri and in the base', () {
      expect(
        posix.resolveThroughBase('rtl/my%20top.sv', 'ROOT', const {
          'ROOT': SarifArtifactBase(uri: 'file:///home/ada/my%20design/'),
        }),
        '/home/ada/my design/rtl/my top.sv',
      );
    });

    test('dot segments are removed (RFC 3986 §5.2.4)', () {
      expect(
        posix.resolveThroughBase('rtl/../pkg/defs.svh', '%SRCROOT%', srcRoot),
        '/home/ada/design/pkg/defs.svh',
      );
    });
  });

  group('nested bases', () {
    const nested = <String, SarifArtifactBase>{
      'REPO': SarifArtifactBase(uri: 'file:///home/ada/repo/'),
      'RTL': SarifArtifactBase(uri: 'hw/rtl/', uriBaseId: 'REPO'),
      'CORE': SarifArtifactBase(uri: 'core/', uriBaseId: 'RTL'),
    };

    test('a base relative to another base resolves through both', () {
      expect(
        posix.resolveThroughBase('alu.sv', 'RTL', nested),
        '/home/ada/repo/hw/rtl/alu.sv',
      );
    });

    test('three levels resolve', () {
      expect(
        posix.resolveThroughBase('alu.sv', 'CORE', nested),
        '/home/ada/repo/hw/rtl/core/alu.sv',
      );
    });

    test('a relative base whose parent is missing does not resolve', () {
      expect(
        posix.resolveThroughBase('alu.sv', 'RTL', const {
          'RTL': SarifArtifactBase(uri: 'hw/rtl/', uriBaseId: 'REPO'),
        }),
        isNull,
      );
    });

    test('a relative base with no parent does not resolve', () {
      expect(
        posix.resolveThroughBase('alu.sv', 'RTL', const {
          'RTL': SarifArtifactBase(uri: 'hw/rtl/'),
        }),
        isNull,
      );
    });

    test('bases that name each other in a cycle do not resolve', () {
      expect(
        posix.resolveThroughBase('alu.sv', 'A', const {
          'A': SarifArtifactBase(uri: 'a/', uriBaseId: 'B'),
          'B': SarifArtifactBase(uri: 'b/', uriBaseId: 'A'),
        }),
        isNull,
      );
    });
  });

  group('a missing base falls back to the SARIF directory', () {
    test('a base id absent from the table', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/top.sv',
          uriBaseId: '%SRCROOT%',
          sourceContext: const SarifSourceContext(
            reportDirectory: '/srv/ci/reports',
          ),
        ),
        <String>['/srv/ci/reports/rtl/top.sv'],
      );
    });

    test('a base entry with no uri (an unknown location)', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/top.sv',
          uriBaseId: 'ROOT',
          sourceContext: const SarifSourceContext(
            originalUriBaseIds: {'ROOT': SarifArtifactBase(uri: '')},
            reportDirectory: '/srv/ci/reports',
          ),
        ),
        <String>['/srv/ci/reports/rtl/top.sv'],
      );
    });

    test('no uriBaseId at all', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/top.sv',
          sourceContext: const SarifSourceContext(
            originalUriBaseIds: srcRoot,
            reportDirectory: '/srv/ci/reports',
          ),
        ),
        <String>['/srv/ci/reports/rtl/top.sv'],
      );
    });

    test('a chosen source folder comes after the report directory', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/top.sv',
          uriBaseId: '%SRCROOT%',
          sourceContext: const SarifSourceContext(
            originalUriBaseIds: srcRoot,
            reportDirectory: '/srv/ci/reports',
          ),
          sourceRoot: '/Users/ada/checkout',
        ),
        <String>[
          '/home/ada/design/rtl/top.sv',
          '/srv/ci/reports/rtl/top.sv',
          '/Users/ada/checkout/rtl/top.sv',
        ],
      );
    });

    test('an imported relative path is never tried against the working '
        'directory', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/top.sv',
          uriBaseId: '%SRCROOT%',
          sourceContext: const SarifSourceContext(),
        ),
        isEmpty,
      );
    });

    test('a finding no report produced is tried as the engine wrote it, '
        'before a chosen source folder', () {
      expect(posix.candidatePaths(file: '/p/a.sv'), <String>['/p/a.sv']);
      expect(posix.candidatePaths(file: 'a.sv'), <String>['a.sv']);
      expect(
        posix.candidatePaths(file: 'a.sv', sourceRoot: '/src'),
        <String>['a.sv', '/src/a.sv'],
      );
    });

    test('a uri of another scheme has no local candidate', () {
      expect(
        posix.candidatePaths(
          file: 'https://example.com/rtl/top.sv',
          sourceContext: const SarifSourceContext(reportDirectory: '/r'),
        ),
        isEmpty,
      );
    });
  });

  group('absolute uris', () {
    test('an absolute file: URI is that path', () {
      expect(
        posix.candidatePaths(
          file: 'file:///home/ada/design/rtl/top.sv',
          sourceContext: const SarifSourceContext(reportDirectory: '/r'),
        ),
        <String>['/home/ada/design/rtl/top.sv'],
      );
    });

    test('an absolute path is that path', () {
      expect(
        posix.candidatePaths(
          file: '/home/ada/design/rtl/top.sv',
          sourceContext: const SarifSourceContext(reportDirectory: '/r'),
        ),
        <String>['/home/ada/design/rtl/top.sv'],
      );
    });

    test('isRelative tells a chosen folder could help', () {
      expect(posix.isRelative('rtl/top.sv'), isTrue);
      expect(posix.isRelative('/rtl/top.sv'), isFalse);
      expect(posix.isRelative('file:///rtl/top.sv'), isFalse);
      expect(posix.isRelative(''), isFalse);
    });
  });

  group('Windows-style URIs', () {
    test('a drive-letter base resolves to a drive path', () {
      expect(
        windows.resolveThroughBase('rtl/top.sv', '%SRCROOT%', const {
          '%SRCROOT%': SarifArtifactBase(uri: 'file:///C:/work/design/'),
        }),
        r'C:\work\design\rtl\top.sv',
      );
    });

    test('a drive-letter file: URI is a drive path', () {
      expect(
        windows.candidatePaths(
          file: 'file:///C:/work/design/rtl/top.sv',
          sourceContext: const SarifSourceContext(),
        ),
        <String>[r'C:\work\design\rtl\top.sv'],
      );
    });

    test('a lower-case, percent-encoded drive URI decodes', () {
      expect(
        windows.resolveThroughBase('rtl/my%20top.sv', 'ROOT', const {
          'ROOT': SarifArtifactBase(uri: 'file:///d:/My%20Work/'),
        }),
        r'd:\My Work\rtl\my top.sv',
      );
    });

    test('the report directory fallback joins with backslashes', () {
      expect(
        windows.candidatePaths(
          file: 'rtl/top.sv',
          uriBaseId: '%SRCROOT%',
          sourceContext: const SarifSourceContext(
            reportDirectory: r'D:\reports',
          ),
        ),
        <String>[r'D:\reports\rtl\top.sv'],
      );
    });

    test('a relative uri spelled with backslashes is read as slashes', () {
      expect(
        windows.candidatePaths(
          file: r'rtl\top.sv',
          sourceContext: const SarifSourceContext(
            reportDirectory: r'D:\reports',
          ),
        ),
        <String>[r'D:\reports\rtl\top.sv'],
      );
      expect(
        windows.resolveThroughBase(r'rtl\top.sv', '%SRCROOT%', const {
          '%SRCROOT%': SarifArtifactBase(uri: 'file:///C:/work/design/'),
        }),
        r'C:\work\design\rtl\top.sv',
      );
    });

    test('a plain drive path is absolute', () {
      expect(
        windows.candidatePaths(
          file: r'C:\work\design\rtl\top.sv',
          sourceContext: const SarifSourceContext(reportDirectory: r'D:\r'),
        ),
        <String>[r'C:\work\design\rtl\top.sv'],
      );
    });

    test('a UNC base resolves on Windows', () {
      expect(
        windows.resolveThroughBase('rtl/top.sv', 'ROOT', const {
          'ROOT': SarifArtifactBase(uri: 'file://server/share/design/'),
        }),
        r'\\server\share\design\rtl\top.sv',
      );
    });

    test('a UNC base has no local path off Windows', () {
      expect(
        posix.resolveThroughBase('rtl/top.sv', 'ROOT', const {
          'ROOT': SarifArtifactBase(uri: 'file://server/share/design/'),
        }),
        isNull,
      );
    });
  });

  // RFC 3986: `%` starts a percent-encoding (§2.1), `?` a query (§3.4) and
  // `#` a fragment (§3.5). LintCrux writes a relative path into the uri as
  // it is, so its reports carry such names raw. A location's uri names a
  // file, which has no query and no fragment, so `#` and `?` there are part
  // of the name; a `%` is tried decoded first (RFC 3986 §2.1, as another
  // tool would mean it), then as itself.
  group('file names with %, # and ?', () {
    for (final name in const ['a#b.sv', 'q?.sv', 'my top.sv']) {
      test('"$name" written raw still resolves to itself', () {
        expect(
          posix.resolveThroughBase('rtl/$name', '%SRCROOT%', srcRoot),
          '/home/ada/design/rtl/$name',
        );
        expect(
          posix.candidatePaths(
            file: 'rtl/$name',
            sourceContext: const SarifSourceContext(
              reportDirectory: '/srv/ci/reports',
            ),
          ),
          <String>['/srv/ci/reports/rtl/$name'],
        );
      });
    }

    test('a % is tried as an escape, then as itself, at each place', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/100%25.sv',
          uriBaseId: '%SRCROOT%',
          sourceContext: const SarifSourceContext(
            originalUriBaseIds: srcRoot,
            reportDirectory: '/srv/ci/reports',
          ),
          sourceRoot: '/src',
        ),
        <String>[
          '/home/ada/design/rtl/100%.sv',
          '/home/ada/design/rtl/100%25.sv',
          '/srv/ci/reports/rtl/100%.sv',
          '/srv/ci/reports/rtl/100%25.sv',
          '/src/rtl/100%.sv',
          '/src/rtl/100%25.sv',
        ],
      );
    });

    test('an encoded name from another tool still decodes first', () {
      expect(
        posix
            .candidatePaths(
              file: 'rtl/my%20top.sv',
              uriBaseId: '%SRCROOT%',
              sourceContext: const SarifSourceContext(
                originalUriBaseIds: srcRoot,
              ),
            )
            .first,
        '/home/ada/design/rtl/my top.sv',
      );
    });

    test('a % that starts no escape is read once, as itself', () {
      expect(
        posix.candidatePaths(
          file: 'rtl/100%.sv',
          sourceContext: const SarifSourceContext(
            reportDirectory: '/srv/ci/reports',
          ),
        ),
        <String>['/srv/ci/reports/rtl/100%.sv'],
      );
    });

    test('a raw # resolves on Windows too', () {
      expect(
        windows.resolveThroughBase('rtl/a#b.sv', 'ROOT', const {
          'ROOT': SarifArtifactBase(uri: 'file:///C:/work/design/'),
        }),
        r'C:\work\design\rtl\a#b.sv',
      );
    });
  });
}
