# 11.bmc-demo — GTC live-demo helper (OpenBMC on Kuiper, ADM1600 pilot)

Runbook for the demo *"Driver to Redfish in Minutes: Live ADI Telemetry on
OpenBMC"*. This stage installs one tool, `/usr/bin/bmc-demo`, plus the two D-Bus
policy copies it swaps between. **It changes nothing at boot:** the image comes
up with the working policy from `09.openbmc-stack` and with the LM75 `bmc-assoc`
drop-in staged but not active (`10.lm75-fan`).

| Demo point (paper) | Command |
|---|---|
| 1. Live telemetry (Redfish + web UI) | `bmc-demo watch adm1600` + browser |
| 2. Before/after D-Bus policy fix | `sudo bmc-demo dbus-break` → `sudo bmc-demo dbus-fix` |
| 3. Zero-rebuild device add | `sudo bmc-demo add-lm75` |
| 4. Accuracy vs reference meter | `bmc-demo accuracy <V> <A> [<W>]` |

## Hardware

- RPi4 running the Kuiper image built with stages 06.03, 06.04, 09, 10, 11.
- **ADM1600 on I2C1 at 0x48**, FW ≥ 0.3.0, **with input power and a real load**.
  With no current flowing, Iin and Pin read 0 and the demo has nothing to show.
- **LM75 on I2C1 at 0x49** (A0 strapped high). 0x48 is the ADM1600's address.
  The PWM fan (GPIO18 + tach GPIO23) is optional for this demo.
- Reference DMM(s) on the ADM1600 input voltage and the load current.
- Laptop on the same network for the web UI (`https://<pi-ip>`, login `analog`/`analog`).

## Before the session

```bash
sudo bmc-demo reset        # known-good: working policy, LM75 drop-in removed
sudo bmc-demo preflight    # every line must be OK -> "READY"
```

If the ADM1600 readings are 0, run `bmc-demo diag-adm1600`. It prints the raw
sysfs values plus `lock_state`, `loop_enable` and `duty_cycle`. When the stack is
healthy, a zero means a bench problem (no power, no load, device locked or loop
off), not a software one.

## Running the demo

**1. Live telemetry.** In a terminal, run `bmc-demo watch adm1600`. In the
browser, open Hardware status → Sensors. Change the load and both views follow.
The plain `curl` from the paper also works:
`curl -k https://localhost/redfish/v1/Chassis/adm1600/Sensors`.

**2. Before/after.**
```bash
sudo bmc-demo dbus-break   # per-destination policy -> "Chassis adm1600: 0 sensor(s)"
sudo bmc-demo dbus-fix     # blanket method_call    -> 3 sensors back within seconds
```
Talking point: the mapper's Introspect walk addresses each peer by its unique
name (`:1.x`), which a `send_destination_prefix` rule never matches. Only a
blanket `send_type="method_call"` restores discovery. Both commands reload dbus
and restart the ObjectMapper and bmc-assoc. The restart is needed because a
policy change doesn't un-index what a running mapper already found.

**3. Zero-rebuild device add.**
```bash
cat /usr/share/lm75-fan/bmc-assoc-lm75-demo.conf   # show the ~5-line text file
sudo bmc-demo add-lm75                            # cp + systemctl restart bmc-assoc
```
This prints the elapsed time until Chassis `lm75-demo` shows up in Redfish. The
LM75's phosphor-hwmon poller was already running from boot. The drop-in only adds
the chassis and its associations, which is exactly the step the paper describes.

**4. Accuracy.** Read the DMMs, then:
```bash
bmc-demo accuracy 12.003 2.0015          # P defaults to V*I
bmc-demo accuracy 12.003 2.0015 24.02 -n 20
```
The tool averages N Redfish samples, prints the % error per quantity, and checks
it against the paper's figures (V ±0.17 %, I ±0.60 %, P ±0.88 %).

**After the session:** `sudo bmc-demo reset`.

## Notes

- If the demo is cut short, `sudo bmc-demo dbus-fix` (or `reset`) restores the
  working policy. A reboot does **not**: the swap overwrites
  `/usr/share/dbus-1/system.d/openbmc-adm1600.conf` in place.
- `BMC_DEMO_URL=https://<pi-ip> bmc-demo sensors` runs the read-only commands
  from another machine with python3.
- The "good" policy is copied from `../09.openbmc-stack/files/` at build time, so
  it can't drift from what the image ships.
