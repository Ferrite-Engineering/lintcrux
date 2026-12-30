// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io' show File, FileSystemException;

import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/engines/constraints/constraint_parsers.dart';
import 'package:lintcrux/services/engines/constraints/constraints_engine.dart'
    show kMaxConstraintFileBytes;

/// The per-engine option (`perEngineOptions.cdc.asyncInputs`) naming the
/// top-level inputs that are asynchronous: a list of port names, in which
/// `*` matches any run of characters and `?` any one character, so `["*"]`
/// declares every input. `--cdc-async-input` adds to it for one run.
const String kCdcAsyncInputsOption = 'asyncInputs';

/// The asynchronous inputs [options] declares under [kCdcAsyncInputsOption],
/// with a note for every entry that is not a port name.
CdcInputDeclarations asyncInputsFromOptions(Map<String, Object?> options) {
  final raw = options[kCdcAsyncInputsOption];
  if (raw == null) return CdcInputDeclarations.none;
  if (raw is! List) {
    const note =
        '$kCdcAsyncInputsOption must be a list of top-level input names; it '
        'was ignored';
    return const CdcInputDeclarations(notes: <String>[note]);
  }
  final patterns = <CdcInputPattern>[];
  final notes = <String>[];
  for (final entry in raw) {
    if (entry is String && entry.trim().isNotEmpty) {
      patterns.add(CdcInputPattern(entry.trim()));
    } else {
      notes.add(
        '$kCdcAsyncInputsOption: `$entry` is not a top-level input name; it '
        'was ignored',
      );
    }
  }
  return CdcInputDeclarations(asynchronous: patterns, notes: notes);
}

/// The inputs the SDC and XDC files among [constraintFiles] declare
/// synchronous: each port a `set_input_delay` with `-clock` puts a delay on.
///
/// Read by the ports the delay names: `get_ports` with names or globs, or
/// `all_inputs`, or a bare name. `din[*]` names every bit of `din`;
/// `din[3]` names one bit, and the port counts only when every bit is named
/// (`CdcInputDeclarations.synchronousBits`). A delay on pins, through
/// `-of_objects`, a filter, a regular expression, `-nocase` or
/// `remove_from_collection` declares nothing, so the input is decided as if
/// it had no delay. A file that cannot be read declares nothing; the
/// constraints engine reports it.
Future<CdcInputDeclarations> synchronousInputsFromConstraints(
  List<String> constraintFiles,
) async {
  var declarations = CdcInputDeclarations.none;
  for (final path in constraintFiles) {
    final format = ConstraintFormat.fromPath(path);
    if (format == null || !format.isTcl) continue;
    final ConstraintParseResult parsed;
    try {
      final file = File(path);
      if (!file.existsSync() || file.lengthSync() > kMaxConstraintFileBytes) {
        continue;
      }
      parsed = await parseConstraintLines(
        format,
        file
            .openRead()
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter()),
      );
    } on FileSystemException {
      continue;
    }
    declarations = declarations.merge(
      synchronousInputsFromDelays(parsed.ioDelays, origin: path),
    );
  }
  return declarations;
}

/// The inputs [delays] declare synchronous (see
/// [synchronousInputsFromConstraints]).
CdcInputDeclarations synchronousInputsFromDelays(
  Iterable<IoDelay> delays, {
  required String origin,
}) {
  final patterns = <CdcInputPattern>[];
  final bits = <String, Set<String>>{};
  final indexed = RegExp(r'^(.+)\[([^\]]+)\]$');
  for (final delay in delays) {
    if (delay.direction != IoDelayDirection.input) continue;
    if (delay.clock == null) continue;
    if (delay.objects.removed.isNotEmpty) continue;
    for (final query in delay.objects.queries) {
      final isPort =
          query.kind == ConstraintObjectKind.port ||
          (query.kind == null && query.command.isEmpty);
      if (!isPort) continue;
      if (query.regexp ||
          query.nocase ||
          query.filter != null ||
          query.ofObjects != null) {
        continue;
      }
      if (query.command == 'all_inputs' ||
          (query.command == 'get_ports' && query.patterns.isEmpty)) {
        patterns.add(CdcInputPattern('*', origin: origin));
        continue;
      }
      for (final raw in query.patterns) {
        final name = unescapeGlob(raw);
        final m = indexed.firstMatch(name);
        if (m == null) {
          patterns.add(CdcInputPattern(name, origin: origin));
        } else if (m.group(2) == '*') {
          patterns.add(CdcInputPattern(m.group(1)!, origin: origin));
        } else if (int.tryParse(m.group(2)!) != null &&
            !hasGlobWildcard(m.group(1)!)) {
          (bits[m.group(1)!] ??= <String>{}).add(m.group(2)!);
        }
      }
    }
  }
  return CdcInputDeclarations(synchronous: patterns, synchronousBits: bits);
}
