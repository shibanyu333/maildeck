#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MailDeck"
APP_BUNDLE="${ROOT_DIR}/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RESOURCES_DIR="${CONTENTS}/Resources"

cd "$ROOT_DIR"

echo "==> Building ${APP_NAME} (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "ERROR: binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cat > "${CONTENTS}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>MailDeck 邮箱</string>
    <key>CFBundleExecutable</key>
    <string>MailDeck</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.shibanyu.maildeck</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MailDeck</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

ICONSET="${ROOT_DIR}/.build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

swift - "$ICONSET" <<'SWIFT'
import AppKit
import Foundation

let iconsetPath = CommandLine.arguments[1]
let sizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, size) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size),
        pixelsHigh: Int(size),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: size * 0.06, y: size * 0.06, width: size * 0.88, height: size * 0.88)
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: size * 0.22, yRadius: size * 0.22)
    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.14, green: 0.36, blue: 0.86, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.22, green: 0.52, blue: 0.96, alpha: 1.0)
    )!
    grad.draw(in: bgPath, angle: 90)

    // Envelope body
    let envW = size * 0.56
    let envH = size * 0.38
    let envX = (size - envW) / 2
    let envY = (size - envH) / 2 - size * 0.01
    let envRect = NSRect(x: envX, y: envY, width: envW, height: envH)
    let envPath = NSBezierPath(roundedRect: envRect, xRadius: size * 0.05, yRadius: size * 0.05)
    NSColor.white.withAlphaComponent(0.96).setFill()
    envPath.fill()

    // Flap stroke
    let flap = NSBezierPath()
    flap.move(to: NSPoint(x: envX + size * 0.03, y: envY + envH - size * 0.03))
    flap.line(to: NSPoint(x: size / 2, y: envY + envH * 0.44))
    flap.line(to: NSPoint(x: envX + envW - size * 0.03, y: envY + envH - size * 0.03))
    flap.lineWidth = max(1.2, size * 0.04)
    flap.lineCapStyle = .round
    flap.lineJoinStyle = .round
    NSColor(calibratedRed: 0.14, green: 0.36, blue: 0.86, alpha: 1.0).setStroke()
    flap.stroke()

    NSGraphicsContext.restoreGraphicsState()

    let data = rep.representation(using: .png, properties: [:])!
    let url = URL(fileURLWithPath: iconsetPath).appendingPathComponent(name)
    try! data.write(to: url)
}
SWIFT

iconutil -c icns "$ICONSET" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "$ICONSET"

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "==> Done: ${APP_BUNDLE}"
