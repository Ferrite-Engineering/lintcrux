#!/usr/bin/env bash
# Copyright 2026 Ferrite Engineering LLC
# SPDX-License-Identifier: Apache-2.0

# Re-record the checkrtl engine's parser fixtures from a real plugin run.
#
# Each case runs Yosys from test/fixtures/checkrtl/ with relative paths, so
# the recorded `src`, `source_src` and `register_src` locations name the
# fixture files by their base names and nothing of the machine that recorded
# them. The commands are the ones the engine builds: the reader, `hierarchy`,
# `checkrtl_models`, then `checkrtl -rule clocks -all -max-violations 0 -json`.
#
# Usage:
#   tool/record_checkrtl_fixtures.sh <yosys> <checkrtl.so> [<another-yosys>]
#
# With a third argument, a Yosys the plugin was not built for, the script
# also records version_mismatch.stderr: the plugin's version guard refusing
# to run, with both version lines.
#
# Writes <case>.json (the -json document) and <case>.stderr (what Yosys
# printed on stderr under -q) for every case, and cdc_two_flop.yosys-log.txt
# (the Yosys version line and the report from that case's log, where the
# tests read the end-of-report marker; `*.log` is ignored by git). Record with the Yosys the
# plugin was built for; tool/build_checkrtl_plugin.sh builds one.
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "usage: $0 <yosys> <checkrtl.so> [<another-yosys>]" >&2
  exit 2
fi

YOSYS="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
PLUGIN="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
OTHER_YOSYS=""
if [[ $# -eq 3 ]]; then
  OTHER_YOSYS="$(cd "$(dirname "$3")" && pwd)/$(basename "$3")"
fi
cd "$(dirname "$0")/../test/fixtures/checkrtl"

run_case() {
  local name="$1"
  local script="$2"
  echo "==> ${name}"
  "${YOSYS}" -q -m "${PLUGIN}" -l "${name}.log" -p "${script}" \
    2> "${name}.stderr" || echo "    (exit $?)"
}

CHECK='checkrtl_models; checkrtl -rule clocks -all -max-violations 0'

run_case cdc_two_flop \
  "read_verilog cdc_two_flop.v; hierarchy -check -top cdc_two_flop; ${CHECK} -json cdc_two_flop.json"

run_case clocks_mix \
  "read_verilog clocks_mix.v; hierarchy -check -top clocks_mix; ${CHECK} -json clocks_mix.json"

# The opt-in groups and a single rule, as perEngineOptions.checkrtl.rules
# adds them.
run_case clocks_mix_optin \
  "read_verilog clocks_mix.v; hierarchy -check -top clocks_mix; checkrtl_models; checkrtl -rule clocks -rule structure -rule xctrl -all -max-violations 0 -json clocks_mix_optin.json"

printf -- '--single-unit\n--top pkg_cdc\n--ignore-initial\n--ignore-assertions\n"pkg_cdc.sv"\n' > pkg_cdc.f
run_case pkg_cdc_slang \
  "read_slang -f pkg_cdc.f; hierarchy -check -top pkg_cdc; ${CHECK} -json pkg_cdc_slang.json"
rm -f pkg_cdc.f

# Asynchronous resets computed from logic (rstglitch): `computed` from two
# registers, `gated` from one register and a port; then the same with that
# port held by -testmode, as the engine passes a project's held test pins.
printf -- '--single-unit\n--top arst_extra\n--ignore-initial\n--ignore-assertions\n"arst_extra.sv"\n' > arst_extra.f
run_case arst_extra_slang \
  "read_slang -f arst_extra.f; hierarchy -check -top arst_extra; ${CHECK} -json arst_extra_slang.json"
run_case arst_extra_held_slang \
  "read_slang -f arst_extra.f; hierarchy -check -top arst_extra; ${CHECK} -testmode test_mode=0 -json arst_extra_held_slang.json"
rm -f arst_extra.f

run_case ghost_clock_sdc \
  "read_verilog cdc_two_flop.v; hierarchy -check -top cdc_two_flop; ${CHECK} -sdc ghost_clock.sdc -json ghost_clock_sdc.json"

# A source the reader cannot parse: a reader error, exit 1, no report.
run_case syntax_error \
  "read_verilog syntax_error.v; hierarchy -check -top syntax_error; ${CHECK} -json syntax_error.json"

# checkrtl refusing its own arguments: a rule this plugin does not know, as
# an older plugin answers a newer rule, and an option it does not take.
# Exit 1, no report, and nothing wrong with the design.
run_case unknown_rule \
  "read_verilog cdc_two_flop.v; hierarchy -check -top cdc_two_flop; checkrtl_models; checkrtl -rule clocks -rule nosuchrule -all -max-violations 0 -json unknown_rule.json"
run_case unknown_option \
  "read_verilog cdc_two_flop.v; hierarchy -check -top cdc_two_flop; ${CHECK} -nosuchoption x -json unknown_option.json"

# The plugin loaded into another Yosys: its version guard stops the run.
if [[ -n "${OTHER_YOSYS}" ]]; then
  echo "==> version_mismatch"
  "${OTHER_YOSYS}" -q -m "${PLUGIN}" -l version_mismatch.log \
    -p "read_verilog cdc_two_flop.v; hierarchy -check -top cdc_two_flop; ${CHECK} -json version_mismatch.json" \
    2> version_mismatch.stderr || echo "    (exit $?)"
fi

# Logs are only needed for the Yosys version line and the report between its
# two marker lines; keep those of the one the tests read, under a name git
# does not ignore.
{
  grep -m 1 '^ Yosys ' cdc_two_flop.log
  sed -n '/^==== checkrtl report ====/,/^==== end of checkrtl report ====/p' \
    cdc_two_flop.log
} > cdc_two_flop.yosys-log.txt
rm -f ./*.log
