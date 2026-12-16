#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# Copyright (c) 2026 Analog Devices, Inc.
#
# Build the minimal OpenBMC D-Bus -> Redfish stack from source for arm64 Debian
# Trixie, pinned to commits taken from the meta-phosphor recipes. Produces a
# relocatable tarball that stage 07.extra-tweaks/04.openbmc extracts into the
# rootfs.
#
# WHERE THIS RUNS: an arm64 Debian Trixie container, from the Kuiper root:
#   docker run --rm -it -v "$PWD":/work -w /work \
#     --platform linux/arm64 debian:trixie \
#     bash -c 'RUN_TARBALL=1 bash tools/openbmc/build-openbmc-arm64.sh'
# On an x86 host this runs under qemu and takes several hours.
#
# OUTPUT: $STAGE (DESTDIR) with /usr/... artifacts, tarred to
#         kuiper-volume/openbmc/openbmc-stack-arm64.tar.zst (when RUN_TARBALL=1).
#
# Iterate one component at a time with: COMPONENTS="stdplus sdbusplus" ...
#
# BMCWEB_DISABLE_AUTH=y builds bmcweb with -Dinsecure-disable-auth=enabled:
# Redfish is then served without any login. Development use only.
set -euo pipefail

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------
PREFIX="${PREFIX:-/usr}"
STAGE="${STAGE:-/opt/obmc-stage}"          # DESTDIR for the final tarball
SRCDIR="${SRCDIR:-/usr/local/src/obmc}"
JOBS="${JOBS:-$(nproc)}"
OUT_TARBALL="${OUT_TARBALL:-/work/kuiper-volume/openbmc/openbmc-stack-arm64.tar.zst}"
RUN_TARBALL="${RUN_TARBALL:-0}"

# Pinned upstream commits (OpenBMC master snapshot, from meta-phosphor recipes)
FUNCTION2_REV="a354bd093d2b6e50c9325dbce84d20b4e77aabc6"
STDEXEC_REV="250f35737790392d666fd157e0af9be16d0c789f"
STDPLUS_REV="38af2d8b75cf158f61934bb010673185bfca6117"
SDEVENTPLUS_REV="c3fb820143af91bcaf8da9745c631c12cecf3353"
GPIOPLUS_REV="f8dfbb82b6f6cbdc1cd53490dd0ad96b74ab653c"
SDBUSPLUS_REV="663b7b73184a8687c5c9add63cb58e06d3073f01"
PDI_REV="3d500d70755659e8a107c901201f874bfea4d4ba"          # phosphor-dbus-interfaces
LOGGING_REV="feeb108287a095108283f3978dfa608502d55494"      # phosphor-logging
OBJMGR_REV="4a46c7116ce701191e7ed4f7903c4467b448e4c0"       # phosphor-objmgr
HWMON_REV="dd7b388e4bee2e76f2a3aa9a3bc4ba27add0b090"        # phosphor-hwmon
BMCWEB_REV="b84653e71c342f965da5a631b8d2a4766a1606a7"
# Alternative sensor stack (BMC_SENSOR_STACK=em): entity-manager + dbus-sensors
EM_REV="e3043b2accc7386e191c9f886b120fe6409bba28"           # entity-manager (2025-06-27; last before std::flat_map, which needs GCC 15 — Trixie has 14)
DSENSORS_REV="76e0dd56c340cf11344e038979f88f59b71bff46"     # dbus-sensors
VALIJSON_REV="8b320f25676030ba13fb90c1bf06133df2628086"     # valijson v1.0.5 (meta-oe), header-only

# Which components to build (space-separated); default = all, in order.
COMPONENTS="${COMPONENTS:-apt function2 stdexec stdplus sdeventplus gpioplus sdbusplus pdi logging objmgr hwmon bmcweb assoc usermgr valijson em dsensors}"

# Generic config-driven association shim source (compiled by the 'assoc'
# component). Device-agnostic: reads /etc/bmc-assoc/*.conf at runtime, so a new
# device needs a drop-in .conf, not a recompile. Lives in the Kuiper stage dir
# (mounted at /work in the build container).
STAGE_FILES="${STAGE_FILES:-/work/stages/07.extra-tweaks/04.openbmc}"
SHIM_SRC="${SHIM_SRC:-$STAGE_FILES/files/bmc-assoc.cpp}"
BMCWEB_DISABLE_AUTH="${BMCWEB_DISABLE_AUTH:-n}"

