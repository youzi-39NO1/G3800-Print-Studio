#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="G3800 Print Studio"
APP_BUNDLE="$PROJECT_DIR/${APP_NAME}.app"
EXECUTABLE_NAME="G3800PrintStudio"

cd "$PROJECT_DIR"

echo "==> [1/5] Running automated self-test (G3800SelfTest)..."
swift run G3800SelfTest

echo "==> [2/5] Building Universal Binary (arm64 + x86_64) release..."
swift build -c release --triple arm64-apple-macosx13.0 --product "$EXECUTABLE_NAME"
ARM_BIN="$(swift build -c release --triple arm64-apple-macosx13.0 --show-bin-path)/${EXECUTABLE_NAME}"

swift build -c release --triple x86_64-apple-macosx13.0 --product "$EXECUTABLE_NAME"
X64_BIN="$(swift build -c release --triple x86_64-apple-macosx13.0 --show-bin-path)/${EXECUTABLE_NAME}"

mkdir -p "$PROJECT_DIR/.build/universal"
BIN_PATH="$PROJECT_DIR/.build/universal/${EXECUTABLE_NAME}"
lipo -create "$ARM_BIN" "$X64_BIN" -output "$BIN_PATH"
chmod +x "$BIN_PATH"
echo "    Architectures: $(lipo -info "$BIN_PATH")"

echo "==> [3/5] Generating crisp macOS app icon (.icns)..."
ICONSET_DIR="$PROJECT_DIR/.build/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" << 'SWIFT_ICON'
import Foundation
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func drawIcon(px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(px)
    let rect = NSRect(x: 0, y: 0, width: s, height: s)
    let pad = s * 0.08
    let bgRect = rect.insetBy(dx: pad, dy: pad)
    let path = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.20, yRadius: s * 0.20)
    let grad = NSGradient(starting: NSColor(calibratedRed: 0.10, green: 0.42, blue: 0.92, alpha: 1.0),
                          ending: NSColor(calibratedRed: 0.06, green: 0.20, blue: 0.56, alpha: 1.0))!
    grad.draw(in: path, angle: -90)

    let body = NSBezierPath(roundedRect: NSRect(x: s*0.20, y: s*0.28, width: s*0.60, height: s*0.32), xRadius: s*0.06, yRadius: s*0.06)
    NSColor.white.withAlphaComponent(0.95).setFill()
    body.fill()

    let topPaper = NSBezierPath(roundedRect: NSRect(x: s*0.30, y: s*0.56, width: s*0.40, height: s*0.24), xRadius: s*0.025, yRadius: s*0.025)
    NSColor(calibratedWhite: 0.96, alpha: 1.0).setFill()
    topPaper.fill()

    let botPaper = NSBezierPath(roundedRect: NSRect(x: s*0.30, y: s*0.16, width: s*0.40, height: s*0.22), xRadius: s*0.025, yRadius: s*0.025)
    NSColor.white.setFill()
    botPaper.fill()

    let photo = NSBezierPath(roundedRect: NSRect(x: s*0.34, y: s*0.19, width: s*0.32, height: s*0.13), xRadius: s*0.015, yRadius: s*0.015)
    let photoGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.98, green: 0.46, blue: 0.24, alpha: 1.0),
        NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.18, alpha: 1.0),
        NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.62, alpha: 1.0)
    ])!
    photoGrad.draw(in: photo, angle: 0)

    let dots: [(CGFloat, NSColor)] = [
        (0.62, NSColor.systemCyan),
        (0.67, NSColor.systemPink),
        (0.72, NSColor.systemYellow)
    ]
    for (xFrac, col) in dots {
        let r = s * 0.022
        let oval = NSBezierPath(ovalIn: NSRect(x: s*xFrac - r, y: s*0.46 - r, width: 2*r, height: 2*r))
        col.setFill()
        oval.fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for px in sizes {
    let data = drawIcon(px: px)
    if px <= 512 {
        try data.write(to: outDir.appendingPathComponent("icon_\(px)x\(px).png"))
    }
    if px >= 32 {
        let half = px / 2
        try data.write(to: outDir.appendingPathComponent("icon_\(half)x\(half)@2x.png"))
    }
}
SWIFT_ICON

ICNS_PATH="$PROJECT_DIR/.build/AppIcon.icns"
iconutil -c icns "$ICONSET_DIR" -o "$ICNS_PATH"

echo "==> [4/5] Assembling '${APP_BUNDLE}'..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE_NAME"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>G3800 Print Studio</string>
    <key>CFBundleExecutable</key>
    <string>G3800PrintStudio</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.youzi-39no1.g3800printstudio</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>G3800 Print Studio</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>pdf</string>
            </array>
            <key>CFBundleTypeMIMETypes</key>
            <array>
                <string>application/pdf</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>PDF Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> [5/5] Ad-hoc codesigning & verifying Universal .app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> DONE! Built Universal App: $APP_BUNDLE"
