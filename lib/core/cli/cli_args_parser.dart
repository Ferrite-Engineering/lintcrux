// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:args/args.dart';
import 'package:lintcrux/core/cli/cli_args.dart';
import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/domain/models/test_mode_pin.dart';
import 'package:lintcrux/domain/models/top_parameters.dart';

/// Parses LintCrux CLI arguments into a [CliArgs] snapshot.
///
/// Backed by `package:args` so behavior matches the broader Dart CLI
/// ecosystem (`pub`, `flutter`, `melos`). The parser is total: it
/// either returns a [CliArgsParseResult] with the parsed [CliArgs] or
/// a usage error wrapping the human-readable error message produced
/// by `args`.
class CliArgsParser {
  /// Creates a parser. Stateless — safe to construct as `const` and
  /// reuse across invocations.
  CliArgsParser() : _parser = _buildParser();

  final ArgParser _parser;

  /// Parses [args] and returns a [CliArgsParseResult]. On parser
  /// failure (unknown flag, missing value), `error` is non-null and
  /// `args` is `null`; callers should print `usage` plus the error and
  /// exit non-zero. On success, `args` is non-null and `error` is `null`.
  CliArgsParseResult parse(List<String> args) {
    final ArgResults results;
    try {
      results = _parser.parse(args);
    } on FormatException catch (e) {
      return CliArgsParseResult(error: e.message, usage: usage);
    }

    final binaryPaths = <String, String>{};
    for (final engineId in binaryPathEngineIds) {
      final v = results['$engineId-path'] as String?;
      if (v != null && v.isNotEmpty) {
        binaryPaths[engineId] = v;
      }
    }
    // The checkrtl engine's binary setting is its plugin file.
    final checkrtlPlugin = results[kCheckrtlPluginOption] as String?;
    if (checkrtlPlugin != null && checkrtlPlugin.isNotEmpty) {
      binaryPaths['checkrtl'] = checkrtlPlugin;
    }

    // `--sarif <path>` is the shorthand for `--export sarif --out <path>`.
    // Normalize it here so every downstream consumer reads one pair of
    // fields instead of branching on which spelling the user typed.
    final sarifShorthand = results['sarif'] as String?;
    var exportFormat = results['export'] as String?;
    var exportOut = results['out'] as String?;
    if (sarifShorthand != null && sarifShorthand.isNotEmpty) {
      exportFormat ??= kSarifExportFormat;
      exportOut ??= sarifShorthand;
    }

    // An `--export` with no destination, or an `--out` with no format,
    // is a usage error rather than a silently-skipped export: a CI step
    // that meant to produce an upload artifact and produced nothing must
    // fail loudly, not pass.
    if (exportFormat != null && (exportOut == null || exportOut.isEmpty)) {
      return CliArgsParseResult(
        error:
            'Option "--export $exportFormat" requires "--out <path>" '
            '(or use the "--sarif <path>" shorthand).',
        usage: usage,
      );
    }
    if (exportOut != null && exportFormat == null) {
      return CliArgsParseResult(
        error: 'Option "--out" requires "--export <format>".',
        usage: usage,
      );
    }
    if (exportFormat != null && !kExportFormats.contains(exportFormat)) {
      return CliArgsParseResult(
        error:
            'Unknown export format "$exportFormat". '
            'Expected one of: ${kExportFormats.join(', ')}.',
        usage: usage,
      );
    }

    // A budget that is not a positive whole number of seconds is a usage
    // error: `--engine-timeout 0` would kill every engine on the spot, and
    // a fractional or negative value says the caller meant something else.
    Duration? engineTimeout;
    final timeoutRaw = results[kEngineTimeoutOption] as String?;
    if (timeoutRaw != null) {
      final seconds = int.tryParse(timeoutRaw.trim());
      if (seconds == null || seconds <= 0) {
        return CliArgsParseResult(
          error:
              'Option "--$kEngineTimeoutOption" expects a positive whole '
              'number of seconds, got "$timeoutRaw".',
          usage: usage,
        );
      }
      engineTimeout = Duration(seconds: seconds);
    }

    // The format of a constraint file is its extension. An extension that is
    // not one of the six is a usage error, not a guess: a file read under
    // the wrong grammar would report every line as unrecognised, or none.
    final constraintFiles = <String>[
      ...(results[kConstraintsOption] as List<String>? ?? const <String>[]),
    ];
    for (final file in constraintFiles) {
      if (ConstraintFormat.fromPath(file) == null) {
        return CliArgsParseResult(
          error:
              'Option "--$kConstraintsOption" cannot tell the format of '
              '"$file": expected one of ${ConstraintFormat.extensionList}.',
          usage: usage,
        );
      }
    }

    // `--liberty <file>` and `--liberty-group <name>=<file>`. A file without
    // a Liberty extension, or a group without a name, is a usage error: a
    // run that silently dropped a corner would report its cells as missing,
    // or pass a library it never read.
    final libertyFiles = <String>[
      ...(results[kLibertyOption] as List<String>? ?? const <String>[]),
    ];
    final libertyGroups = <String, List<String>>{};
    for (final raw
        in results[kLibertyGroupOption] as List<String>? ?? const <String>[]) {
      final eq = raw.indexOf('=');
      if (eq <= 0 || eq == raw.length - 1) {
        return CliArgsParseResult(
          error:
              'Option "--$kLibertyGroupOption" expects NAME=FILE, got "$raw".',
          usage: usage,
        );
      }
      (libertyGroups[raw.substring(0, eq)] ??= <String>[]).add(
        raw.substring(eq + 1),
      );
    }
    for (final file in <String>[
      ...libertyFiles,
      for (final files in libertyGroups.values) ...files,
    ]) {
      if (!isLibertyPath(file)) {
        return CliArgsParseResult(
          error:
              'Option "--$kLibertyOption" takes a Liberty file '
              '(${kLibertyExtensions.join(', ')}), got "$file".',
          usage: usage,
        );
      }
    }

    // `--param NAME=VALUE`, under the same rules as the project file's
    // `parameters` map. A malformed one is a usage error: run with it
    // dropped, the job would lint the default configuration and pass.
    final parameters = <String, String>{};
    for (final raw
        in results[kParamOption] as List<String>? ?? const <String>[]) {
      final eq = raw.indexOf('=');
      final problem = eq <= 0
          ? 'expected NAME=VALUE, got "$raw"'
          : parameterProblem(raw.substring(0, eq), raw.substring(eq + 1));
      if (problem != null) {
        return CliArgsParseResult(
          error: 'Option "--$kParamOption": $problem.',
          usage: usage,
        );
      }
      parameters[raw.substring(0, eq)] = raw.substring(eq + 1);
    }

    // `--test-mode PORT[=0|1]`, under the same rules as the project file's
    // `testModePins` map; no value holds the pin at 1, as checkrtl's own
    // `-testmode` does. A malformed one is a usage error: run with it
    // dropped, a test bypass the job meant to hold is reported as a defect.
    final testModePins = <String, int>{};
    for (final raw
        in results[kTestModeOption] as List<String>? ?? const <String>[]) {
      final eq = raw.indexOf('=');
      final name = eq < 0 ? raw : raw.substring(0, eq);
      final value = eq < 0 ? 1 : int.tryParse(raw.substring(eq + 1).trim());
      final problem = testModePinProblem(name, value);
      if (problem != null) {
        return CliArgsParseResult(
          error: 'Option "--$kTestModeOption": $problem.',
          usage: usage,
        );
      }
      testModePins[name] = value!;
    }

    // `--json` writes one document to stdout. An export beside it would be a
    // second answer with its own failure, so the two do not combine; and
    // `--limit` / `--offset` page that document, so without it they would be
    // ignored, which a command line never is.
    final json = results[kJsonFlag] as bool? ?? false;
    if (json && exportFormat != null) {
      return CliArgsParseResult(
        error:
            'Option "--$kJsonFlag" writes the findings to stdout and does not '
            'combine with "--export" or "--sarif"; run the export separately.',
        usage: usage,
      );
    }
    final page = <String, int>{};
    for (final (option, max) in <(String, int)>[
      (kLimitOption, kMaxLimit),
      (kOffsetOption, 0),
    ]) {
      final raw = results[option] as String?;
      if (raw == null) continue;
      if (!json) {
        return CliArgsParseResult(
          error:
              'Option "--$option" pages the "--$kJsonFlag" document; add '
              '"--$kJsonFlag".',
          usage: usage,
        );
      }
      final value = int.tryParse(raw.trim());
      if (value == null || value < 0 || (max > 0 && value > max)) {
        return CliArgsParseResult(
          error:
              'Option "--$option" expects a whole number'
              '${max > 0 ? ' from 0 to $max' : ', 0 or more'}, got "$raw".',
          usage: usage,
        );
      }
      page[option] = value;
    }

    final parsed = CliArgs(
      cdcStrict: results[kCdcStrictFlag] as bool? ?? false,
      testModePins: Map<String, int>.unmodifiable(testModePins),
      cdcAsyncInputs: List<String>.unmodifiable(<String>[
        for (final name
            in results[kCdcAsyncInputOption] as List<String>? ??
                const <String>[])
          if (name.trim().isNotEmpty) name.trim(),
      ]),
      json: json,
      limit: page[kLimitOption],
      offset: page[kOffsetOption],
      parameters: Map<String, String>.unmodifiable(parameters),
      constraintFiles: List<String>.unmodifiable(constraintFiles),
      libertyFiles: List<String>.unmodifiable(libertyFiles),
      libertyGroups: <String, List<String>>{
        for (final e in libertyGroups.entries)
          e.key: List<String>.unmodifiable(e.value),
      },
      dontUseCellLists: _nonBlank(results[kDontUseListOption]),
      tieCells: _nonBlank(results[kTieCellOption]),
      supplyNets: _nonBlank(results[kSupplyNetOption]),
      paths: List<String>.unmodifiable(results.rest),
      configPath: results['config'] as String?,
      sarifOutputPath: exportFormat == kSarifExportFormat ? exportOut : null,
      sessionPath: results['session'] as String?,
      workspacePath: results['workspace'] as String?,
      exitCodeOnFindings: results['exit-code'] as bool? ?? false,
      showHelp: results['help'] as bool? ?? false,
      showVersion: results['version'] as bool? ?? false,
      importFilelistPath: results['import-filelist'] as String?,
      importEdamPath: results['import-edam'] as String?,
      engineBinaryPaths: Map<String, String>.unmodifiable(binaryPaths),
      topModule: results['top'] as String?,
      exportFormat: exportFormat,
      exportOutputPath: exportOut,
      baselinePath: results['baseline'] as String?,
      baselineAuthor: results['author'] as String?,
      failOnNewViolations: results['fail-on-new-violations'] as bool? ?? false,
      allowMissingEngines: results['allow-missing-engines'] as bool? ?? false,
      engineIds: List<String>.unmodifiable(
        (results['engine'] as List<String>?) ?? const <String>[],
      ),
      quiet: results['quiet'] as bool? ?? false,
      engineTimeout: engineTimeout,
      sarifRoot: switch (results[kSarifRootOption] as String?) {
        final String s when s.isNotEmpty => s,
        _ => null,
      },
      relativeTo: switch (results[kRelativeToOption] as String?) {
        final String s when s.isNotEmpty => s,
        _ => null,
      },
    );
    return CliArgsParseResult(args: parsed, usage: usage);
  }