GH="https://github.com"
log() { echo -e "\n\033[1;35m=== $* ===\033[0m"; }

# clone_pin <url> <rev> <dirname>
clone_pin() {
	local url="$1" rev="$2" dir="$3"
	mkdir -p "$SRCDIR"; cd "$SRCDIR"
	if [ ! -d "$dir/.git" ]; then
		git init -q "$dir"
		git -C "$dir" remote add origin "$url"
	fi
	git -C "$dir" fetch -q --depth 1 origin "$rev" || git -C "$dir" fetch -q origin
	git -C "$dir" checkout -q "$rev"
	# init any submodules (function2 etc. are gitsm)
	git -C "$dir" submodule update -q --init --recursive --depth 1 || true
	cd "$dir"
}

# meson_install <srcdir> [meson opts...]
meson_install() {
	local dir="$1"; shift
	cd "$SRCDIR/$dir"
	rm -rf builddir
	meson setup builddir --prefix="$PREFIX" --buildtype=minsize \
		--wrap-mode=default "$@"
	meson compile -C builddir -j "$JOBS"
	DESTDIR="$STAGE" meson install -C builddir --no-rebuild
	# Also install into the live prefix so later components can find headers/libs
	meson install -C builddir --no-rebuild
	ldconfig || true
}

want() { case " $COMPONENTS " in *" $1 "*) return 0;; *) return 1;; esac; }

# ---------------------------------------------------------------------------
# 0. Build + codegen dependencies from Debian
# ---------------------------------------------------------------------------
if want apt; then
	log "apt: build dependencies"
	export DEBIAN_FRONTEND=noninteractive
	apt-get update
	apt-get install -y --no-install-recommends \
		build-essential g++ gcc pkg-config git ca-certificates \
		meson ninja-build cmake \
		python3 python3-pip python3-setuptools python3-wheel \
		python3-yaml python3-mako python3-jsonschema python3-inflection \
		libsystemd-dev systemd systemd-dev libssl-dev libpam0g-dev zlib1g-dev \
		libnghttp2-dev libtinyxml2-dev nlohmann-json3-dev libdbus-1-dev \
		libboost-all-dev libfmt-dev liburing-dev libcli11-dev \
		libgtest-dev libgmock-dev libcereal-dev zstd \
		libxml2-dev libgpiod-dev libi2c-dev
	# inflection sometimes missing from apt on Trixie; ensure via pip
	python3 -c 'import inflection' 2>/dev/null || \
		pip3 install --break-system-packages inflection
fi

mkdir -p "$STAGE" "$SRCDIR"

# ---------------------------------------------------------------------------
# 1. Header-only leaves
# ---------------------------------------------------------------------------
if want function2; then
	log "function2 (header-only) — build-time only, headers -> live prefix"
	clone_pin "$GH/Naios/function2" "$FUNCTION2_REV" function2
	# function2 is CMake/header-only (no meson.build). Just place the header
	# where consuming meson projects find it. Not needed at runtime.
	install -Dm644 "$SRCDIR/function2/include/function2/function2.hpp" \
		"$PREFIX/include/function2/function2.hpp"
fi

if want stdexec; then
	log "stdexec (NVIDIA, header-only) — build-time only, headers -> live prefix"
	clone_pin "$GH/NVIDIA/stdexec" "$STDEXEC_REV" stdexec
	# Running stdexec's cmake pulls rapids-cmake/CPM via FetchContent (slow,
	# network-bound) purely to stage headers. Copy the include/ tree directly.
	# Header-only: needed only to BUILD sdbusplus/bmcweb, never at runtime.
	cp -a "$SRCDIR/stdexec/include/." "$PREFIX/include/"
fi

# ---------------------------------------------------------------------------
# 2. OpenBMC utility libs
# ---------------------------------------------------------------------------
want stdplus     && { log "stdplus";     clone_pin "$GH/openbmc/stdplus"     "$STDPLUS_REV" stdplus;         meson_install stdplus     -Dexamples=false -Dtests=disabled -Dgtest=disabled; }
want sdeventplus && { log "sdeventplus"; clone_pin "$GH/openbmc/sdeventplus" "$SDEVENTPLUS_REV" sdeventplus; meson_install sdeventplus -Dexamples=false -Dtests=disabled; }
want gpioplus    && { log "gpioplus";    clone_pin "$GH/openbmc/gpioplus"    "$GPIOPLUS_REV" gpioplus;       meson_install gpioplus    -Dexamples=false -Dtests=disabled; }

