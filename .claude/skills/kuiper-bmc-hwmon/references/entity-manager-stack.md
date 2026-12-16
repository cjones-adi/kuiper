# Alternative sensor stack: entity-manager + dbus-sensors on Kuiper

This is the second way to turn a hwmon device into Redfish sensors. Newer
OpenBMC platforms (and many customer BMCs) use it instead of phosphor-hwmon +
an association shim. It was verified on an RPi4 + ADM1600 (FW 0.3.3) on
2026-12-16. In the Kuiper `bmc-components` tree it is uncommitted as of that
date.

## How it differs from the phosphor-hwmon path

| | phosphor-hwmon + bmc-assoc | entity-manager + dbus-sensors |
|---|---|---|
| Per-device config | `/etc/default/obmc/hwmon/<OF path>.conf` + `/etc/bmc-assoc/*.conf` | one board JSON in `/usr/share/entity-manager/configurations/` |
| Chassis + associations | bmc-assoc shim | entity-manager inventory; psusensor publishes the associations itself |
| Per-type code | none | the device type must be in psusensor's `sensorTypes` map (`src/psu/PSUSensorMain.cpp`) |
| Sensor names | `LABEL_*` in the hwmon conf | psusensor label map; override with `<label>_Name` in the JSON `Exposes` record |

Keep the chassis name and sensor names identical across the two stacks, using
`Name` and `<label>_Name`. Then the Redfish URLs, demo tooling and runbooks work
unchanged.

## Selecting one stack (never run both)

Install both and enable exactly one. Use a build-time variable (exported from
`kuiper-stages.sh`, since pi-gen passes only exported vars to stages) plus a
runtime selector script. Don't use `config.txt`, which belongs to the bootloader.

**Trap: phosphor-hwmon's udev rule.** `/lib/udev/rules.d/70-hwmon.rules` →
`start_hwmon.sh` starts `xyz.openbmc_project.Hwmon@<OF path>` at every boot for
any hwmon device that has a non-empty `.conf` under `/etc/default/obmc/hwmon/`.
That happens even when every phosphor-hwmon unit is disabled.

The symptom: two services own the same `/xyz/openbmc_project/sensors/...` path
(check with mapper `GetObject`). The Redfish collection still lists the
sensors, but each sensor GET returns `Base.InternalError`, logged at
`sensors.hpp getSensorFromDbus`.

The fix: when selecting entity-manager, rename (park) the confs, and restore
them when switching back.

## Building on Debian Trixie (GCC 14, libgpiod v2)

- **entity-manager:** since `0a4bb2a` (2025-07-25) it includes `<flat_map>`,
  which needs GCC 15's libstdc++. Pin to `e3043b2` (2025-06-27) or earlier. The
  build options are the same (`-Dfru-device=false -Dgpio-presence=false
  -Ddevicetree-vpd=false -Dvalidate-json=false`). Before any bump, run
  `git grep '<flat_map>' <rev>`.
- **dbus-sensors:** `src/meson.build` always builds `gpiointerface_a`, which
  uses the libgpiod **v1** C++ API, so it fails against Trixie's v2. Only
  adc/intrusion/leakdetector/fan link it. When those are disabled, add
  `build_by_default: false` to that `static_library` (a one-line local patch).
- **Runtime deps:** psusensor and hwmontempsensor need **`liburing2`**. Check
  with `ldd ... | grep "not found"` *on the target*, not with a filtered `ldd`
  in the build container.
- Build only `-Dpsu=enabled -Dhwmon-temp=enabled` and disable the other sensor
  daemons. Prune entity-manager's upstream configurations, so that only your
  board JSON probes.

## Validation

```bash
sudo bmc-sensor-stack select em && sudo reboot
# after boot:
busctl tree --list xyz.openbmc_project.PSUSensor | grep sensors/
sudo busctl call xyz.openbmc_project.ObjectMapper /xyz/openbmc_project/object_mapper \
  xyz.openbmc_project.ObjectMapper GetObject sas /xyz/openbmc_project/sensors/voltage/<name> 0
#   -> exactly ONE owner (xyz.openbmc_project.PSUSensor)
curl -sk -u analog:analog https://localhost/redfish/v1/Chassis/<chassis>/Sensors/voltage_<name>
```

You can ignore these psusensor log lines at startup: "error getting inventory
item subtree ... ResourceNotFound" (no CPU inventory), "error getting
SpecialMode status" (no SpecialMode service), and "'<x>' not found in sensor
whitelist" (it skips SoC hwmon devices).
