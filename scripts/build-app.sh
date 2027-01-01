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
# Build universal (arm64 + x86_64) ThermalCtl.app, sign with Developer ID when available,
# optionally build universal .dmg and .pkg release artifacts (--release), and notarize/staple (--notarize).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_DIR/dist"
APP_BUNDLE="$DIST_DIR/ThermalCtl.app"
VERSION="${VERSION:-1.1.3}"
BUILD_PACKAGES=false
NOTARIZE_MODE="auto"
NOTARY_KEYCHAIN_PROFILE="${NOTARY_KEYCHAIN_PROFILE:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --release|--packages)
      BUILD_PACKAGES=true
      ;;
    --notarize)
      NOTARIZE_MODE="require"
      ;;
    --no-notarize)
      NOTARIZE_MODE="skip"
      ;;
    --notary-profile)
      if [ $# -lt 2 ]; then
        echo "Error: --notary-profile requires a profile name" >&2
        exit 1
      fi
      NOTARY_KEYCHAIN_PROFILE="$2"
      NOTARIZE_MODE="require"
      shift
      ;;
    --notary-profile=*)
      NOTARY_KEYCHAIN_PROFILE="${1#*=}"
      NOTARIZE_MODE="require"
      ;;
    -h|--help)
      cat <<'USAGE'
Usage: ./scripts/build-app.sh [options]

Options:
  --release, --packages        Build universal .dmg, .pkg, and SHA256SUMS.txt
  --notarize                   Require Apple notarization and stapling
  --notary-profile <profile>   Use a notarytool Keychain profile (implies --notarize)
  --no-notarize                Skip notarization even if credentials are set

Notarization credentials (checked in order):
  1. NOTARY_KEYCHAIN_PROFILE (created via: xcrun notarytool store-credentials ...)
  2. NOTARY_KEY_PATH + NOTARY_KEY_ID (+ optional NOTARY_ISSUER_ID)
  3. APPLE_ID + APPLE_APP_SPECIFIC_PASSWORD + APPLE_TEAM_ID
USAGE
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
  shift
done

NOTARY_AUTH_ARGS=()
if [ -n "$NOTARY_KEYCHAIN_PROFILE" ]; then
  NOTARY_AUTH_ARGS=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
elif [ -n "${NOTARY_KEY_PATH:-}" ] && [ -n "${NOTARY_KEY_ID:-}" ]; then
  NOTARY_AUTH_ARGS=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID")
  if [ -n "${NOTARY_ISSUER_ID:-}" ]; then
    NOTARY_AUTH_ARGS+=(--issuer "$NOTARY_ISSUER_ID")
  fi
elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ]; then
  NOTARY_AUTH_ARGS=(--apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$APPLE_TEAM_ID")
fi

DO_NOTARIZE=false
if [ "$NOTARIZE_MODE" = "require" ]; then
  if [ ${#NOTARY_AUTH_ARGS[@]} -eq 0 ]; then
    cat >&2 <<'ERR'
Error: --notarize requested, but no Apple notarization credentials are configured.
Store a Keychain profile once:
  xcrun notarytool store-credentials "ThermalCtlNotary" --apple-id "YOUR_APPLE_ID" --team-id "YOUR_TEAM_ID"
Then re-run with:
  ./scripts/build-app.sh --release --notary-profile "ThermalCtlNotary"
ERR
    exit 1
  fi
  DO_NOTARIZE=true
elif [ "$NOTARIZE_MODE" = "auto" ] && [ ${#NOTARY_AUTH_ARGS[@]} -gt 0 ]; then
  DO_NOTARIZE=true
fi

notarize_file() {
  local target="$1"
  local label="$2"
  echo "==> Submitting ${label} for Apple notarization..."
  local submit_json=""
  if ! submit_json="$(xcrun notarytool submit "$target" ${NOTARY_AUTH_ARGS[@]+"${NOTARY_AUTH_ARGS[@]}"} --wait --output-format json)"; then
    echo "Notarization submission failed for ${label}." >&2
    [ -n "$submit_json" ] && echo "$submit_json" >&2
    exit 1
  fi
  local status submission_id
  status="$(printf '%s' "$submit_json" | plutil -extract status raw - 2>/dev/null || true)"
  submission_id="$(printf '%s' "$submit_json" | plutil -extract id raw - 2>/dev/null || true)"
  echo "  Notarization status for ${label}: ${status:-unknown} (id: ${submission_id:-unknown})"
  if [ "$status" != "Accepted" ]; then
    echo "Error: Apple notarization did not accept ${label}." >&2
    if [ -n "$submission_id" ]; then
      xcrun notarytool log "$submission_id" ${NOTARY_AUTH_ARGS[@]+"${NOTARY_AUTH_ARGS[@]}"} >&2 || true
    else
      echo "$submit_json" >&2
    fi
    exit 1
  fi
}

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "==> Building universal (arm64 + x86_64) release targets for ThermalCtl v${VERSION}..."
(cd "$REPO_DIR" && swift build -c release --arch arm64 --arch x86_64)

BIN_DIR="$(cd "$REPO_DIR" && swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

for bin in ThermalCtlApp thermalctld thermalctl; do
  if [ ! -x "$BIN_DIR/$bin" ]; then
    echo "Missing built binary: $BIN_DIR/$bin" >&2
    exit 1
  fi
  ARCHS="$(lipo -archs "$BIN_DIR/$bin")"
  echo "  $bin archs: $ARCHS"
  for req in x86_64 arm64; do
    if [[ " $ARCHS " != *" $req "* ]]; then
      echo "Error: $bin is missing required architecture $req" >&2
      exit 1
    fi
  done
done

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Helpers"

cp "$BIN_DIR/ThermalCtlApp" "$APP_BUNDLE/Contents/MacOS/ThermalCtlApp"
cp "$BIN_DIR/thermalctld" "$APP_BUNDLE/Contents/Helpers/thermalctld"
cp "$BIN_DIR/thermalctl" "$APP_BUNDLE/Contents/Helpers/thermalctl"
chmod 0755 "$APP_BUNDLE/Contents/MacOS/ThermalCtlApp" \
           "$APP_BUNDLE/Contents/Helpers/thermalctld" \
           "$APP_BUNDLE/Contents/Helpers/thermalctl"

cat <<EOF > "$APP_BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ThermalCtlApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.cook0001.thermalctl</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ThermalCtl</string>
    <key>CFBundleDisplayName</key>
    <string>ThermalCtl</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>5</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

ICONSET_DIR="$WORK_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

func renderIcon(px: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }

    let s = CGFloat(px) / 128.0
    ctx.scaleBy(x: s, y: s)

    let bgRect = CGRect(x: 8, y: 8, width: 112, height: 112)
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 26, cornerHeight: 26, transform: nil)
    ctx.setFillColor(CGColor(red: 0.118, green: 0.137, blue: 0.165, alpha: 1.0))
    ctx.addPath(bgPath)
    ctx.fillPath()

    ctx.setStrokeColor(CGColor(red: 0.184, green: 0.216, blue: 0.259, alpha: 1.0))
    ctx.setLineWidth(4.0)
    ctx.strokeEllipse(in: CGRect(x: 20, y: 20, width: 88, height: 88))

    ctx.setFillColor(CGColor(red: 0.169, green: 0.490, blue: 0.914, alpha: 1.0))
    for i in 0..<4 {
        ctx.saveGState()
        ctx.translateBy(x: 64, y: 64)
        ctx.rotate(by: CGFloat(i) * (.pi / 2.0))
        ctx.translateBy(x: -64, y: -64)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 64, y: 64))
        ctx.addCurve(
            to: CGPoint(x: 56, y: 106),
            control1: CGPoint(x: 62, y: 86),
            control2: CGPoint(x: 50, y: 100)
        )
        ctx.addCurve(
            to: CGPoint(x: 74, y: 76),
            control1: CGPoint(x: 70, y: 108),
            control2: CGPoint(x: 82, y: 96)
        )
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.setFillColor(CGColor(red: 0.118, green: 0.137, blue: 0.165, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(x: 50, y: 50, width: 28, height: 28))
    ctx.setFillColor(CGColor(red: 0.902, green: 0.929, blue: 0.953, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(x: 55, y: 55, width: 18, height: 18))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (px, filename) in sizes {
    if let data = renderIcon(px: px) {
        try? data.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
    }
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

APP_SIGN_ID="${THERMALCTL_SIGN_IDENTITY:-}"
SIGN_ARGS=(--force)
if [ -z "$APP_SIGN_ID" ]; then
  DEV_ID="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk -F'"' '/Developer ID Application:/ {print $2; exit}' )"
  if [ -n "$DEV_ID" ]; then
    APP_SIGN_ID="$DEV_ID"
    SIGN_ARGS+=(--options runtime --timestamp)
  else
    APP_SIGN_ID="-"
  fi
elif [[ "$APP_SIGN_ID" == "Developer ID Application:"* ]]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi

if [ "$DO_NOTARIZE" = true ] && [[ "$APP_SIGN_ID" != "Developer ID Application:"* ]]; then
  echo "Error: Notarization requires a 'Developer ID Application' signing identity (found: $APP_SIGN_ID)." >&2
  exit 1
fi

echo "==> Codesigning ThermalCtl.app and helpers with identity: $APP_SIGN_ID"
codesign "${SIGN_ARGS[@]}" --sign "$APP_SIGN_ID" "$APP_BUNDLE/Contents/Helpers/thermalctld"
codesign "${SIGN_ARGS[@]}" --sign "$APP_SIGN_ID" "$APP_BUNDLE/Contents/Helpers/thermalctl"
codesign "${SIGN_ARGS[@]}" --sign "$APP_SIGN_ID" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [ "$DO_NOTARIZE" = true ]; then
  APP_ZIP="$WORK_DIR/ThermalCtl.app.zip"
  ditto -c -k --keepParent "$APP_BUNDLE" "$APP_ZIP"
  notarize_file "$APP_ZIP" "ThermalCtl.app"
  xcrun stapler staple "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
  spctl -a -vvv -t exec "$APP_BUNDLE"
fi

if [ "$BUILD_PACKAGES" = true ]; then
  DMG_NAME="ThermalCtl-${VERSION}-mac-universal.dmg"
  PKG_NAME="ThermalCtl-${VERSION}-mac-universal.pkg"
  DMG_OUT="$DIST_DIR/$DMG_NAME"
  PKG_OUT="$DIST_DIR/$PKG_NAME"
  STAGE_DIR="$WORK_DIR/stage"

  echo "==> Creating universal DMG: $DMG_NAME"
  mkdir -p "$STAGE_DIR/dmg"
  ditto "$APP_BUNDLE" "$STAGE_DIR/dmg/ThermalCtl.app"
  ln -s /Applications "$STAGE_DIR/dmg/Applications"
  rm -f "$DMG_OUT"
  hdiutil create \
    -volname "ThermalCtl" \
    -srcfolder "$STAGE_DIR/dmg" \
    -ov \
    -format UDZO \
    "$DMG_OUT"

  if [[ "$APP_SIGN_ID" == "Developer ID Application:"* ]]; then
    codesign --force --sign "$APP_SIGN_ID" --timestamp "$DMG_OUT"
    codesign --verify --verbose=2 "$DMG_OUT"
  fi

  if [ "$DO_NOTARIZE" = true ]; then
    notarize_file "$DMG_OUT" "$DMG_NAME"
    xcrun stapler staple "$DMG_OUT"
    xcrun stapler validate "$DMG_OUT"
    spctl -a -vvv -t open --context context:primary-signature "$DMG_OUT"
  fi

  echo "==> Creating universal PKG installer: $PKG_NAME"
  PKG_ROOT="$STAGE_DIR/pkg_root"
  PKG_SCRIPTS="$STAGE_DIR/pkg_scripts"
  mkdir -p \
    "$PKG_ROOT/Applications" \
    "$PKG_ROOT/usr/local/libexec" \
    "$PKG_ROOT/usr/local/bin" \
    "$PKG_ROOT/Library/LaunchDaemons" \
    "$PKG_SCRIPTS"

  ditto "$APP_BUNDLE" "$PKG_ROOT/Applications/ThermalCtl.app"
  install -m 0755 "$APP_BUNDLE/Contents/Helpers/thermalctld" "$PKG_ROOT/usr/local/libexec/thermalctld"
  install -m 0755 "$APP_BUNDLE/Contents/Helpers/thermalctl" "$PKG_ROOT/usr/local/bin/thermalctl"
  install -m 0644 "$SCRIPT_DIR/com.cook0001.thermalctld.plist" "$PKG_ROOT/Library/LaunchDaemons/com.cook0001.thermalctld.plist"

  cat > "$PKG_SCRIPTS/postinstall" <<'EOF'
#!/bin/sh
set -e
install -d -m 0755 -o root -g wheel "/Library/Application Support/ThermalCtl" /var/run/thermalctl
chown root:wheel /usr/local/libexec/thermalctld /usr/local/bin/thermalctl /Library/LaunchDaemons/com.cook0001.thermalctld.plist
chmod 0755 /usr/local/libexec/thermalctld /usr/local/bin/thermalctl
chmod 0644 /Library/LaunchDaemons/com.cook0001.thermalctld.plist
/bin/launchctl bootout system /Library/LaunchDaemons/com.cook0001.thermalctld.plist 2>/dev/null || true
i=0
while /bin/launchctl print system/com.cook0001.thermalctld >/dev/null 2>&1 && [ "$i" -lt 30 ]; do
  sleep 0.2
  i=$((i + 1))
done
/bin/launchctl enable system/com.cook0001.thermalctld 2>/dev/null || true
if ! /bin/launchctl bootstrap system /Library/LaunchDaemons/com.cook0001.thermalctld.plist 2>/dev/null; then
  /bin/launchctl kickstart -k system/com.cook0001.thermalctld
fi
exit 0
EOF
  chmod 0755 "$PKG_SCRIPTS/postinstall"

  COMP_PLIST="$WORK_DIR/components.plist"
  pkgbuild --analyze --root "$PKG_ROOT" "$COMP_PLIST"
  plutil -replace 0.BundleIsRelocatable -bool false "$COMP_PLIST"

  COMP_PKG="$STAGE_DIR/ThermalCtl-component.pkg"
  pkgbuild \
    --root "$PKG_ROOT" \
    --component-plist "$COMP_PLIST" \
    --scripts "$PKG_SCRIPTS" \
    --identifier "com.cook0001.thermalctl.pkg" \
    --version "$VERSION" \
    --install-location "/" \
    "$COMP_PKG"

  INST_SIGN_ID="${THERMALCTL_INSTALLER_SIGN_IDENTITY:-}"
  if [ -z "$INST_SIGN_ID" ]; then
    INST_SIGN_ID="$( (security find-identity -v 2>/dev/null || true) | awk -F'"' '/Developer ID Installer:/ {print $2; exit}' )"
  fi

  if [ "$DO_NOTARIZE" = true ] && [ -z "$INST_SIGN_ID" ]; then
    echo "Error: Notarizing $PKG_NAME requires a 'Developer ID Installer' signing identity." >&2
    exit 1
  fi

  rm -f "$PKG_OUT"
  if [ -n "$INST_SIGN_ID" ]; then
    echo "==> Signing PKG installer with identity: $INST_SIGN_ID"
    productbuild \
      --package "$COMP_PKG" \
      --sign "$INST_SIGN_ID" \
      --timestamp \
      "$PKG_OUT"
    pkgutil --check-signature "$PKG_OUT"
  else
    productbuild --package "$COMP_PKG" "$PKG_OUT"
  fi

  if [ "$DO_NOTARIZE" = true ]; then
    notarize_file "$PKG_OUT" "$PKG_NAME"
    xcrun stapler staple "$PKG_OUT"
    xcrun stapler validate "$PKG_OUT"
    spctl -a -vvv -t install "$PKG_OUT"
  fi

  # Compute checksums after stapling so hashes match the final distributed artifacts.
  (
    cd "$DIST_DIR"
    shasum -a 256 "$DMG_NAME" "$PKG_NAME" > SHA256SUMS.txt
    cat SHA256SUMS.txt
  )
fi

echo "Built:  $APP_BUNDLE"
echo "Daemon: $BIN_DIR/thermalctld"
echo "CLI:    $BIN_DIR/thermalctl"
