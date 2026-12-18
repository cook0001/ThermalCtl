# ThermalCtl

Native macOS fan controller and AppleSMC thermal monitor written in Swift. Companion macOS project to [linux-fan-control](https://github.com/cook0001/linux-fan-control), sharing the same normalized curve engine, configuration schema, and Unix-socket IPC protocol.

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

Optional support is welcome via [GitHub Sponsors](https://github.com/sponsors/cook0001) or [Ko-fi](https://ko-fi.com/patchcraft).

## License

BSD-3-Clause
