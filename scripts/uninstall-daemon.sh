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
