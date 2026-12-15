#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_STORE_ONLY=0
INSTALL_DIR="${HOME}/Applications"
CLI_INSTALL_DIR="${HOME}/.local/bin"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app-store)
            APP_STORE_ONLY=1
            shift
            ;;
        --cli-dir)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --cli-dir requires a path argument." >&2
                exit 1
            fi
            CLI_INSTALL_DIR="$2"
            shift 2
            ;;
        --help|-h)
            cat <<'USAGE'
Usage: scripts/build-app.sh [--app-store] [--cli-dir <dir>] [install_dir]

Options:
  --app-store        Verify the sandboxed Mac App Store build (-DFABER_APP_STORE) and exit.
  --cli-dir <dir>    Destination directory for the `faber` CLI binary (default: ~/.local/bin).
  install_dir        Destination directory for Faber.app (default: ~/Applications).
USAGE
            exit 0
            ;;
        -*)
            echo "ERROR: Unknown option: $1" >&2
            exit 1
            ;;
        *)
            INSTALL_DIR="$1"
            shift
            ;;
    esac
done

cd "${REPO_ROOT}"

if [[ "${APP_STORE_ONLY}" -eq 1 ]]; then
    echo "==> Verifying sandboxed Mac App Store build (-DFABER_APP_STORE)..."
    swift build -Xswiftc -DFABER_APP_STORE --product FaberApp
    echo "OK: Verified Mac App Store build (Faber - an icon smith, Icon Studio only)"
    exit 0
fi

APP_NAME="Faber.app"
APP_BUNDLE="${INSTALL_DIR}/${APP_NAME}"
CLI_TARGET="${CLI_INSTALL_DIR}/faber"
SELF_ICON_PROJECT="${REPO_ROOT}/Assets/FaberSelfIcon/faber.json"

echo "==> Building faber CLI and FaberApp (release)..."
swift build -c release --product faber
swift build -c release --product FaberApp

BIN_DIR="$(swift build -c release --show-bin-path)"
FABER_CLI="${BIN_DIR}/faber"
EXECUTABLE="${BIN_DIR}/FaberApp"
if [[ ! -x "${FABER_CLI}" ]]; then
    echo "ERROR: Release CLI binary not found at ${FABER_CLI}" >&2
    exit 1
fi
if [[ ! -x "${EXECUTABLE}" ]]; then
    echo "ERROR: Release app binary not found at ${EXECUTABLE}" >&2
    exit 1
fi
if [[ ! -f "${SELF_ICON_PROJECT}" ]]; then
    echo "ERROR: Faber self-icon project not found at ${SELF_ICON_PROJECT}" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/faber-bundle.XXXXXX")"
STAGE_DIR=""
cleanup() {
    rm -rf "${TMP_DIR}"
    if [[ -n "${STAGE_DIR}" ]]; then
        rm -rf "${STAGE_DIR}"
    fi
}
trap cleanup EXIT

ICON_OUT_DIR="${TMP_DIR}/self-icon-build"
echo "==> Dogfooding faber CLI on ${SELF_ICON_PROJECT}..."
"${FABER_CLI}" validate "${SELF_ICON_PROJECT}"
"${FABER_CLI}" build "${SELF_ICON_PROJECT}" --targets apple --out "${ICON_OUT_DIR}"

COMPILED_DIR="${ICON_OUT_DIR}/apple"
if [[ ! -s "${COMPILED_DIR}/Assets.car" ]]; then
    echo "ERROR: Assets.car was not produced or is empty." >&2
    exit 1
fi
if [[ ! -s "${COMPILED_DIR}/AppIcon.icns" ]]; then
    echo "ERROR: AppIcon.icns was not produced or is empty." >&2
    exit 1
fi

echo "==> Staging ${APP_BUNDLE} on destination volume..."
mkdir -p "${INSTALL_DIR}"
STAGE_DIR="$(mktemp -d "${INSTALL_DIR}/.faber-stage.XXXXXX")"
STAGED_BUNDLE="${STAGE_DIR}/${APP_NAME}"
BACKUP_BUNDLE=""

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
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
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

# Touch bundle root so Finder and Dock invalidate cached icon metadata.
touch "${APP_BUNDLE}"

echo "==> Installing faber CLI to ${CLI_TARGET}..."
mkdir -p "${CLI_INSTALL_DIR}"
CLI_STAGED="${CLI_INSTALL_DIR}/.faber.stage.$$"
cp "${FABER_CLI}" "${CLI_STAGED}"
chmod +x "${CLI_STAGED}"
mv -f "${CLI_STAGED}" "${CLI_TARGET}"

echo "OK: Built and verified ${APP_BUNDLE} and installed ${CLI_TARGET}"
ls -lh "${APP_BUNDLE}/Contents/Resources/Assets.car" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" "${CLI_TARGET}"