  /// The `--export` value that selects SARIF 2.1.0 output.
  static const String kSarifExportFormat = 'sarif';

  /// The option that sets the per-engine wall-clock budget, in seconds.
  static const String kEngineTimeoutOption = 'engine-timeout';

  /// The option naming the directory SARIF paths are written relative to.
  static const String kSarifRootOption = 'sarif-root';

  /// The option naming the directory JSON, CSV and HTML export paths are
  /// written relative to.
  static const String kRelativeToOption = 'relative-to';

  /// The repeatable option naming a constraint file to check.
  static const String kConstraintsOption = 'constraints';

  /// The repeatable option naming a Liberty file of the `default` group.
  static const String kLibertyOption = 'liberty';

  /// The repeatable option naming a Liberty file of a named group,
  /// `NAME=FILE`.
  static const String kLibertyGroupOption = 'liberty-group';

  /// The extensions a Liberty file may have, lowercase.
  static const List<String> kLibertyExtensions = <String>[
    '.lib',
    '.lib.gz',
    '.liberty',
    '.liberty.gz',
  ];

  /// Whether [path] has one of [kLibertyExtensions].
  static bool isLibertyPath(String path) {
    final lower = path.toLowerCase();
    return kLibertyExtensions.any(lower.endsWith);
  }

