#!/usr/bin/env bash
# Build release macOS binaries and assemble dist/ThermalCtl.app.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_DIR/dist"
APP_BUNDLE="$DIST_DIR/ThermalCtl.app"

echo "Building ThermalCtl release targets..."
(cd "$REPO_DIR" && swift build -c release)

BIN_DIR="$(cd "$REPO_DIR" && swift build -c release --show-bin-path)"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Helpers"

cp "$BIN_DIR/ThermalCtlApp" "$APP_BUNDLE/Contents/MacOS/ThermalCtlApp"
cp "$BIN_DIR/thermalctld" "$APP_BUNDLE/Contents/Helpers/thermalctld"
cp "$BIN_DIR/thermalctl" "$APP_BUNDLE/Contents/Helpers/thermalctl"
chmod 0755 "$APP_BUNDLE/Contents/MacOS/ThermalCtlApp" \
           "$APP_BUNDLE/Contents/Helpers/thermalctld" \
           "$APP_BUNDLE/Contents/Helpers/thermalctl"

cat <<'EOF' > "$APP_BUNDLE/Contents/Info.plist"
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
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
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
rm -rf "$(dirname "$ICONSET_DIR")"

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Built:  $APP_BUNDLE"
echo "Daemon: $BIN_DIR/thermalctld"
echo "CLI:    $BIN_DIR/thermalctl"
