#!/usr/bin/env bash
# Copyright 2026 Ferrite Engineering LLC
# SPDX-License-Identifier: Apache-2.0

# Build the checkrtl Yosys plugin (chipsalliance/uhdm2rtlil, Apache-2.0) for
# one Yosys, the way the `checkrtl` engine expects it: with the version guard
# compiled in, so a plugin loaded into another Yosys stops with both version
# lines and exit status 1 instead of crashing.
#
# checkrtl needs neither Surelog, UHDM nor the repository's own Yosys
# submodule, so this runs the two steps of its CMake target by hand: embed the
# black-box models, record the Yosys version line, then compile the plugin's
# sources (the CHECKRTL_SOURCES list of the repository's CMakeLists.txt).
#
# The Yosys must be 0.71 or later (the plugin's README), and the plugin then
# runs only in that same Yosys.
#
# Usage:
#   tool/build_checkrtl_plugin.sh <uhdm2rtlil-checkout> <yosys-bin-dir> <out.so>
#
# <yosys-bin-dir> holds `yosys` and `yosys-config`, e.g. an OSS CAD Suite's
# bin/. CXX picks the compiler (default c++): an OSS CAD Suite's
# `yosys-config --cxx` names the compiler its build used, which is not on
# most machines, so only its flags are taken.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 <uhdm2rtlil-checkout> <yosys-bin-dir> <out.so>" >&2
  exit 2
fi

SRC_ROOT="$(cd "$1" && pwd)"
YOSYS_BIN="$(cd "$2" && pwd)"
OUT="$3"

YOSYS="${YOSYS_BIN}/yosys"
YOSYS_CONFIG="${YOSYS_BIN}/yosys-config"
PLUGIN_DIR="${SRC_ROOT}/src/plugins/checkrtl"
CXX="${CXX:-c++}"

for f in "${YOSYS}" "${YOSYS_CONFIG}" "${PLUGIN_DIR}/checkrtl.cc"; do
  if [[ ! -e "$f" ]]; then
    echo "error: missing $f" >&2
    exit 1
  fi
done

GEN="$(mktemp -d)"
trap 'rm -rf "${GEN}"' EXIT

echo "==> $("${YOSYS}" -V)"

echo "==> embedding the black-box models"
cmake -DSRC="${PLUGIN_DIR}/models" -DOUT="${GEN}/models_builtin.inc" \
  -P "${PLUGIN_DIR}/models_embed.cmake"

echo "==> recording the Yosys version line (version guard)"
cmake -DYOSYS="${YOSYS}" -DOUT="${GEN}/yosys_built_for.inc" \
  -P "${PLUGIN_DIR}/version_guard.cmake"

# The source list, from the CHECKRTL_SOURCES block of CMakeLists.txt.
SOURCES=()
while IFS= read -r source; do
  SOURCES+=("${source}")
done < <(
  sed -n '/^set(CHECKRTL_SOURCES/,/)/p' "${SRC_ROOT}/CMakeLists.txt" |
    grep -o '\${CHECKRTL_DIR}/[A-Za-z0-9_/]*\.cc' |
    sed "s|\${CHECKRTL_DIR}|${PLUGIN_DIR}|"
)
if [[ ${#SOURCES[@]} -eq 0 ]]; then
  echo "error: no CHECKRTL_SOURCES found in ${SRC_ROOT}/CMakeLists.txt" >&2
  exit 1
fi
echo "==> compiling ${#SOURCES[@]} sources with ${CXX}"

# shellcheck disable=SC2046 # yosys-config prints several flags on purpose.
"${CXX}" $("${YOSYS_CONFIG}" --cxxflags) -O2 -Wall -I"${GEN}" -shared \
  -o "${OUT}" "${SOURCES[@]}" $("${YOSYS_CONFIG}" --ldflags --ldlibs)

echo "==> built ${OUT}"
