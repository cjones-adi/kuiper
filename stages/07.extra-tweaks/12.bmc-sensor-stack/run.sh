#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause
#
# Select the OpenBMC sensor stack the image boots with:
#
#   BMC_SENSOR_STACK=hwmon  phosphor-hwmon + bmc-assoc (default)
#   BMC_SENSOR_STACK=em     entity-manager + dbus-sensors
#
# Set it in the Kuiper config file. Both stacks are installed by
# 09.openbmc-stack; switch on a running Pi with:
#   sudo bmc-sensor-stack select hwmon|em
#
# Runs LAST ("12" sorts after the device stages 10/11), so it overrides the
# units those stages enabled.
# Runs from the Kuiper root (kuiper-stages.sh: `bash -e ${script}`).
set -e

if [ "${CONFIG_RPI_BOOT_FILES}" != y ]; then
	echo "12.bmc-sensor-stack: CONFIG_RPI_BOOT_FILES != y, skipping."
	exit 0
fi

STACK="${BMC_SENSOR_STACK:-hwmon}"
echo "12.bmc-sensor-stack: selecting '${STACK}'"
chroot "${BUILD_DIR}" /usr/bin/bmc-sensor-stack select "${STACK}" --offline
