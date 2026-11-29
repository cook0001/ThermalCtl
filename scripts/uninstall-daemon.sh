#!/usr/bin/env bash
# Stop and remove the macOS LaunchDaemon, restoring AppleSMC hardware firmware control.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "Run this script with sudo: sudo $0" >&2
    exit 1
fi

PLIST_DST="/Library/LaunchDaemons/com.cook0001.thermalctld.plist"

if [ -x /usr/local/bin/thermalctl ]; then
    /usr/local/bin/thermalctl auto >/dev/null 2>&1 || true
fi

launchctl bootout system "$PLIST_DST" 2>/dev/null || true
rm -f "$PLIST_DST" /usr/local/libexec/thermalctld /usr/local/bin/thermalctl
rm -rf /var/run/thermalctl

echo "com.cook0001.thermalctld removed and firmware fan control restored."
