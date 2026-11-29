#!/usr/bin/env bash
# Install and start the root-owned macOS LaunchDaemon for AppleSMC fan control.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "Run this script with sudo: sudo $0" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PLIST_SRC="$SCRIPT_DIR/com.cook0001.thermalctld.plist"
PLIST_DST="/Library/LaunchDaemons/com.cook0001.thermalctld.plist"

BIN_DAEMON=""
BIN_CLI=""

if [ -x "$REPO_DIR/dist/ThermalCtl.app/Contents/Helpers/thermalctld" ]; then
    BIN_DAEMON="$REPO_DIR/dist/ThermalCtl.app/Contents/Helpers/thermalctld"
    BIN_CLI="$REPO_DIR/dist/ThermalCtl.app/Contents/Helpers/thermalctl"
elif [ -x "$REPO_DIR/.build/release/thermalctld" ]; then
    BIN_DAEMON="$REPO_DIR/.build/release/thermalctld"
    BIN_CLI="$REPO_DIR/.build/release/thermalctl"
else
    echo "Release binaries not found. Run ./scripts/build-app.sh first." >&2
    exit 1
fi

install -d -m 0755 -o root -g wheel /usr/local/libexec /usr/local/bin
install -d -m 0755 -o root -g wheel "/Library/Application Support/ThermalCtl"
install -d -m 0755 -o root -g wheel /var/run/thermalctl

install -m 0755 -o root -g wheel "$BIN_DAEMON" /usr/local/libexec/thermalctld
if [ -x "$BIN_CLI" ]; then
    install -m 0755 -o root -g wheel "$BIN_CLI" /usr/local/bin/thermalctl
fi
install -m 0644 -o root -g wheel "$PLIST_SRC" "$PLIST_DST"

launchctl bootout system "$PLIST_DST" 2>/dev/null || true
launchctl bootstrap system "$PLIST_DST"
launchctl kickstart -k system/com.cook0001.thermalctld

sleep 1
if /usr/local/bin/thermalctl status >/dev/null 2>&1; then
    echo "com.cook0001.thermalctld installed and active."
    /usr/local/bin/thermalctl status
else
    echo "LaunchDaemon loaded; check /Library/Logs/thermalctld.log for details." >&2
    exit 1
fi