  /// The repeatable option naming a cell list file whose cells the
  /// gatelevel engine reports as dont_use.
  static const String kDontUseListOption = 'dont-use-list';

  /// The repeatable option naming a cell (or glob) the gatelevel engine
  /// treats as a tie cell.
  static const String kTieCellOption = 'tie-cell';

  /// The repeatable option naming a net (or glob) the gatelevel engine
  /// treats as a supply net.
  static const String kSupplyNetOption = 'supply-net';

  /// The trimmed, non-blank values of a repeatable option.
  static List<String> _nonBlank(Object? values) =>
      List<String>.unmodifiable(<String>[
        for (final value in values as List<String>? ?? const <String>[])
          if (value.trim().isNotEmpty) value.trim(),
      ]);

  /// The option naming the checkrtl Yosys plugin file for this run.
  static const String kCheckrtlPluginOption = 'checkrtl-plugin';

  /// The repeatable option setting one top-level parameter, `NAME=VALUE`.
  static const String kParamOption = 'param';

  /// The flag that writes the findings as one JSON document on stdout.
  static const String kJsonFlag = 'json';

  /// The flag that runs the cdc engine in strict mode for this invocation.
  static const String kCdcStrictFlag = 'cdc-strict';

  /// The repeatable option holding one test pin at a constant,
  /// `PORT[=0|1]`.
  static const String kTestModeOption = 'test-mode';

