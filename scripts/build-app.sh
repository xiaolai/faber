#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
INSTALL_DIR="${1:-${HOME}/Applications}"
APP_NAME="Faber.app"
APP_BUNDLE="${INSTALL_DIR}/${APP_NAME}"

echo "==> Building FaberApp (release)..."
cd "${REPO_ROOT}"
swift build -c release --product FaberApp

BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE="${BIN_DIR}/FaberApp"
if [[ ! -x "${EXECUTABLE}" ]]; then
    echo "ERROR: Release binary not found at ${EXECUTABLE}" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/faber-bundle.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

ICON_BUNDLE="${TMP_DIR}/AppIcon.icon"
ASSETS_DIR="${ICON_BUNDLE}/Assets"
COMPILED_DIR="${TMP_DIR}/compiled"
mkdir -p "${ASSETS_DIR}" "${COMPILED_DIR}"

echo "==> Generating macOS 26/27 AppIcon.icon bundle..."
/usr/bin/swift - "${ASSETS_DIR}" "${TMP_DIR}" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let assetsDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let tmpDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create PNG destination: \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to finalize PNG: \(url.path)")
    }
}

// 1. Full-bleed opaque 1024x1024 luminous ceramic/editorial plate (zero perimeter bezel rim).
let size = 1024
let bgCtx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
)!
let bounds = CGRect(x: 0, y: 0, width: size, height: size)
let bgColors = [
    CGColor(colorSpace: colorSpace, components: [0.972, 0.968, 0.949, 1.0])!,
    CGColor(colorSpace: colorSpace, components: [0.894, 0.914, 0.949, 1.0])!,
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    bgCtx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
let bgImage = bgCtx.makeImage()!
try writePNG(bgImage, to: assetsDir.appendingPathComponent("bg_plate.png"))

// 2. Centered geometric prism emblem on transparent 1024x1024 canvas.
let fgCtx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
)!
fgCtx.clear(bounds)
let s = CGFloat(size)
let center = CGPoint(x: s * 0.5, y: s * 0.5)
let outerRadius = s * 0.44
let hexPath = CGMutablePath()
for i in 0..<6 {
    let angle = CGFloat(i) * (.pi / 3.0) + (.pi / 2.0)
    let pt = CGPoint(x: center.x + cos(angle) * outerRadius, y: center.y + sin(angle) * outerRadius)
    if i == 0 { hexPath.move(to: pt) } else { hexPath.addLine(to: pt) }
}
hexPath.closeSubpath()

fgCtx.saveGState()
fgCtx.addPath(hexPath)
fgCtx.clip()
let bodyColors = [
    CGColor(colorSpace: colorSpace, components: [0.16, 0.24, 0.44, 1.0])!,
    CGColor(colorSpace: colorSpace, components: [0.09, 0.13, 0.26, 1.0])!,
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: bodyColors, locations: [0.0, 1.0]) {
    fgCtx.drawLinearGradient(grad, start: CGPoint(x: center.x, y: center.y + outerRadius), end: CGPoint(x: center.x, y: center.y - outerRadius), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
fgCtx.restoreGState()

let pTop = CGPoint(x: center.x, y: center.y + outerRadius * 0.78)
let pLeft = CGPoint(x: center.x - outerRadius * 0.68, y: center.y + outerRadius * 0.18)
let pCenter = CGPoint(x: center.x, y: center.y - outerRadius * 0.06)
let pRight = CGPoint(x: center.x + outerRadius * 0.68, y: center.y + outerRadius * 0.18)
let pBottom = CGPoint(x: center.x, y: center.y - outerRadius * 0.78)

let topFacet = CGMutablePath()
topFacet.move(to: pTop); topFacet.addLine(to: pRight); topFacet.addLine(to: pCenter); topFacet.addLine(to: pLeft); topFacet.closeSubpath()
fgCtx.saveGState()
fgCtx.addPath(topFacet)
fgCtx.clip()
let goldColors = [
    CGColor(colorSpace: colorSpace, components: [0.99, 0.85, 0.48, 0.96])!,
    CGColor(colorSpace: colorSpace, components: [0.94, 0.64, 0.26, 0.92])!,
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: goldColors, locations: [0.0, 1.0]) {
    fgCtx.drawLinearGradient(grad, start: pTop, end: pCenter, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
fgCtx.restoreGState()

let leftFacet = CGMutablePath()
leftFacet.move(to: pLeft); leftFacet.addLine(to: pCenter); leftFacet.addLine(to: pBottom); leftFacet.addLine(to: CGPoint(x: center.x - outerRadius * 0.68, y: center.y - outerRadius * 0.32)); leftFacet.closeSubpath()
fgCtx.addPath(leftFacet)
fgCtx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.22, 0.76, 0.68, 0.92])!)
fgCtx.fillPath()

let rightFacet = CGMutablePath()
rightFacet.move(to: pRight); rightFacet.addLine(to: CGPoint(x: center.x + outerRadius * 0.68, y: center.y - outerRadius * 0.32)); rightFacet.addLine(to: pBottom); rightFacet.addLine(to: pCenter); rightFacet.closeSubpath()
fgCtx.addPath(rightFacet)
fgCtx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.89, 0.94, 1.0, 0.88])!)
fgCtx.fillPath()