# ---------------------------------------------------------------------------
# 3. sdbusplus (+ sdbus++ codegen tool) -> gates pdi/logging
# ---------------------------------------------------------------------------
if want sdbusplus; then
	log "sdbusplus (lib + sdbus++ codegen)"
	clone_pin "$GH/openbmc/sdbusplus" "$SDBUSPLUS_REV" sdbusplus
	# codegen tool onto PATH (PEP668 -> break-system-packages)
	pip3 install --break-system-packages "$SRCDIR/sdbusplus/tools"
	meson_install sdbusplus -Dexamples=disabled -Dtests=disabled
fi

# ---------------------------------------------------------------------------
# 4. phosphor-dbus-interfaces (needs sdbus++), then phosphor-logging
# ---------------------------------------------------------------------------
want pdi     && { log "phosphor-dbus-interfaces"; clone_pin "$GH/openbmc/phosphor-dbus-interfaces" "$PDI_REV" phosphor-dbus-interfaces; meson_install phosphor-dbus-interfaces; }
want logging && { log "phosphor-logging";         clone_pin "$GH/openbmc/phosphor-logging"         "$LOGGING_REV" phosphor-logging;   meson_install phosphor-logging -Dtests=disabled; }

# ---------------------------------------------------------------------------
# 5. Daemons
# ---------------------------------------------------------------------------
want objmgr && { log "phosphor-objmgr (ObjectMapper)"; clone_pin "$GH/openbmc/phosphor-objmgr" "$OBJMGR_REV" phosphor-objmgr; meson_install phosphor-objmgr -Dtests=disabled; }
want hwmon  && { log "phosphor-hwmon";                 clone_pin "$GH/openbmc/phosphor-hwmon"  "$HWMON_REV" phosphor-hwmon;   meson_install phosphor-hwmon  -Dtests=disabled; }
if want bmcweb; then
	log "bmcweb (Redfish/web server)"
	clone_pin "$GH/openbmc/bmcweb" "$BMCWEB_REV" bmcweb
	# The boost-1.89 wrap bmcweb pulls trips gcc-14's -Werror=type-limits inside
	# boost's own process sources (cmd.cpp/env.cpp). bmcweb builds with
	# warnings-as-errors and meson propagates that into the wrap. Demote errors
	# for the whole build via env flags (meson appends CFLAGS/CXXFLAGS captured at
	# setup to every compile, subprojects included).
	# Redfish requires a login (PAM 'webserver' + bmc-usermgr) unless
	# BMCWEB_DISABLE_AUTH=y. TLS stays on either way (bmcweb self-signs on
	# first boot).
	noauth=disabled
	[ "$BMCWEB_DISABLE_AUTH" = y ] && noauth=enabled
	CFLAGS="${CFLAGS:-} -Wno-error" CXXFLAGS="${CXXFLAGS:-} -Wno-error" \
		meson_install bmcweb -Dtests=disabled -Dbmcweb-logging=enabled \
			-Dinsecure-disable-auth=$noauth
fi

# ---------------------------------------------------------------------------
# 5a. Alternative sensor stack: entity-manager + dbus-sensors
#     (selected at runtime by bmc-sensor-stack; phosphor-hwmon + bmc-assoc is
#      the other option). Only the hwmon-based sensor daemons are built
#      (psusensor for PMBus parts, hwmontempsensor).
# ---------------------------------------------------------------------------
DSENSORS_PATCHES="${DSENSORS_PATCHES:-$STAGE_FILES/patches/dbus-sensors}"

if want valijson; then
	log "valijson (header-only) — build-time only, for entity-manager"
	clone_pin "$GH/tristanpenman/valijson" "$VALIJSON_REV" valijson
	cp -a "$SRCDIR/valijson/include/." "$PREFIX/include/"
fi

if want em; then
	log "entity-manager (JSON hardware description -> inventory + Configuration)"
	clone_pin "$GH/openbmc/entity-manager" "$EM_REV" entity-manager
	# FRU EEPROM and GPIO presence detection are board-specific and off;
	# schema validation needs python jsonschema at build time and isn't
	# needed to run.
	meson_install entity-manager -Dtests=disabled -Dfru-device=false \
		-Dgpio-presence=false -Ddevicetree-vpd=false -Dvalidate-json=false
	# Ship no upstream board configs (they describe other vendors' boards);
	# devices are added as JSON drop-ins, so probing stays deterministic.
	rm -rf "$STAGE/usr/share/entity-manager/configurations"
