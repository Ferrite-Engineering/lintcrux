#!/usr/bin/env python3
# Copyright 2026 Ferrite Engineering LLC
# SPDX-License-Identifier: Apache-2.0
"""Records what Yosys and Verilator say about the netlist-rule fixtures.

For each design in test/fixtures/systemverilog/netlist_initial_value/
(plant.sv, nested.sv) it writes, beside the design:

  <design>.proc.json        Yosys `write_json` straight after `proc`, the
                            netlist the `netlist/initial-value` rule reads
                            (read with yosys-slang, as the netlist engine
                            does)
  <design>.verilator.txt    Verilator `--lint-only -Wall` stderr
  <design>.verilator.sarif  the same run's `--diagnostics-sarif-output`

For each design in test/fixtures/systemverilog/netlist_unreset_control/ it
writes, beside the design:

  <design>.flat.json        Yosys `write_json` after `proc; flatten;
                            opt_expr; opt_clean; opt_dff; opt_clean`, the
                            netlist the `netlist/unreset-control` rule reads

For each design in test/fixtures/systemverilog/netlist_strobe/ (strobe.sv,
fanout.sv, hier.sv, gate.sv, tick.sv, decode.sv) it writes the same `<design>.flat.json`, the netlist the
`netlist/strobe-from-logic` and `netlist/enable-from-logic` rules read.

Each tool runs from the fixture directory with relative file names, so no
path of the machine that recorded them ends up in the files.

It records tool output and nothing else. The expected findings come from the
issue that asked for the rule and from reading the RTL (see the fixture's
PROVENANCE.md), never from this tool's output or from LintCrux's.

Usage:
    tool/capture_netlist_fixtures.py --suite <oss-cad-suite directory> \
        [--verilator <verilator executable>] \
        [--fixture initial-value|unreset-control|strobe]
"""

import argparse
import os
import subprocess
import sys

FIXTURES = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "test", "fixtures", "systemverilog",
)

INITIAL_VALUE = os.path.join(FIXTURES, "netlist_initial_value")
INITIAL_VALUE_DESIGNS = ("plant", "nested")

UNRESET_CONTROL = os.path.join(FIXTURES, "netlist_unreset_control")
UNRESET_CONTROL_DESIGNS = (
    "stall", "t", "t_sync", "t_unmasked", "noreset_ctrl", "sync_clear",
)

STROBE = os.path.join(FIXTURES, "netlist_strobe")
STROBE_DESIGNS = ("strobe", "fanout", "hier", "gate", "tick", "decode")

# The passes the netlist engine runs after `proc` for a rule that reads the
# flattened netlist (NetlistEngine.flattenedPasses).
FLATTENED_PASSES = "flatten; opt_expr; opt_clean; opt_dff; opt_clean"


def record_yosys(yosys, design):
    script = (
        f"read_slang --ignore-assertions {design}.sv; "
        f"hierarchy -check -auto-top; proc; write_json {design}.proc.json"
    )
    subprocess.run([yosys, "-q", "-p", script], cwd=INITIAL_VALUE, check=True)


def record_flattened(yosys, design, fixture_dir):
    script = (
        f"read_slang --ignore-assertions {design}.sv; "
        f"hierarchy -check -auto-top; proc; {FLATTENED_PASSES}; "
        f"write_json {design}.flat.json"
    )
    subprocess.run([yosys, "-q", "-p", script], cwd=fixture_dir, check=True)


def record_verilator(verilator, design):
    sarif = f"{design}.verilator.sarif"
    run = subprocess.run(
        [verilator, "--lint-only", "-Wall", "-Wno-fatal",
         "--diagnostics-sarif-output", sarif, f"{design}.sv"],
        cwd=INITIAL_VALUE, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    # The report banner on stdout carries timings; only the diagnostics on
    # stderr are the record.
    with open(os.path.join(INITIAL_VALUE, f"{design}.verilator.txt"),
              "w") as out:
        out.write(run.stderr)
    # Verilator writes each artifact URI as `file://` plus the absolute path
    # even for a relative argument. The one edit made to a recording: that
    # directory becomes the relative `file:` form Verilator writes for a
    # relative path elsewhere, so the file names no machine.
    path = os.path.join(INITIAL_VALUE, sarif)
    with open(path) as f:
        text = f.read()
    text = text.replace("file://" + os.path.realpath(INITIAL_VALUE) + "/",
                        "file:")
    text = text.replace("file://" + INITIAL_VALUE + "/", "file:")
    with open(path, "w") as f:
        f.write(text)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--suite", required=True,
                        help="OSS CAD Suite directory (its Yosys has "
                             "yosys-slang built in)")
    parser.add_argument("--verilator", default="verilator",
                        help="Verilator executable (default: on PATH)")
    parser.add_argument("--fixture",
                        choices=("initial-value", "unreset-control", "strobe"),
                        help="record one fixture set (default: both)")
    args = parser.parse_args()
    yosys = os.path.join(args.suite, "bin", "yosys")
    if not os.path.isfile(yosys):
        sys.exit(f"no Yosys at {yosys}")
    if args.fixture in (None, "initial-value"):
        for design in INITIAL_VALUE_DESIGNS:
            record_yosys(yosys, design)
            record_verilator(args.verilator, design)
        print(f"recorded {INITIAL_VALUE}")
    if args.fixture in (None, "unreset-control"):
        for design in UNRESET_CONTROL_DESIGNS:
            record_flattened(yosys, design, UNRESET_CONTROL)
        print(f"recorded {UNRESET_CONTROL}")
    if args.fixture in (None, "strobe"):
        for design in STROBE_DESIGNS:
            record_flattened(yosys, design, STROBE)
        print(f"recorded {STROBE}")


if __name__ == "__main__":
    main()