let fgImage = fgCtx.makeImage()!
try writePNG(fgImage, to: assetsDir.appendingPathComponent("fg_emblem.png"))

// 3. Also render calibrated 824x824 squircle composite for legacy AppIcon.icns fallback.
let fullCtx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
)!
fullCtx.draw(bgImage, in: bounds)
let fgDraw = s * 0.74
let fgOrigin = (s - fgDraw) * 0.5
fullCtx.draw(fgImage, in: CGRect(x: fgOrigin, y: fgOrigin, width: fgDraw, height: fgDraw))
let flattened = fullCtx.makeImage()!

let dockCtx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
)!
dockCtx.clear(bounds)
let sqRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let sqPath = CGMutablePath()
let a = sqRect.width * 0.5, b = sqRect.height * 0.5, cx = sqRect.midX, cy = sqRect.midY
let exp: CGFloat = 2.0 / 4.8
for i in 0..<128 {
    let t = (CGFloat(i) / 128.0) * (.pi * 2.0)
    let x = cx + a * (cos(t) >= 0 ? 1 : -1) * pow(abs(cos(t)), exp)
    let y = cy + b * (sin(t) >= 0 ? 1 : -1) * pow(abs(sin(t)), exp)
    if i == 0 { sqPath.move(to: CGPoint(x: x, y: y)) } else { sqPath.addLine(to: CGPoint(x: x, y: y)) }
}
sqPath.closeSubpath()

dockCtx.saveGState()
dockCtx.setShadow(offset: CGSize(width: 0, height: -14), blur: 22, color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.3])!)
dockCtx.addPath(sqPath)
dockCtx.setFillColor(CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])!)
dockCtx.fillPath()
dockCtx.restoreGState()

dockCtx.saveGState()
dockCtx.addPath(sqPath)
dockCtx.clip()
dockCtx.draw(flattened, in: sqRect)
dockCtx.restoreGState()

let dockImage = dockCtx.makeImage()!
try writePNG(dockImage, to: tmpDir.appendingPathComponent("dock_1024.png"))
SWIFT

cat > "${ICON_BUNDLE}/icon.json" <<'JSON'
{
  "fill": {
    "solid": "srgb:0.96078,0.95686,0.93333,1.00000"
  },
  "groups": [
    {
      "layers": [
        {
          "glass": true,
          "image-name": "fg_emblem.png",
          "name": "Emblem",
          "position": {
            "scale": 0.74,
            "translation-in-points": [0, 0]
          }
        }
      ],
      "name": "Foreground",
      "shadow": {
        "kind": "neutral",
        "opacity": 0.3
      },
      "specular": true,
      "translucency": {
        "enabled": false,
        "value": 0.5
      }
    },
    {
      "layers": [
        {
          "glass": false,
          "image-name": "bg_plate.png",
          "name": "Background Plate"
        }
      ],
      "name": "Background",
      "shadow": {
        "kind": "none",
        "opacity": 0.0
      },
      "specular": false,
      "translucency": {
        "enabled": false,
        "value": 0.0
      }
    }
  ],
  "supported-platforms": {
    "circles": ["watchOS"],
    "squares": "shared"
  }
}
JSON

echo "==> Compiling AppIcon.icon -> Assets.car via xcrun actool..."
xcrun actool "${ICON_BUNDLE}" \
    --compile "${COMPILED_DIR}" \
    --platform macosx \
    --minimum-deployment-target 26.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "${COMPILED_DIR}/partial.plist"

if [[ ! -s "${COMPILED_DIR}/Assets.car" ]]; then
    echo "ERROR: Assets.car was not produced or is empty." >&2
    exit 1
