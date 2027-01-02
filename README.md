# ThermalCtl

Native macOS fan controller and AppleSMC thermal monitor written in Swift. Companion macOS project to [linux-fan-control](https://github.com/cook0001/linux-fan-control), sharing the same normalized curve engine, configuration schema, and Unix-socket IPC protocol.

Downloads and setup guide: [fancontrol.patchcraft.dev/thermalctl.html](https://fancontrol.patchcraft.dev/thermalctl.html)

## Architecture

- **CSMC (`Sources/CSMC`)**: ABI-verified 80-byte C `IOKit` bridge for `AppleSMC`. Supports Intel (`fpe2`, `sp78`, `{fds`, `FS! ` bitmask / `F{i}Md`) and Apple Silicon (`flt `, `F{i}Md`) key formats.
- **ThermalCtlCore (`Sources/ThermalCtlCore`)**: Normalized `0–100%` curve engine with time-window spike smoothing, hysteresis deadband with peak reset, rate-limited step-down, emergency temperature override, atomic `0644` config persistence, and Unix-socket IPC.
- **thermalctld (`Sources/thermalctld`)**: Root `launchd` daemon (`com.cook0001.thermalctld`) that owns all SMC fan writes, authenticates mutating IPC requests via `getpeereid` (`root`, `admin`, or `wheel`), and restores hardware firmware control on exit.
- **thermalctl (`Sources/thermalctl`)**: Command-line interface for querying sensors, probing SMC keys, switching profiles, locking manual speeds, or restoring firmware control.
- **ThermalCtlApp (`Sources/ThermalCtlApp`)**: Native SwiftUI application (Dashboard, Curve Editor, Telemetry, Tuning, Sensors) and live `MenuBarExtra`.

## Requirements and Hardware Notes

- macOS 13 (Ventura) or later and Xcode / Swift toolchain to build from source.
- Live-verified for Intel AppleSMC reads on MacPro6,1 (dual GPU diodes, CPU PECI, `FS! ` manual control bitmask).
- Apple Silicon (`flt `, `F{i}Md`) codecs are implemented and unit-tested; writing fan keys on physical Apple Silicon hardware should be verified on the target Mac model.

## Build and Run

Build the release `.app` bundle, daemon, and CLI:

```bash
./scripts/build-app.sh
```

Launch the desktop app and menu bar indicator (runs in read-only AppleSMC mode until the daemon is installed):

```bash
open dist/ThermalCtl.app
```

Probe live AppleSMC fans and temperature sensors directly from the terminal:

```bash
./.build/release/thermalctl probe-smc
```

## Installing the LaunchDaemon

Writing AppleSMC fan keys on macOS requires root privileges. Stop any other fan controller (such as Macs Fan Control or TG Pro) before enabling `thermalctld`:

```bash
sudo ./scripts/install-daemon.sh
```

CLI commands once installed:

```bash
thermalctl status
thermalctl set-profile balanced
thermalctl set-percent 50
thermalctl auto
```

Uninstall the daemon and restore hardware firmware fan control:

```bash
sudo ./scripts/uninstall-daemon.sh
```

## Testing

```bash
swift test
```

## Support

Development is funded through [GitHub Sponsors](https://github.com/sponsors/cook0001) and [Ko-fi](https://ko-fi.com/patchcraft).

## License

ThermalCtl is dual-licensed:

- **Open Source (CPAL-1.0):** Licensed under the [Common Public Attribution License Version 1.0 (CPAL-1.0)](LICENSE). Distributions and External Deployments (including network services) of Covered Code or Modifications must make corresponding Source Code available under CPAL-1.0, preserve Exhibit A notices, and display Exhibit B attribution (`Powered by ThermalCtl (PatchCraft)`, `Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.`, `https://github.com/cook0001/ThermalCtl`).
- **Commercial License:** Closed-source forks, white-labeling, OEM bundling, and attribution waivers are available under a Commercial License from Daniel Cook (d/b/a PatchCraft). See [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md) and [patchcraft.dev/licensing/](https://patchcraft.dev/licensing/).

See [NOTICE](NOTICE) (including 17 U.S.C. § 1202 Copyright Management Information notice), [TRADEMARKS.md](TRADEMARKS.md), and [DISCLAIMER.md](DISCLAIMER.md) for trademark boundaries and domain-specific safety/operational disclaimers.
