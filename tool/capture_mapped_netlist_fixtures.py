#!/usr/bin/env python3
# Copyright 2026 Ferrite Engineering LLC
# SPDX-License-Identifier: Apache-2.0
"""Records what Yosys writes for the mapped-netlist rule fixtures.

For each design in test/fixtures/systemverilog/netlist_mapped/ it writes,
beside the design, the netlists the netlist engine reads for the
`netlist/iob-flop` and `netlist/sync-in-srl` rules, with the commands the
engine runs (`NetlistEngine.yosysPlan`):

  <design>.flat.json     after `proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean`
  <design>.mapped.json   after `synth_xilinx -flatten` on top of that
                         (iob_srl, srl_mixed and srl_port only)
  iob_srl.slang.mux.json   the same read with yosys-slang, flattened with
                         `opt_dff; opt_clean` only, so the enable stays a
                         `$mux` in front of a plain flop
  iob_srl.slang.flat.json  the flattened netlist again, read with
                         yosys-slang (with --slang-yosys only)

The designs are read with the built-in `read_verilog -sv`, the reader the
engine uses when the Yosys has no yosys-slang. `io_prims` and `fd_prims`
instantiate vendor primitives they do not define, so they are elaborated
without
`hierarchy -check`, as the engine does while `netlist/iob-flop` is on. The
yosys-slang recording keeps an enable as a `$mux` in front of a plain flop
where the built-in reader's netlist has a `$dffe`.

Yosys runs from the fixture directory with relative file names, so no path
of the recording machine ends up in a design's `src` attributes.

It records tool output and nothing else. The expected findings come from
lintcrux#63's table and from reading the RTL (see the fixture's
PROVENANCE.md), never from this tool's output or from LintCrux's.

Usage:
    tool/capture_mapped_netlist_fixtures.py --yosys <yosys executable> \
        [--slang-yosys <a Yosys with yosys-slang built in>] \
        [--design <name> ...]
"""

import argparse
import os
import subprocess
import sys

FIXTURE = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "test", "fixtures", "systemverilog", "netlist_mapped",
)

# design -> (records the mapped netlist, elaborates with hierarchy -check)
DESIGNS = {
    "iob_srl": (True, True),
    "srl_mixed": (True, True),
    "srl_port": (True, True),
    "io_prims": (False, False),
    "fd_prims": (False, False),
}


def record(yosys, design, mapped, check):
    hierarchy = "hierarchy -check" if check else "hierarchy"
    commands = [
        f"read_verilog -sv {design}.sv",
        f"{hierarchy} -top {design}",
        "proc",
        "flatten",
        "opt_expr",
        "opt_clean",
        "opt_dff",
        "opt_clean",
        f"write_json {design}.flat.json",
    ]
    if mapped:
        # Only the top module: synth_xilinx loads the whole Xilinx cell
        # library as black boxes, 14 MB of JSON the rule never reads (the
        # netlist reader keeps the top module and skips the rest).
        commands += [
            f"synth_xilinx -flatten -top {design}",
            f"select {design}",
            f"write_json -selected {design}.mapped.json",
        ]
    subprocess.run([yosys, "-q", "-p", "; ".join(commands)], cwd=FIXTURE,
                   check=True)


def record_slang(yosys):
    commands = [
        "read_slang --ignore-assertions iob_srl.sv",
        "hierarchy -check -top iob_srl",
        "proc",
        "flatten",
        "opt_expr",
        "opt_clean",
        "opt_dff",
        "opt_clean",
        "write_json iob_srl.slang.flat.json",
    ]
    subprocess.run([yosys, "-q", "-p", "; ".join(commands)], cwd=FIXTURE,
                   check=True)
    # The engine's passes fold yosys-slang's enable mux into the flop. This
    # recording stops before `opt_expr`, so the mux stays: the input the
    # rule's see-through of enables is proved on.
    commands = [
        "read_slang --ignore-assertions iob_srl.sv",
        "hierarchy -check -top iob_srl",
        "proc",
        "flatten",
        "opt_dff",
        "opt_clean",
        "write_json iob_srl.slang.mux.json",
    ]
    subprocess.run([yosys, "-q", "-p", "; ".join(commands)], cwd=FIXTURE,
                   check=True)


def version_of(yosys):
    if not os.path.isfile(yosys):
        sys.exit(f"no Yosys at {yosys}")
    return subprocess.run([yosys, "-V"], text=True, stdout=subprocess.PIPE,
                          check=True).stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--yosys", required=True, help="Yosys executable")
    parser.add_argument("--slang-yosys",
                        help="a Yosys with yosys-slang, for the slang "
                             "recording")
    parser.add_argument("--design", action="append", choices=sorted(DESIGNS),
                        help="record only this design (repeatable); every "
                             "design when left out")
    args = parser.parse_args()
    version = version_of(args.yosys)
    for design in args.design or DESIGNS:
        mapped, check = DESIGNS[design]
        record(args.yosys, design, mapped, check)
        print(f"recorded {design} in {FIXTURE} with {version}")
    if args.slang_yosys:
        slang_version = version_of(args.slang_yosys)
        record_slang(args.slang_yosys)
        print(f"recorded iob_srl.slang.flat.json with {slang_version}")


if __name__ == "__main__":
    main()