  /// The repeatable option naming a top-level input the cdc engine treats as
  /// asynchronous for this invocation.
  static const String kCdcAsyncInputOption = 'cdc-async-input';

  /// The option naming how many findings the `--json` document lists.
  static const String kLimitOption = 'limit';

  /// The option naming the first finding the `--json` document lists.
  static const String kOffsetOption = 'offset';

  /// How many findings the `--json` document lists without `--limit`.
  static const int kDefaultLimit = 100;

  /// The largest `--limit`.
  static const int kMaxLimit = 1000;

  /// The budget the headless runner applies when [kEngineTimeoutOption] is
  /// absent. One definition, quoted in the usage text and used as the
  /// runner's default.
  static const int kDefaultEngineTimeoutSeconds = 300;

  /// Every value `--export <format>` accepts. Matches the four formats
  /// `ViolationExporters` can emit; keep the two in sync.
  static const List<String> kExportFormats = <String>[
    kSarifExportFormat,
    'json',
    'csv',
    'html',
  ];

  /// Engines that accept a `--<engineId>-path` CLI override: every engine
  /// in `defaultEngineRegistry()` that starts a binary of its own. CDC is
  /// absent because it runs Yosys and reads `--yosys-path` (see
  /// `binaryEngineIdFor`).
  static const List<String> binaryPathEngineIds = <String>[
    'verilator',
    'verible',
    'slang',
    'ghdl',
    'svlint',
    'yosys',
  ];

