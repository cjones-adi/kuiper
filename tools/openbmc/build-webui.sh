#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause
#
# Copyright (c) 2026 Analog Devices, Inc.
#
# Build the OpenBMC webui-vue web UI at a pinned commit and place it where
# stage 07.extra-tweaks/04.openbmc picks it up (kuiper-volume/openbmc/webui).
# The output is static JS/CSS, so it can be built on any host architecture.
# Needs git and Node.js 18 (npm).
#
# Run from the Kuiper root:  bash tools/openbmc/build-webui.sh
set -euo pipefail

WEBUI_REV="${WEBUI_REV:-5c139d53429a8309418a19f226d0c3d4c0c6b8be}"
SRCDIR="${SRCDIR:-$(mktemp -d)}"
OUT="${OUT:-kuiper-volume/openbmc/webui}"

git -C "$SRCDIR" init -q webui-vue
git -C "$SRCDIR/webui-vue" fetch -q --depth 1 https://github.com/openbmc/webui-vue "$WEBUI_REV"
git -C "$SRCDIR/webui-vue" checkout -q FETCH_HEAD

(cd "$SRCDIR/webui-vue" && npm ci && npm run build)

rm -rf "$OUT"
mkdir -p "$OUT"
cp -a "$SRCDIR/webui-vue/dist/." "$OUT/"
echo "webui-vue ${WEBUI_REV} -> ${OUT}"
