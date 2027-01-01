#!/usr/bin/env bash
# SPDX-License-Identifier: CPAL-1.0
# Copyright (c) 2026 Daniel Cook (cook0001), d/b/a PatchCraft. All Rights Reserved.
#
# The contents of this file are subject to the Common Public Attribution License
# Version 1.0 (the "License"); you may not use this file except in compliance
# with the License. You may obtain a copy of the License at
# https://opensource.org/license/CPAL-1.0. The License is based on the Mozilla
# Public License Version 1.1 but Sections 14 and 15 have been added to cover use
# of software over a computer network and provide for limited attribution for
# the Original Developer. In addition, Exhibit A has been modified to be
# consistent with Exhibit B.
#
# Software distributed under the License is distributed on an "AS IS" basis,
# WITHOUT WARRANTY OF ANY KIND, either express or implied. See the License for
# the specific language governing rights and limitations under the License.
#
# The Original Code is ThermalCtl.
# The Initial Developer of the Original Code is Daniel Cook (cook0001).
# Commercial dual-licensing is available at https://patchcraft.dev/licensing/.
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
for _ in $(seq 1 30); do
    if ! launchctl print system/com.cook0001.thermalctld >/dev/null 2>&1; then
        break
    fi
    sleep 0.2
done
launchctl enable system/com.cook0001.thermalctld 2>/dev/null || true
if ! launchctl bootstrap system "$PLIST_DST" 2>/dev/null; then
    launchctl kickstart -k system/com.cook0001.thermalctld
fi

sleep 1
if /usr/local/bin/thermalctl status >/dev/null 2>&1; then
    echo "com.cook0001.thermalctld installed and active."
    /usr/local/bin/thermalctl status
else
    echo "LaunchDaemon loaded; check /Library/Logs/thermalctld.log for details." >&2
    exit 1
fi