  /// Multi-line usage block. Callers print this for `--help` and on
  /// parse error. Wrapped at 76 columns to match Dart-tool conventions.
  String get usage =>
      '''
Usage: lintcrux [options] [path...]
       lintcrux rule <engine>/<rule> --json
       lintcrux waivers <project.lintcrux> --json
       lintcrux baseline set|clear [options] <project>
       lintcrux liberty-diff <old> <new> [--json] [--fail-on-change]
       lintcrux mcp [--root <dir>]

Aggregate Verilog/SystemVerilog/VHDL lint output across multiple
engines and surface every warning in a single dashboard.

The `lintcrux` executable built from bin/lintcrux.dart runs headless:
it loads the project, runs the enabled engines, applies waivers and the
baseline, writes the requested export, and exits with a meaningful code.
No window is opened. The desktop app shares this argument parser.

With --json the findings are written to stdout as one JSON document, the
same document `lintcrux mcp` returns to an agent; the exit codes below
are unchanged. `rule` describes one rule, `waivers` lists the waivers in
force for a project, `baseline set` runs the lint and freezes its findings
into the baseline file (`baseline clear` deletes it), `liberty-diff`
lists what changed between two releases of a Liberty library, and `mcp`
serves lint, rule and waivers as Model Context Protocol tools on stdin and
stdout (`lintcrux <command> --help`).

Positional arguments:
  path                  One or more files to lint. May be:
                          - a .lintcrux project file, or
                          - one or more .v / .sv / .vhd / .vhdl
                            source files forming an ad-hoc project.
                        A positional that is neither is reported as an
                        error and exits 64, never silently ignored.
                        With --liberty or --liberty-group and no path,
                        the run checks the Liberty files alone.

${_parser.usage}
Exit codes:
   0  clean: nothing to report, or findings no gate failed on (no gate
      asked for, every finding in the baseline, or within the ceiling)
   1  violations: --exit-code was passed and findings remain
   2  new violations: --fail-on-new-violations was passed and a finding
      is absent from the baseline
   3  run failed: an engine failed, timed out, or was unavailable; the
      named project could not be loaded (unparseable, no sources, or a
      listed source missing); or the export could not be written
   4  over threshold: the organization's signed ciGateThreshold was
      exceeded. There is no flag for it: it comes from .crux-policy.json
  64  usage error: bad flag, an unusable positional argument, or a
      path that does not exist
  65  data error: --import-filelist / --import-edam could not
      convert the input file

Examples:
  lintcrux project.lintcrux
  lintcrux foo.v bar.sv --top top_module --engine verilator
  lintcrux project.lintcrux --export sarif --out lint.sarif --exit-code
  lintcrux project.lintcrux --fail-on-new-violations
  lintcrux baseline set project.lintcrux
  lintcrux project.lintcrux --config ci-overrides.lintcrux --exit-code
  lintcrux top.v --top top --constraints pins.pcf
  lintcrux top.v --top top --constraints board.xdc
  lintcrux top.sv --top top --test-mode test_mode=0
  lintcrux --liberty hd_tt.lib --liberty hd_ss.lib --liberty hd_ff.lib
  lintcrux --liberty-group std=hd_tt.lib --liberty-group std=hd_ss.lib \\
           --liberty-group sram=sram_tt.lib
  lintcrux top.v --top top --liberty hd_tt.lib \\
           --dont-use-list drc_exclude.cells --supply-net VCCIO
  lintcrux liberty-diff old/hd_tt.lib new/hd_tt.lib
''';

