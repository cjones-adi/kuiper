#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause
#
# GTC live-demo helper for OpenBMC on Kuiper (ADM1600 pilot).
#
# Installs /usr/bin/bmc-demo and the two D-Bus policy copies it swaps between
# for the "before/after" demo point. Changes nothing at boot: the image boots
# with the working policy from 09.openbmc-stack, and the LM75 bmc-assoc drop-in
# staged (not active) by 10.lm75-fan. See README.md for the demo runbook.
#
# Runs AFTER 09.openbmc-stack and 10.lm75-fan ("11" sorts last).
# Runs from the Kuiper root (kuiper-stages.sh: `bash -e ${script}`).
set -e

STAGE_DIR="$(dirname "$0")"
FILES="${STAGE_DIR}/files"
STACK_FILES="${STAGE_DIR}/../09.openbmc-stack/files"

if [ "${CONFIG_RPI_BOOT_FILES}" != y ]; then
	echo "11.bmc-demo: CONFIG_RPI_BOOT_FILES != y, skipping."
	exit 0
fi

echo "11.bmc-demo: installing the bmc-demo helper"

install -Dm755 "${FILES}/bmc-demo" "${BUILD_DIR}/usr/bin/bmc-demo"

# "after" = the exact policy 09.openbmc-stack installs (single source of truth).
install -Dm644 "${STACK_FILES}/openbmc-adm1600-dbus.conf" \
	"${BUILD_DIR}/usr/share/bmc-demo/openbmc-adm1600-dbus.conf.good"
# "before" = the per-destination policy that leaves Redfish Sensors empty.
install -Dm644 "${FILES}/openbmc-adm1600-dbus.conf.broken" \
	"${BUILD_DIR}/usr/share/bmc-demo/openbmc-adm1600-dbus.conf.broken"

# bmc-demo needs python3 (stdlib only) and i2cdetect (06.03 installs i2c-tools).
chroot "${BUILD_DIR}" /bin/bash -e <<'CHROOT'
export DEBIAN_FRONTEND=noninteractive
command -v python3 >/dev/null 2>&1 || {
	apt-get update
	apt-get install -y --no-install-recommends python3
}
CHROOT

echo "11.bmc-demo: done. On the Pi:  sudo bmc-demo preflight"
