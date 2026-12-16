# 07.extra-tweaks/04.openbmc: OpenBMC D-Bus → Redfish stack

With `CONFIG_OPENBMC=y`, this stage installs the upstream
[OpenBMC](https://github.com/openbmc) daemons on Kuiper. Linux hwmon devices
(voltage, current, power, temperature, fan) are then exposed over the Redfish
REST API and in the OpenBMC web UI, the same way an OpenBMC-based BMC exposes
them.

It is not a Yocto OpenBMC image: the daemons run on the Kuiper (Debian)
rootfs. Only `arm64` is supported.

## What gets installed

| Component | Role |
|---|---|
| bmcweb | Redfish server and web UI host (HTTPS, port 443) |
| phosphor-objmgr | ObjectMapper: indexes D-Bus objects for bmcweb |
| phosphor-hwmon | `hwmon` sensor stack: hwmon sysfs → D-Bus sensors |
| bmc-assoc | `hwmon` sensor stack: chassis inventory + sensor associations, from `/etc/bmc-assoc/*.conf` |
| entity-manager | `em` sensor stack: board descriptions (JSON) → inventory + device configuration |
| dbus-sensors (psusensor, hwmontempsensor) | `em` sensor stack: hwmon sysfs → D-Bus sensors |
| webui-vue | OpenBMC web UI |
| bmc-usermgr | Minimal `xyz.openbmc_project.User.Manager` so bmcweb can resolve login roles |
| bmc-sensor-stack | Selects the sensor stack |

Both sensor stacks are installed; one is enabled. `CONFIG_OPENBMC_SENSOR_STACK`
sets the one the image boots with. Both read the same kernel hwmon sysfs files,
so **every device needs a Linux kernel hwmon driver** and a device-tree entry.
No device is configured by this stage.

## 1. Build the inputs

The stage installs two prebuilt inputs from `kuiper-volume/openbmc/`:

| Input | Built by | Notes |
|---|---|---|
| `openbmc-stack-arm64.tar.zst` | `tools/openbmc/build-openbmc-arm64.sh` | Required. Runs in an arm64 Debian Trixie container; several hours under qemu on an x86 host |
| `webui/` | `tools/openbmc/build-webui.sh` | Optional. Without it, Redfish works but there is no web UI. Needs Node.js ≥ 18 |

From the Kuiper root:

```bash
docker run --rm -it -v "$PWD":/work -w /work --platform linux/arm64 debian:trixie \
    bash -c 'RUN_TARBALL=1 bash tools/openbmc/build-openbmc-arm64.sh'
bash tools/openbmc/build-webui.sh
```

All upstream sources are pinned to fixed commits in those scripts.

`build-openbmc-arm64.sh` builds bmcweb with authentication on. With
`BMCWEB_DISABLE_AUTH=y`, Redfish is served without a login; use that for
development only.

## 2. Enable it

In `config`:

```bash
TARGET_ARCHITECTURE=arm64
CONFIG_OPENBMC=y
CONFIG_OPENBMC_SENSOR_STACK=hwmon   # or em
```

Then build the image as usual.

## 3. Log in

- **Web UI:** `https://<board-ip>`; accept the self-signed certificate.
- **Redfish:** `https://<board-ip>/redfish/v1`, with HTTP basic auth or a session.

Users must be in the `redfish` group. The stage adds the default `analog` user,
so `analog`/`analog` works out of the box. Add others with
`sudo usermod -aG redfish <user>`.

## 4. Add a device

The kernel driver and device-tree overlay come first, so that the device shows up
under `/sys/class/hwmon/hwmon*/name`. The examples use an ADM1278 at I2C bus 1,
address `0x10` (hwmon name `adm1278`, mainline `adm1275` driver).

Add the files below on the running system, or at image build time from an
`EXTRA_SCRIPT`.

### `hwmon` stack (phosphor-hwmon + bmc-assoc)

1. phosphor-hwmon config, `/usr/share/obmc-hwmon/adm1278.conf`. `LABEL_<channel>`
   names the D-Bus sensor for each hwmon channel:

   ```
   LABEL_in1=adm1278_Vin
   LABEL_curr1=adm1278_Iout
   LABEL_power1=adm1278_Pin
   ```

2. Chassis and associations, `/etc/bmc-assoc/adm1278.conf`. The `SENSOR`
   leaves must match the labels; the channel type sets the folder (`in` →
   `voltage`, `curr` → `current`, `power` → `power`, `temp` → `temperature`,
   `fan` → `fan_tach`):

   ```
   CHASSIS=adm1278
   SENSOR=voltage/adm1278_Vin
   SENSOR=current/adm1278_Iout
   SENSOR=power/adm1278_Pin
   ```

3. Start it:

   ```bash
   sudo systemctl enable --now obmc-hwmon-dev@adm1278.service
   sudo systemctl restart bmc-assoc
   ```

`obmc-hwmon-dev@<name>` finds the hwmon device by name and installs the config
at the device-tree path phosphor-hwmon expects, which is only known on the
running system.

### `em` stack (entity-manager + dbus-sensors)

Add a board description, `/usr/share/entity-manager/configurations/adm1278.json`,
then `sudo systemctl restart xyz.openbmc_project.EntityManager`:

```json
{
    "Exposes": [
        {
            "Address": "0x10",
            "Bus": 1,
            "Labels": ["vin", "iout1", "pin"],
            "Name": "adm1278",
            "Type": "ADM1278"
        }
    ],
    "Name": "adm1278",
    "Probe": "TRUE",
    "Type": "Board"
}
```

`Type` must be a device that dbus-sensors' psusensor knows
(`sensorTypes` in `src/psu/PSUSensorMain.cpp`). A device that isn't listed
needs a one-line addition there, sent upstream to dbus-sensors.

### Check it

```bash
curl -sk -u analog:analog https://<board-ip>/redfish/v1/Chassis/adm1278/Sensors
```

## 5. Switch sensor stacks

```bash
sudo bmc-sensor-stack status
sudo bmc-sensor-stack select em      # or hwmon
```

No rebuild or reboot is needed. Keep both sets of device files if you want the
same device to work on either stack.

## Troubleshooting

| Symptom | Check |
|---|---|
| `Sensors` collection is empty | `busctl tree xyz.openbmc_project.ObjectMapper`; the device's hwmon config or JSON; for `hwmon`, that the `SENSOR` lines match the labels |
| Each sensor GET returns `InternalError` | Two services own the same sensor paths. Use `bmc-sensor-stack` to switch stacks rather than starting units by hand |
| Login returns 401 | The user isn't in the `redfish` group |
| Login returns 500 | `systemctl status bmc-usermgr` |

## Debian-specific notes

- `files/openbmc.conf` opens the system bus for method calls. Debian denies them
  by default, and phosphor-objmgr's discovery (`Introspect` on every bus name)
  needs them. The file explains the details.
- `patches/dbus-sensors/` holds build fixes for Debian Trixie (libgpiod v2).
- entity-manager is pinned to the last commit that builds with GCC 14 (Trixie);
  later commits use C++23 `<flat_map>` (GCC 15).