  static ArgParser _buildParser() {
    final parser = ArgParser();
    for (final id in binaryPathEngineIds) {
      parser.addOption(
        '$id-path',
        valueHelp: 'path',
        help:
            'Override the $id binary location for this run only. '
            'Equivalent to setting Custom in Settings → Engines but '
            'scoped to a single invocation. Honored by CI scripts.'
            '${id == 'yosys' ? ' Also the binary the cdc and checkrtl engines run.' : ''}',
      );
    }
    return parser
      ..addOption(
        kCheckrtlPluginOption,
        valueHelp: 'checkrtl.so',
        help:
            'The checkrtl Yosys plugin for this run only, as Settings → '
            'Engines → checkrtl sets it. The plugin is built for one Yosys '
            '(0.71 or later) and runs only in that Yosys: point --yosys-path '
            'at it. Without a plugin the checkrtl engine is off; with '
            '--engine checkrtl and no plugin the run fails (exit 3).',
      )
      ..addOption(
        'config',
        abbr: 'c',
        valueHelp: 'path',
        help:
            'Overlay a partial .lintcrux document (JSON) on top of the '
            'loaded project. Only the keys present in the overlay are '
            'replaced. Useful for per-CI tuning without editing the '
            'project file in-tree.',
      )
      ..addOption(
        'top',
        valueHelp: 'module',
        help:
            'Top module / entity name. Required by some engines for '
            'elaboration ordering. Sets the top module for an ad-hoc '
            'positional source-file run, and overrides the project '
            "file's topModule when one is loaded.",
      )
      ..addMultiOption(
        'engine',
        valueHelp: 'id',
        help:
            'Run only this engine (repeatable). One of verilator, '
            'verible, slang, yosys, ghdl, svlint, cdc, constraints, checkrtl, '
            'netlist, liberty, gatelevel. '
            "Overrides the project's enabledEngineIds for this invocation: "
            'the usual shape for a CI image that only installs one engine. '
            'netlist runs the rules the project turns on under '
            'perEngineOptions.netlist.rules.',
      )
      ..addMultiOption(
        kParamOption,
        valueHelp: 'NAME=VALUE',
        splitCommas: false,
        help:
            'Set a top-level parameter of the design for this run '
            "(repeatable), on top of the project's own parameters. Passed to "
            'every engine that elaborates: Verilator and Slang as -G, Yosys '
            'and the engines built on it as hierarchy -chparam (which needs a '
            "top module). VALUE is a number such as 1 or 8'hff, or an "
            'identifier.',
      )
      ..addMultiOption(
        kConstraintsOption,
        valueHelp: 'file',
        help:
            'Check this FPGA constraint file against the design (repeatable). '
            "Pin files (.pcf, .lpf, .cst, .ccf) and an XDC's PACKAGE_PIN are "
            "checked against the top module's ports; SDC and XDC object "
            'queries against its ports, nets, cells and pins, with a summary '
            'of ports that have no I/O delay and a check for combinational '
            "loops. Added to the project's own constraintFiles. Needs a top "
            'module: pass --top, or set it in the project. A run with no top '
            'module did not run (exit 3), it is never clean.',
      )
      ..addMultiOption(
        kLibertyOption,
        valueHelp: 'file',
        splitCommas: false,
        help:
            'Check this Liberty library file (.lib, .lib.gz, .liberty, '
            '.liberty.gz) as one corner of the library named default '
            '(repeatable, in order: the first is the reference corner the '
            'others are compared with). Each file is checked on its own '
            '(related power and ground pins, function expressions, duplicate '
            'cells) and the corners against the first (pins, pg_pins, '
            "dont_use, missing cells). Added to the project's own "
            'libertyFiles. Needs no source file.',
      )
      ..addMultiOption(
        kLibertyGroupOption,
        valueHelp: 'name=file',
        splitCommas: false,
        help:
            'Add this Liberty file as a corner of the library group NAME '
            '(repeatable; files with one NAME form one library, in the order '
            'given). Groups are checked separately and never compared with '
            "each other. Adds to the project's libertyGroups entry of that "
            'name.',
      )
      ..addMultiOption(
        kDontUseListOption,
        valueHelp: 'file',
        splitCommas: false,
        help:
            'Report every instance of a cell this list names, as the gatelevel '
            'engine reports a Liberty dont_use cell (repeatable). One cell '
            "name or * ? glob per line, # comments: sky130's "
            "drc_exclude.cells format. Added to the project's "
            'dontUseCellLists.',
      )
      ..addMultiOption(
        kTieCellOption,
        valueHelp: 'cell',
        splitCommas: false,
        help:
            'Treat this cell (or * ? glob) as a tie cell in the gatelevel '
            'engine (repeatable), besides the cells whose Liberty output '
            "function is a constant. Added to the project's tieCells.",
      )
      ..addMultiOption(
        kSupplyNetOption,
        valueHelp: 'net',
        splitCommas: false,
        help:
            'Treat this net (or * ? glob) as a supply net in the gatelevel '
            'engine (repeatable), besides every Liberty pg_pin name, so a cell '
            "input tied to it is reported. Added to the project's supplyNets.",
      )
      ..addFlag(
        kCdcStrictFlag,
        negatable: false,
        help:
            'Run the cdc engine in strict mode: every synchronizer stage must '
            'carry the ASYNC_REG attribute (cdc/missing-async-reg), and any '
            'logic before a synchronizer, a lone inverter included, is an '
            'error. The same as "perEngineOptions": {"cdc": {"strict": true}} '
            'in the project file.',
      )
      ..addMultiOption(
        kTestModeOption,
        valueHelp: 'PORT[=0|1]',
        splitCommas: false,
        help:
            'Hold this input port at a constant for this run (repeatable; 1 '
            "when no value is given), on top of the project's own "
            'testModePins and any SDC set_case_analysis on a port. The cdc '
            'engine treats it as a constant, so a reset synchronizer with a '
            'test bypass (rst_n_sync | test_mode) is not reported as logic on '
            'an asynchronous reset; checkrtl is passed it as -testmode.',
      )
      ..addMultiOption(
        kCdcAsyncInputOption,
        valueHelp: 'port',
        help:
            'Treat this top-level input as asynchronous in the cdc engine '
            '(repeatable; * and ? match as in a glob, so "*" names every '
            'input). Each of its bits becomes a source in a domain of its '
            'own, async:<port>, so a flop that samples it without a '
            'synchronizer is reported. Added to "perEngineOptions": {"cdc": '
            '{"asyncInputs": [...]}} in the project file. Without a '
            'declaration an input is asynchronous when it reaches the first '
            'stage of a synchronizer, and otherwise synchronous to the flops '
            'that sample it.',
      )
      ..addOption(
        'export',
        valueHelp: 'format',
        allowed: kExportFormats,
        help:
            'Write the aggregated violation set in this format to the '
            '--out path. Requires --out.',
      )
      ..addOption(
        'out',
        abbr: 'o',
        valueHelp: 'path',
        help: 'Destination file for --export. Requires --export.',
      )
      ..addOption(
        'sarif',
        valueHelp: 'out.sarif',
        help:
            'Shorthand for "--export sarif --out <path>". Writes the '
            'aggregated violation set as SARIF 2.1.0, suitable for '
            'upload to GitHub Code Scanning or GitLab SAST.',
      )
      ..addOption(
        kSarifRootOption,
        valueHelp: 'dir',
        help:
            'Directory SARIF paths are written relative to and declared as '
            '%SRCROOT%. Default: the nearest enclosing git repository root '
            'of the project, else the project root. GitHub code scanning '
            'resolves paths against the repository root, so set this when '
            'the checkout root is not the git root.',
      )
      ..addOption(
        kRelativeToOption,
        valueHelp: 'dir',
        help:
            'Directory the file paths in a JSON, CSV or HTML export are '
            'written relative to. Default: the project root. A path outside '
            'it stays absolute. SARIF uses --sarif-root instead.',
      )
      ..addOption(
        'baseline',
        valueHelp: 'path',
        help:
            'Baseline file consulted by --fail-on-new-violations. '
            'Defaults to .lintcrux-baseline.json in the project root. '
            '`lintcrux baseline set` writes it.',
      )
      ..addOption(
        'author',
        valueHelp: 'name',
        help:
            'Author recorded in the baseline file by `lintcrux baseline set`. '
            'Left out by default: the file is committed and shared.',
      )
      ..addOption(
        'session',
        valueHelp: 'session.lintcrux-session',
        help:
            'Apply UI state from this .lintcrux-session file after '
            'opening the project (selection, filters, sort).',
      )
      ..addOption(
        'workspace',
        valueHelp: 'name.lintcrux-workspace',
        help:
            'Open the named workspace on launch, replacing the '
            'auto-saved workspace document. Any positional .lintcrux '
            'paths still open as additional tabs in the loaded '
            'workspace.',
      )
      ..addFlag(
        'exit-code',
        negatable: false,
        help:
            'Exit 1 when any non-suppressed violation is present at '
            'end of run. Use to gate CI on lint clean.',
      )
      ..addFlag(
        'fail-on-new-violations',
        negatable: false,
        help:
            'Exit 2 when a violation is present that the baseline does '
            'not contain. Pre-existing findings do not fail the build. '
            'Composes with --exit-code.',
      )
      ..addFlag(
        'allow-missing-engines',
        negatable: false,
        help:
            'Treat an engine whose binary cannot be found as skipped '
            'rather than as a run failure. Off by default: a CI job '
            'that asked for an engine and silently ran none is a false '
            'clean result.',
      )
      ..addFlag(
        kJsonFlag,
        negatable: false,
        help:
            'Write the findings to stdout as one JSON document: the outcome, '
            'every engine run, the counts and the findings with absolute '
            'paths. The exit code is unchanged. Does not combine with '
            '--export or --sarif.',
      )
      ..addOption(
        kLimitOption,
        valueHelp: 'n',
        help:
            'With --json: list at most n findings, from 0 to $kMaxLimit. '
            'Default $kDefaultLimit. The counts and the total cover every '
            'finding.',
      )
      ..addOption(
        kOffsetOption,
        valueHelp: 'n',
        help: 'With --json: list findings from the n-th, counting from 0.',
      )
      ..addFlag(
        'quiet',
        abbr: 'q',
        negatable: false,
        help:
            'Suppress the per-violation listing; print only the summary '
            'line and any diagnostics. Exit codes are unaffected.',
      )
      ..addOption(
        kEngineTimeoutOption,
        valueHelp: 'seconds',
        help:
            'Wall-clock budget per engine, after which the engine is killed '
            'and the run fails (exit 3). Default '
            '$kDefaultEngineTimeoutSeconds; without this option the engines '
            'that elaborate with Yosys (yosys, cdc, constraints, checkrtl, netlist) get '
            'a budget '
            'that grows with the size of the sources, never less. Given, it '
            'applies to every engine.',
      )
      ..addOption(
        'import-filelist',
        valueHelp: 'rtl.f',
        help:
            'Import a Vivado-style `.f` filelist into a new '
            '`.lintcrux` project beside the input. Recursive `-f` '
            'includes, `+incdir+`, `+define+`, and env-variable '
            'expansion are honored. The new project is opened on '
            'launch unless `--help` / `--version` is also present.',
      )
      ..addOption(
        'import-edam',
        valueHelp: 'design.eda.yml',
        help:
            'Import a FuseSoC/Edalize EDAM file into a new `.lintcrux` '
            'project beside the input. Sources, include dirs, defines, '
            'toplevel, per-file language, Verilator options, and `.vlt` '
            'waivers are honored; per-file core provenance is recorded. '
            'Generate the EDAM with `fusesoc run --target=lint --setup '
            '<core>`. The new project is opened on launch (GUI) or '
            'linted (headless).',
      )
      ..addFlag(
        'reset-telemetry-consent',
        negatable: false,
        help:
            "Testing aid. Forget this installation's telemetry answer so "
            'the one-time first-launch disclosure appears again. The '
            'installation ID is kept. Acted on during GUI bootstrap; the '
            'headless runner accepts and ignores it. The dialog only appears '
            'at all on a build where telemetry is live '
            '(--dart-define=TELEMETRY_DEV=true, or BETA_PERIOD=false).',
      )
      ..addFlag(
        'reset-eula',
        negatable: false,
        help:
            "Testing aid. Forget this installation's acceptance of the "
            'End User License Agreement so it is presented again on this '
            'launch. Acted on during GUI bootstrap; the headless runner '
            'accepts and ignores it.',
      )
      ..addFlag(
        'help',
        abbr: 'h',
        negatable: false,
        help: 'Print this usage block and exit.',
      )
      ..addFlag(
        'version',
        negatable: false,
        help: 'Print the LintCrux version string and exit.',
      );
  }
}

/// Result of [CliArgsParser.parse].
///
/// Either [args] (success) or [error] (parse failure) is non-null;
/// [usage] is always populated so the caller can print a helpful
/// usage block on either path.
class CliArgsParseResult {
  /// Creates a parse result. Pass [args] on success or [error] on
  /// failure; [usage] is required either way.
  const CliArgsParseResult({
    required this.usage,
    this.args,
    this.error,
  }) : assert(
         (args != null) ^ (error != null),
         'exactly one of args / error must be non-null',
       );

  /// The successfully parsed arguments, or `null` on parse failure.
  final CliArgs? args;

  /// A human-readable error message produced by the underlying
  /// `package:args` parser. Suitable for printing to stderr verbatim.
  final String? error;

  /// The CLI usage block. Always populated; callers print it for
  /// `--help`, on parse error, and from `?` triggers in the future.
  final String usage;

  /// `true` when the parser succeeded.
  bool get isSuccess => args != null;
}
