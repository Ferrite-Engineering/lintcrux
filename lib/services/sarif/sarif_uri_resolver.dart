// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/domain/models/sarif_source_context.dart';
import 'package:path/path.dart' as p;

/// Turns a SARIF `artifactLocation` into the local paths the file may be at.
///
/// A report LintCrux writes names each file relative to `%SRCROOT%` and
/// records, in `run.originalUriBaseIds`, where `%SRCROOT%` was on the machine
/// that wrote it (SARIF 2.1.0 §3.4.4, §3.14.14). Opening the relative path
/// as written resolves it against the process working directory, which is
/// `/` for an app started from the Finder, so the preview never found it.
///
/// [candidatePaths] lists, in order, every place the file may be:
///
/// 1. through the location's `uriBaseId` and the run's `originalUriBaseIds`,
///    following a base that is itself relative to another base;
/// 2. relative to the directory of the SARIF file (a report copied with its
///    sources, or the recorded base missing on this machine);
/// 3. relative to a source folder the user chose.
///
/// The caller reads them in order and takes the first that exists. Nothing
/// here touches the file system, so the logic is tested on any host, with
/// [p.Context] standing in for the platform (`p.windows` for drive letters).
///
/// URIs are decoded (`my%20top.sv` is `my top.sv`), `file:` URIs become
/// paths (`file:///C:/work/top.sv` is `C:\work\top.sv` on Windows), and a
/// relative reference spelled with `\` (written by some Windows tools,
/// though not a valid URI) is read as `/`. In a location's relative `uri`,
/// `?` and `#` are part of the file name, and a `%` is tried both as an
/// escape and as itself: LintCrux's own writer puts the relative path into
/// the uri unencoded (so imported findings keep the path waivers match on).
class SarifUriResolver {
  /// Creates a resolver for paths in [context]'s style (the host's by
  /// default).
  SarifUriResolver({p.Context? context}) : _ctx = context ?? p.context;

  final p.Context _ctx;

  bool get _windows => _ctx.style == p.Style.windows;

  /// Bases nested deeper than this are treated as unresolvable; it also stops
  /// a base table whose ids refer to each other in a cycle.
  static const int maxBaseDepth = 16;

  /// The local paths, most likely first, where the file a SARIF location
  /// names may be found.
  ///
  /// [file] is `artifactLocation.uri` as written and [uriBaseId] its base.
  /// [sourceContext] is the run's base table and report directory; `null`
  /// for a finding no report produced, whose [file] is then tried as written
  /// (an engine path, already absolute). [sourceRoot] is a folder the user
  /// chose for relative paths, tried last.
  ///
  /// An absolute path or `file:` URI yields just that path. A URI of any
  /// other scheme (`https:`) yields nothing local.
  List<String> candidatePaths({
    required String file,
    String? uriBaseId,
    SarifSourceContext? sourceContext,
    String? sourceRoot,
  }) {
    if (file.isEmpty) return const <String>[];
    final absolute = absolutePath(file);
    if (absolute != null) return <String>[absolute];
    final relative = relativePath(file);
    final out = <String>[];
    void add(String? path) {
      if (path != null && !out.contains(path)) out.add(path);
    }

    // The uri decoded, as RFC 3986 reads it, then with every `%` taken
    // literally: LintCrux writes a relative path into the uri as it is, so
    // its report names a file called `100%25.sv` as `100%25.sv`.
    final readings = <String>[
      file,
      if (file.contains('%')) file.replaceAll('%', '%25'),
    ];
    void addUnder(String directory) {
      for (final reading in readings) {
        final path = relativePath(reading);
        if (path != null) add(_ctx.normalize(_ctx.join(directory, path)));
      }
    }

    if (relative != null) {
      final bases =
          sourceContext?.originalUriBaseIds ??
          const <String, SarifArtifactBase>{};
      if (uriBaseId != null) {
        for (final reading in readings) {
          add(resolveThroughBase(reading, uriBaseId, bases));
        }
      }
      final reportDirectory = sourceContext?.reportDirectory;
      if (reportDirectory != null && reportDirectory.isNotEmpty) {
        addUnder(reportDirectory);
      }
    }
    // A finding an engine reported: its path is what the engine said, tried
    // first, as it always was.
    if (sourceContext == null && !_hasNonFileScheme(file)) add(file);
    if (relative != null && sourceRoot != null && sourceRoot.isNotEmpty) {
      addUnder(sourceRoot);
    }
    return out;
  }

  /// Whether [file] is relative, so a chosen source folder could resolve it.
  bool isRelative(String file) =>
      file.isNotEmpty &&
      absolutePath(file) == null &&
      relativePath(file) != null;