fi

if want dsensors; then
	log "dbus-sensors (psusensor + hwmontempsensor)"
	clone_pin "$GH/openbmc/dbus-sensors" "$DSENSORS_REV" dbus-sensors
	# Local build fixes for Debian Trixie (see each patch).
	# Reset first so a re-run re-applies cleanly.
	git -C "$SRCDIR/dbus-sensors" reset -q --hard "$DSENSORS_REV"
	for p in "$DSENSORS_PATCHES"/*.patch; do
		[ -e "$p" ] || continue
		log "  apply $(basename "$p")"
		git -C "$SRCDIR/dbus-sensors" apply "$p"
	done
	off=""
	for o in adc intel-cpu exit-air fan intrusion ipmb mctp mcu nvme \
		nvidia-gpu external leakdetector smbpbi cable-monitor; do
		off="$off -D$o=disabled"
	done
	# shellcheck disable=SC2086
	CFLAGS="${CFLAGS:-} -Wno-error" CXXFLAGS="${CXXFLAGS:-} -Wno-error" \
		meson_install dbus-sensors -Dtests=disabled -Dpsu=enabled \
			-Dhwmon-temp=enabled $off
fi

# ---------------------------------------------------------------------------
# 5b. Inventory + association shim (so bmcweb sees phosphor-hwmon sensors)
# ---------------------------------------------------------------------------
if want assoc; then
	log "bmc-assoc (generic config-driven inventory + association shim)"
	[ -r "$SHIM_SRC" ] || { echo "ERROR: shim source not found: $SHIM_SRC" >&2; exit 1; }
	g++ -std=c++23 -O2 "$SHIM_SRC" -o /tmp/bmc-assoc \
		$(pkg-config --cflags --libs sdbusplus)
	install -Dm755 /tmp/bmc-assoc "$STAGE/usr/bin/bmc-assoc"
	install -Dm755 /tmp/bmc-assoc "$PREFIX/bin/bmc-assoc"
fi

# ---------------------------------------------------------------------------
# 5c. Minimal User.Manager provider (so bmcweb can complete web UI login)
# ---------------------------------------------------------------------------
if want usermgr; then
	log "bmc-usermgr (User.Manager provider for bmcweb login)"
	USERMGR_SRC="${USERMGR_SRC:-$STAGE_FILES/files/bmc-usermgr.cpp}"
	[ -r "$USERMGR_SRC" ] || { echo "ERROR: usermgr source not found: $USERMGR_SRC" >&2; exit 1; }
	g++ -std=c++23 -O2 "$USERMGR_SRC" -o /tmp/bmc-usermgr \
		$(pkg-config --cflags --libs sdbusplus)
	install -Dm755 /tmp/bmc-usermgr "$STAGE/usr/bin/bmc-usermgr"
	install -Dm755 /tmp/bmc-usermgr "$PREFIX/bin/bmc-usermgr"
fi

# ---------------------------------------------------------------------------
# 6. Package the staged tree
# ---------------------------------------------------------------------------
if [ "$RUN_TARBALL" = 1 ]; then
	log "tarball -> $OUT_TARBALL"
	# Drop build-only artifacts so the runtime tree stays lean.
	rm -rf "$STAGE/usr/include" "$STAGE/usr/share/pkgconfig" 2>/dev/null || true
	rm -rf "$STAGE"/usr/lib/*/pkgconfig "$STAGE"/usr/lib/*/cmake 2>/dev/null || true
	find "$STAGE" -name '*.a' -delete 2>/dev/null || true
	# Strip ELF binaries/libs (ignore scripts/failures).
	find "$STAGE" -type f \( -name '*.so' -o -name '*.so.*' \) \
		-exec strip --strip-unneeded {} + 2>/dev/null || true
	for b in mapperx phosphor-hwmon-readd bmcweb bmc-assoc bmc-usermgr \
		mapper phosphor-log-manager entity-manager psusensor hwmontempsensor; do
		strip --strip-unneeded "$(find "$STAGE" -type f -name "$b" | head -1)" 2>/dev/null || true
	done
	mkdir -p "$(dirname "$OUT_TARBALL")"
	tar -C "$STAGE" -c . | zstd -19 -T0 -o "$OUT_TARBALL"
	echo "Wrote $(du -sh "$OUT_TARBALL" | cut -f1) : $OUT_TARBALL"
fi

log "DONE. Built: $COMPONENTS"
echo "Staged artifacts under: $STAGE"
