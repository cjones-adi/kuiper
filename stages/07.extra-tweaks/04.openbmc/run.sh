#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause
#
# kuiper2.0 - Embedded Linux for Analog Devices Products
#
# Copyright (c) 2026 Analog Devices, Inc.
#
# Install the OpenBMC D-Bus -> Redfish stack (bmcweb, phosphor-objmgr,
# phosphor-hwmon, entity-manager, dbus-sensors, webui-vue) so Linux hwmon
# devices show up over Redfish and in the OpenBMC web UI.
#
# The arm64 stack is prebuilt (an emulated build takes hours) by
# tools/openbmc/build-openbmc-arm64.sh into kuiper-volume/openbmc. See README.md.
#
# No device is configured here. Devices are added as drop-in files, either at
# image build time (EXTRA_SCRIPT) or on the running system; see README.md.

STAGE_DIR="${BASH_SOURCE%/run.sh}"
FILES="${STAGE_DIR}/files"
TARBALL="/kuiper-volume/openbmc/openbmc-stack-arm64.tar.zst"
WEBUI_DIST="/kuiper-volume/openbmc/webui"

if [ "${CONFIG_OPENBMC}" != y ]; then
	echo "OpenBMC won't be installed because CONFIG_OPENBMC is set to 'n'."
	exit 0
fi

if [ "${TARGET_ARCHITECTURE}" != arm64 ]; then
	echo "ERROR: CONFIG_OPENBMC=y requires TARGET_ARCHITECTURE=arm64." >&2
	exit 1
fi

case "${CONFIG_OPENBMC_SENSOR_STACK}" in
hwmon | em) ;;
*)
	echo "ERROR: CONFIG_OPENBMC_SENSOR_STACK must be 'hwmon' or 'em'." >&2
	exit 1
	;;
esac

if [ ! -f "${TARBALL}" ]; then
	echo "ERROR: ${TARBALL} not found." >&2
	echo "       Build it first with tools/openbmc/build-openbmc-arm64.sh (see ${STAGE_DIR}/README.md)." >&2
	exit 1
fi

# Runtime libraries the stack links against
install_packages "${STAGE_DIR}"

# Prebuilt stack: binaries, systemd units, D-Bus service files
zstd -dc "${TARBALL}" | tar -C "${BUILD_DIR}" -xf -

for bin in /usr/bin/bmcweb /usr/bin/bmc-assoc /usr/bin/bmc-usermgr \
	/usr/libexec/entity-manager/entity-manager /usr/libexec/dbus-sensors/psusensor; do
	if [ ! -x "${BUILD_DIR}${bin}" ]; then
		echo "ERROR: ${bin} missing from ${TARBALL}; rebuild it with all components." >&2
		exit 1
	fi
done

# webui-vue static web UI, served by bmcweb from /usr/share/www
if [ -f "${WEBUI_DIST}/index.html" ]; then
	install -d "${BUILD_DIR}/usr/share/www"
	cp -a "${WEBUI_DIST}/." "${BUILD_DIR}/usr/share/www/"
else
	echo "WARNING: ${WEBUI_DIST}/index.html not found; the web UI is not installed (Redfish still works)." >&2
fi

# Inventory + association service (phosphor-hwmon stack): publishes one chassis
# per /etc/bmc-assoc/*.conf and links it to that device's sensors
install -Dm644 "${FILES}/bmc-assoc.service" "${BUILD_DIR}/usr/lib/systemd/system/bmc-assoc.service"
install -d "${BUILD_DIR}/etc/bmc-assoc"

# phosphor-hwmon instance per device: obmc-hwmon-dev@<hwmon-name>.service
# installs /usr/share/obmc-hwmon/<hwmon-name>.conf at the device-tree-derived
# path phosphor-hwmon expects, then starts the poller
install -Dm755 "${FILES}/obmc-hwmon-dev-setup.sh" "${BUILD_DIR}/usr/bin/obmc-hwmon-dev-setup.sh"
install -Dm644 "${FILES}/obmc-hwmon-dev@.service" "${BUILD_DIR}/usr/lib/systemd/system/obmc-hwmon-dev@.service"
install -d "${BUILD_DIR}/usr/share/obmc-hwmon"

# entity-manager reads board descriptions from here; none ship by default
install -d "${BUILD_DIR}/usr/share/entity-manager/configurations"

# Web UI login: bmcweb authenticates with PAM service 'webserver' (members of
# the 'redfish' group), then asks xyz.openbmc_project.User.Manager for the role
install -Dm644 "${FILES}/webserver.pam" "${BUILD_DIR}/etc/pam.d/webserver"
install -Dm644 "${FILES}/bmc-usermgr.service" "${BUILD_DIR}/usr/lib/systemd/system/bmc-usermgr.service"
chroot "${BUILD_DIR}" /bin/bash -e <<EOF
groupadd -f redfish
usermod -aG redfish analog
EOF

# Debian's system bus denies what OpenBMC daemons need (see the file)
install -Dm644 "${FILES}/openbmc.conf" "${BUILD_DIR}/usr/share/dbus-1/system.d/openbmc.conf"

# Sensor stack selector
install -Dm755 "${FILES}/bmc-sensor-stack" "${BUILD_DIR}/usr/bin/bmc-sensor-stack"

# bmcweb.service sets WorkingDirectory=/home/root
install -d "${BUILD_DIR}/home/root"

chroot "${BUILD_DIR}" ldconfig

# Enable bmcweb.service as well as the socket so bmcweb runs from boot
chroot "${BUILD_DIR}" systemctl enable \
	xyz.openbmc_project.ObjectMapper.service \
	bmc-usermgr.service \
	bmcweb.service \
	bmcweb.socket

chroot "${BUILD_DIR}" /usr/bin/bmc-sensor-stack select "${CONFIG_OPENBMC_SENSOR_STACK}" --offline
