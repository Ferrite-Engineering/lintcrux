// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_liberty/crux_liberty.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/gatelevel/gate_level_checks.dart';
import 'package:path/path.dart' as p;

/// The gate-level fixtures (`test/fixtures/gate_level/README.md`).
final String gateLevelFixtures = p.join('test', 'fixtures', 'gate_level');

/// A fixture file's path.
String gateLevelFixture(String name) => p.join(gateLevelFixtures, name);

/// The library of `cells.lib`.
GateLevelLibrary fixtureLibrary() =>
    buildGateLevelLibrary(<String, List<LibertyLibrary>>{
      'default': <LibertyLibrary>[
        LibertyParser.parseFile(gateLevelFixture('cells.lib')),
      ],
    });

/// The run of the README: `--dont-use-list exclude.cells --supply-net
/// VCCIO --tie-cell TIEBUF`, with each switchable.
GateLevelInputs fixtureInputs({
  bool dontUseList = true,
  bool vccio = true,
  bool tieList = true,
}) => GateLevelInputs(
  dontUseLists: <GateLevelCellList>[
    if (dontUseList)
      GateLevelCellList(
        gateLevelFixture('exclude.cells'),
        parseCellList(
          File(gateLevelFixture('exclude.cells')).readAsStringSync(),
        ),
      ),
  ],
  tieCells: <String>[if (tieList) 'TIEBUF'],
  supplyNets: <String>[if (vccio) 'VCCIO'],
);

/// The README's row 19: the finding `u_tiebuf` gives without
/// `--tie-cell TIEBUF`.
const String kTieBufUnlisted = 'input-tied-to-supply-net u_tiebuf A 43';

/// One finding as `rule instance pin line`, `-` for no pin: the shape the
/// README's table reads in.
String describeFinding(GateLevelFinding f) =>
    '${f.ruleId} ${f.instance} ${f.pin ?? '-'} '
    '${CdcSourceSpan.parse(f.src)?.line ?? '?'}';

/// The README's complete expected set for `top.v` with
/// `--dont-use-list exclude.cells --supply-net VCCIO --tie-cell TIEBUF`,
/// written from the table, not from the code.
const Set<String> kTopExpected = <String>{
  'input-tied-to-constant u_const B 23',
  'input-tied-to-constant u_vdd A 26',
  'input-tied-to-constant u_leaf.u_inv A 5',
  'input-tied-to-supply-net u_vpwr A 28',
  'input-tied-to-supply-net u_alias A 29',
  'input-tied-to-supply-net u_io A 30',
  'dont-use-instance u_big - 32',
  'dont-use-instance u_lp - 33',
  'floating-input u_empty A 36',
  'floating-input u_omit B 37',
  'floating-input u_x A 38',
};
