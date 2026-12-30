#!/usr/bin/env bash
# Copyright 2026 Ferrite Engineering LLC
# SPDX-License-Identifier: Apache-2.0

# Build the headless `lintcrux` CI binary.
#
# The build itself is crux-shared/tool/build-cli.sh, the suite's one CLI
# build: `dart build cli` (its header says why not `dart compile exe`: a
# package in the resolution declares a native build hook, `objective_c`,
# pulled in by `path_provider_foundation`, a Flutter plugin the desktop app
# needs and the CLI never touches), then the binary run with --version and
# --help. It emits `<out>/bundle/bin/lintcrux` plus a `lib/` directory of
# native assets; the executable does not load any of them for this
# entrypoint, so `bundle/bin/lintcrux` ships standalone.
#
# Usage:
#   tool/build_cli.sh [output-dir]        # default: build/cli
#
# The resulting single-file binary is at:
#   <output-dir>/bundle/bin/lintcrux
set -euo pipefail

cd "$(dirname "$0")/.."

crux-shared/tool/build-cli.sh . bin/lintcrux.dart "${1:-build/cli}"