fi

echo "==> Building legacy AppIcon.icns fallback..."
ICONSET_DIR="${TMP_DIR}/AppIcon.iconset"
mkdir -p "${ICONSET_DIR}"
for spec in \
    "icon_16x16.png:16" \
    "icon_16x16@2x.png:32" \
    "icon_32x32.png:32" \
    "icon_32x32@2x.png:64" \
    "icon_128x128.png:128" \
    "icon_128x128@2x.png:256" \
    "icon_256x256.png:256" \
    "icon_256x256@2x.png:512" \
    "icon_512x512.png:512" \
    "icon_512x512@2x.png:1024"; do
    fname="${spec%%:*}"
    px="${spec##*:}"
    sips -z "${px}" "${px}" "${TMP_DIR}/dock_1024.png" --out "${ICONSET_DIR}/${fname}" >/dev/null
done
iconutil -c icns "${ICONSET_DIR}" -o "${COMPILED_DIR}/AppIcon.icns"

echo "==> Staging ${APP_BUNDLE} on destination volume..."
mkdir -p "${INSTALL_DIR}"
STAGE_DIR="$(mktemp -d "${INSTALL_DIR}/.faber-stage.XXXXXX")"
STAGED_BUNDLE="${STAGE_DIR}/${APP_NAME}"
BACKUP_BUNDLE=""

cleanup() {
    rm -rf "${TMP_DIR}" "${STAGE_DIR}"
}
trap cleanup EXIT

mkdir -p "${STAGED_BUNDLE}/Contents/MacOS" "${STAGED_BUNDLE}/Contents/Resources"

cp "${EXECUTABLE}" "${STAGED_BUNDLE}/Contents/MacOS/FaberApp"
chmod +x "${STAGED_BUNDLE}/Contents/MacOS/FaberApp"
cp "${COMPILED_DIR}/Assets.car" "${STAGED_BUNDLE}/Contents/Resources/Assets.car"
cp "${COMPILED_DIR}/AppIcon.icns" "${STAGED_BUNDLE}/Contents/Resources/AppIcon.icns"
if [[ -d "${BIN_DIR}/Faber_FaberApp.bundle" ]]; then
    cp -R "${BIN_DIR}/Faber_FaberApp.bundle" "${STAGED_BUNDLE}/Contents/Resources/"
fi

cat > "${STAGED_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Faber</string>
    <key>CFBundleExecutable</key>
    <string>FaberApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.lixiaolai.faber.macOS</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Faber</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> Ad-hoc signing and verifying staged bundle..."
codesign --force --deep --sign - "${STAGED_BUNDLE}"
codesign --verify --deep --strict "${STAGED_BUNDLE}"

echo "==> Publishing ${APP_BUNDLE} atomically..."
BACKUP_BUNDLE="${INSTALL_DIR}/.${APP_NAME}.backup.$$"
HAS_BACKUP=0
if [[ -e "${APP_BUNDLE}" ]]; then
    mv "${APP_BUNDLE}" "${BACKUP_BUNDLE}"
    HAS_BACKUP=1
fi

restore_backup() {
    if [[ "${HAS_BACKUP}" -eq 1 && -e "${BACKUP_BUNDLE}" ]]; then
        rm -rf "${APP_BUNDLE}" 2>/dev/null || true
        if mv "${BACKUP_BUNDLE}" "${APP_BUNDLE}"; then
            echo "INFO: Previous installation restored to ${APP_BUNDLE}." >&2
            HAS_BACKUP=0
        else
            echo "WARNING: Failed to restore backup; previous installation preserved at ${BACKUP_BUNDLE}." >&2
        fi
    fi
}

if ! mv "${STAGED_BUNDLE}" "${APP_BUNDLE}"; then
    restore_backup
    echo "ERROR: Failed to publish ${APP_BUNDLE}." >&2
    exit 1
fi

if ! codesign --verify --deep --strict "${APP_BUNDLE}"; then
    restore_backup
    echo "ERROR: Final codesign verification failed for ${APP_BUNDLE}." >&2
    exit 1
fi

if [[ "${HAS_BACKUP}" -eq 1 && -e "${BACKUP_BUNDLE}" ]]; then
    rm -rf "${BACKUP_BUNDLE}"
fi

echo "OK: Built and verified ${APP_BUNDLE}"
ls -lh "${APP_BUNDLE}/Contents/Resources/Assets.car" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
