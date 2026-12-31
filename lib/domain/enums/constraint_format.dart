// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:path/path.dart' as p;

/// The constraint formats the `constraints` engine reads: one pin format per
/// nextpnr family, and the two Tcl timing formats.
enum ConstraintFormat {
  /// Lattice iCE40, read by nextpnr-ice40: `set_io`.
  pcf('.pcf', 'PCF'),

  /// Lattice ECP5, read by nextpnr-ecp5: `LOCATE COMP`, `IOBUF PORT`.
  lpf('.lpf', 'LPF'),

  /// Gowin, read by nextpnr-himbaechel: `IO_LOC`, `IO_PORT`.
  cst('.cst', 'CST'),

  /// Cologne Chip GateMate, read by nextpnr-himbaechel: `Net`, `Pin_in`,
  /// `Pin_out`, `Pin_inout` with `Loc`.
  ccf('.ccf', 'CCF'),

  /// Synopsys Design Constraints: clocks, exceptions and I/O delays, no pins.
  sdc('.sdc', 'SDC'),

  /// Xilinx Design Constraints: SDC plus `set_property`, which places ports
  /// (`PACKAGE_PIN`). Edalize names it in lower case.
  xdc('.xdc', 'xdc');

  const ConstraintFormat(this.extension, this.edamFileType);

  /// Whether the format is a Tcl command file (SDC, XDC), read by the Tcl
  /// subset reader rather than a line reader.
  bool get isTcl => this == sdc || this == xdc;

  /// The lowercase file extension, with its dot.
  final String extension;

  /// The Edalize `file_type` that names this format in an EDAM file.
  final String edamFileType;

  /// The format of the file at [path] by its extension, or `null` for any
  /// other extension. Never a guess.
  static ConstraintFormat? fromPath(String path) {
    final ext = p.extension(path).toLowerCase();
    for (final format in values) {
      if (format.extension == ext) return format;
    }
    return null;
  }

  /// The format an EDAM `file_type` names, or `null`.
  ///
  /// Edalize compares the string exactly (`f["file_type"] == "PCF"`, and
  /// `xdc` in lower case), so this does too.
  static ConstraintFormat? fromEdamFileType(String fileType) {
    for (final format in values) {
      if (format.edamFileType == fileType) return format;
    }
    return null;
  }

  /// Every extension [fromPath] accepts, for messages.
  static String get extensionList => values.map((f) => f.extension).join(', ');
}