  /// The local path an absolute [uri] names: an absolute path in this
  /// context's style, or a `file:` URI. `null` for a relative reference or a
  /// URI of another scheme.
  String? absolutePath(String uri) {
    if (_ctx.isAbsolute(uri) && !_looksLikeFileUri(uri)) {
      return _ctx.normalize(uri);
    }
    final parsed = _tryParse(uri);
    if (parsed == null || !parsed.hasScheme) return null;
    if (parsed.scheme != 'file') return null;
    return _toFilePath(parsed);
  }

  /// [uri] as a relative path in this context's style, percent-decoded;
  /// `null` when [uri] is absolute or has a scheme.
  String? relativePath(String uri) {
    if (uri.isEmpty || _ctx.isAbsolute(uri)) return null;
    final parsed = _tryParse(_reference(uri));
    if (parsed == null) return null;
    if (parsed.hasScheme ||
        parsed.hasAuthority ||
        parsed.path.startsWith('/')) {
      return null;
    }
    final segments = parsed.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    return _ctx.normalize(_ctx.joinAll(segments));
  }

  /// The local path of the relative [uri] resolved through [uriBaseId] in
  /// [bases], or `null` when the base is not in the table, has no absolute
  /// root, or is not a `file:` location.
  String? resolveThroughBase(
    String uri,
    String uriBaseId,
    Map<String, SarifArtifactBase> bases,
  ) {
    final base = _baseUri(uriBaseId, bases, 0);
    if (base == null) return null;
    final reference = _tryParse(_reference(uri));
    if (reference == null || reference.hasScheme) return null;
    final resolved = base.resolveUri(reference);
    if (resolved.scheme != 'file') return null;
    return _toFilePath(resolved);
  }

  /// The absolute URI, ending in `/`, that base [id] stands for.
  Uri? _baseUri(String id, Map<String, SarifArtifactBase> bases, int depth) {
    if (depth >= maxBaseDepth) return null;
    final entry = bases[id];
    if (entry == null || entry.uri.isEmpty) return null;
    final raw = entry.uri;
    // A base given as a plain absolute path rather than a URI: read it as
    // the directory it names.
    if (_ctx.isAbsolute(raw) && !_looksLikeFileUri(raw)) {
      return Uri.directory(raw, windows: _windows);
    }
    final parsed = _tryParse(_slashes(raw));
    if (parsed == null) return null;
    // SARIF requires a base URI to end in `/`; one that does not is still
    // meant as a directory, and resolving against it would drop its last
    // segment.
    final dir = parsed.path.endsWith('/')
        ? parsed
        : parsed.replace(path: '${parsed.path}/');
    if (dir.hasScheme) return dir;
    final parentId = entry.uriBaseId;
    if (parentId == null) return null;
    final parent = _baseUri(parentId, bases, depth + 1);
    return parent?.resolveUri(dir);
  }

  String? _toFilePath(Uri uri) {
    // What `Uri.toFilePath` refuses: a query or fragment, and a host (a UNC
    // share) anywhere but Windows.
    if (uri.hasQuery || uri.hasFragment) return null;
    if (!_windows && uri.host.isNotEmpty) return null;
    try {
      return _ctx.normalize(uri.toFilePath(windows: _windows));
      // A report is untrusted input, and toFilePath has further refusals
      // (characters a Windows path cannot hold): an unresolvable path, not
      // a crash of the preview.
      // ignore: avoid_catching_errors
    } on UnsupportedError {
      return null;
    }
  }

  static Uri? _tryParse(String value) {
    try {
      return Uri.parse(value);
    } on FormatException {
      return null;
    }
  }

  static String _slashes(String value) => value.replaceAll(r'\', '/');

  /// A location's relative [uri] made ready to parse: `\` read as `/`, and
  /// `?` and `#` read as part of the file name. A URI would read them as a
  /// query and a fragment (RFC 3986 §3.4, §3.5), but a file has neither, and
  /// LintCrux writes a relative path into the uri as it is, so its report
  /// names `rtl/a#b.sv` as `rtl/a#b.sv`, which would otherwise lose
  /// everything from the `#` on.
  static String _reference(String uri) =>
      _slashes(uri).replaceAll('?', '%3F').replaceAll('#', '%23');

  static bool _looksLikeFileUri(String value) =>
      value.toLowerCase().startsWith('file:');

  bool _hasNonFileScheme(String value) {
    if (_ctx.isAbsolute(value)) return false;
    final parsed = _tryParse(value);
    return parsed != null && parsed.hasScheme && parsed.scheme != 'file';
  }
}
