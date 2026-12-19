#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP_STORE_MODE=0
PROFILE="stable"
INSTALL_DIR="${HOME}/Applications"
CLI_INSTALL_DIR="${HOME}/.local/bin"
INSTALL_CLI=1
SIGN_IDENTITY="-"
NOTARIZE_PROFILE=""
DMG_OUTPUT=""
APP_VERSION="$(tr -d '[:space:]' < "${REPO_ROOT}/VERSION" 2>/dev/null || echo "0.4.1")"
APP_BUILD="12"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app-store)
            APP_STORE_MODE=1
            INSTALL_CLI=0
            shift
            ;;
        --dev)
            PROFILE="dev"
            shift
            ;;
        --profile)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --profile requires 'dev' or 'stable'." >&2
                exit 1
            fi
            PROFILE="$2"
            if [[ "${PROFILE}" != "dev" && "${PROFILE}" != "stable" ]]; then
                echo "ERROR: Unknown --profile '${PROFILE}'. Expected 'dev' or 'stable'." >&2
                exit 1
            fi
            shift 2
            ;;
        --no-cli)
            INSTALL_CLI=0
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
        --sign)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --sign requires a codesign identity argument." >&2
                exit 1
            fi
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --notarize)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --notarize requires a notarytool keychain profile name." >&2
                exit 1
            fi
            NOTARIZE_PROFILE="$2"
            shift 2
            ;;
        --dmg)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --dmg requires an output .dmg path." >&2
                exit 1
            fi
            DMG_OUTPUT="$2"
            shift 2
            ;;
        --help|-h)
            cat <<'USAGE'
Usage: scripts/build-app.sh [options] [install_dir]

Options:
  --profile <dev|stable>     Build profile (default: stable). 'dev' builds Faber Dev.app (-DFABER_DEV).
  --dev                      Shorthand for --profile dev.
  --app-store                Build a sandbox-entitled Mac App Store Faber.app (-DFABER_APP_STORE).
  --no-cli                   Skip installing command-line helpers outside the app bundle.
  --cli-dir <dir>            Destination for faber and faberd (default: ~/.local/bin).
  --sign <identity>          Codesign identity (default: "-" ad-hoc; Developer ID enables hardened runtime).
  --notarize <profile>       Optional xcrun notarytool keychain profile (requires Developer ID --sign).
  --dmg <path.dmg>           Create a compressed UDZO disk image containing Faber.app.
  install_dir                Destination directory for Faber.app (default: ~/Applications).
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

if [[ "${APP_STORE_MODE}" -eq 1 && "${PROFILE}" == "dev" ]]; then
    echo "ERROR: --app-store cannot be combined with --profile dev." >&2
    exit 1
fi

cd "${REPO_ROOT}"

# Keep the array populated even for stable builds under macOS Bash 3.2 with nounset.
SWIFT_BUILD_FLAGS=(-c release --manifest-cache none --disable-build-manifest-caching)
if [[ "${PROFILE}" == "dev" ]]; then
    SWIFT_BUILD_FLAGS+=(-Xswiftc -DFABER_DEV)
    APP_NAME="Faber Dev.app"
    BUNDLE_ID="review.faber.app.dev"
    BUNDLE_SHORT_NAME="Faber Dev"
    SELF_ICON_PROJECT="${REPO_ROOT}/Assets/FaberSelfIcon/faber-dev.json"
    SHARE_DIR_NAME="faber-dev"
    HELPER_SUFFIX="-dev"
else
    APP_NAME="Faber.app"
    BUNDLE_ID="review.faber.app"
    BUNDLE_SHORT_NAME="Faber"
    SELF_ICON_PROJECT="${REPO_ROOT}/Assets/FaberSelfIcon/faber.json"
    SHARE_DIR_NAME="faber"
    HELPER_SUFFIX=""
fi

APP_BUNDLE="${INSTALL_DIR}/${APP_NAME}"
HELPERS=(faber)
ASSET_DIRS=(conformance stacks guidelines schemas)

if [[ "${APP_STORE_MODE}" -eq 1 ]]; then
    ENTITLEMENTS_FILE="${REPO_ROOT}/packaging/FaberAppStore.entitlements"
    DISPLAY_NAME="Faber Review"
elif [[ "${PROFILE}" == "dev" ]]; then
    ENTITLEMENTS_FILE="${REPO_ROOT}/packaging/FaberDirect.entitlements"
    DISPLAY_NAME="Faber Dev"
else
    ENTITLEMENTS_FILE="${REPO_ROOT}/packaging/FaberDirect.entitlements"
    DISPLAY_NAME="Faber"
fi

if [[ ! -f "${ENTITLEMENTS_FILE}" ]]; then
    echo "ERROR: Entitlements file not found at ${ENTITLEMENTS_FILE}" >&2
    exit 1
fi
if [[ ! -f "${SELF_ICON_PROJECT}" ]]; then
    echo "ERROR: Faber self-icon project not found at ${SELF_ICON_PROJECT}" >&2
    exit 1
fi

# SwiftPM otherwise reuses the pre-daemon package graph after switching tracks.
build_faber_release() {
    bash scripts/with-rust.sh build "${SWIFT_BUILD_FLAGS[@]}" "$@"
}

echo "==> Building faber CLI (release, profile: ${PROFILE}, used for self-icon dogfooding)..."
build_faber_release --product faber
CLI_BIN_DIR="$(build_faber_release --show-bin-path)"
FABER_CLI="${CLI_BIN_DIR}/faber"
if [[ ! -x "${FABER_CLI}" ]]; then
    echo "ERROR: Release CLI binary not found at ${FABER_CLI}" >&2
    exit 1
fi

if [[ "${APP_STORE_MODE}" -eq 1 ]]; then
    echo "==> Building FaberApp (release, -DFABER_APP_STORE sandboxed)..."
    build_faber_release --disable-default-traits -Xswiftc -DFABER_APP_STORE --product FaberApp
    APP_BIN_DIR="$(build_faber_release --disable-default-traits -Xswiftc -DFABER_APP_STORE --show-bin-path)"
else
    cargo build --release --frozen --manifest-path core/Cargo.toml --target-dir core/target -p faber-conformance
    HELPERS+=(faber-conformance)
    # Track 1B supplies both source directories. Never package a stale binary
    # from a different checkout when building the protocol track by itself.
    if [[ -d Sources/FaberDaemonCore && -d Sources/FaberDaemon ]]; then
        echo "==> Building faberd (release, profile: ${PROFILE})..."
        build_faber_release --product faberd
        HELPERS+=(faberd)
    elif [[ -d Sources/FaberDaemonCore || -d Sources/FaberDaemon ]]; then
        echo "ERROR: faberd requires both Sources/FaberDaemonCore and Sources/FaberDaemon." >&2
        exit 1
    else
        echo "WARNING: Daemon sources absent; building without faberd." >&2
    fi
    if [[ ! -d guidelines ]]; then
        echo "WARNING: No guidelines pack in this checkout." >&2
    fi
    if [[ "${SIGN_IDENTITY}" != "-" && ( ! -d Sources/FaberDaemon || ! -d guidelines ) ]]; then
        echo "ERROR: Direct distribution requires faberd and guidelines." >&2
        exit 1
    fi
    for schema in faber-manifest.v1 faber-agent-io.v1; do
        if [[ ! -s "schemas/${schema}.schema.json" ]]; then
            echo "ERROR: Missing protocol schema: ${schema}" >&2
            exit 1
        fi
    done
    echo "==> Building FaberApp (release, Direct Studio, profile: ${PROFILE})..."
    build_faber_release --product FaberApp
    APP_BIN_DIR="${CLI_BIN_DIR}"
fi

EXECUTABLE="${APP_BIN_DIR}/FaberApp"
if [[ ! -x "${EXECUTABLE}" ]]; then
    echo "ERROR: Release app binary not found at ${EXECUTABLE}" >&2
    exit 1
fi

# Fail before staging if SwiftPM reused the wrong product across build profiles.
APP_LINKS="$(otool -L "${EXECUTABLE}")"
if [[ "${APP_STORE_MODE}" -eq 0 ]]; then
    if [[ "${APP_LINKS}" != *"@rpath/Sparkle.framework/Versions/B/Sparkle "* ]] ||
       ! otool -l "${EXECUTABLE}" | grep -F 'path @executable_path/../Frameworks ' >/dev/null; then
        echo "ERROR: Direct FaberApp requires Sparkle and an executable-relative Frameworks runpath." >&2
        exit 1
    fi
    SPARKLE_DIST="$("${SCRIPT_DIR}/sparkle-tools.sh")"
elif [[ "${APP_LINKS}" == *"Sparkle.framework/"* ]]; then
    echo "ERROR: Store FaberApp must not link Sparkle." >&2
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
if [[ -d "${APP_BIN_DIR}/Faber_FaberApp.bundle" ]]; then
    cp -R "${APP_BIN_DIR}/Faber_FaberApp.bundle" "${STAGED_BUNDLE}/Contents/Resources/"
fi

# Keep the standalone CLI and app on exactly the same set of versioned assets.
if [[ "${APP_STORE_MODE}" -eq 0 ]]; then
    SPARKLE_FRAMEWORK="${STAGED_BUNDLE}/Contents/Frameworks/Sparkle.framework"
    mkdir -p "${STAGED_BUNDLE}/Contents/Frameworks" "${STAGED_BUNDLE}/Contents/Resources/ThirdPartyNotices"
    ditto "${SPARKLE_DIST}/Sparkle.framework" "${SPARKLE_FRAMEWORK}"
    cp "${SPARKLE_DIST}/LICENSE" "${STAGED_BUNDLE}/Contents/Resources/ThirdPartyNotices/Sparkle-LICENSE.txt"
    if [[ ! -x "${SPARKLE_FRAMEWORK}/Versions/B/Sparkle" ]]; then
        echo "ERROR: Staged Sparkle framework does not match FaberApp's load command." >&2
        exit 1
    fi
    mkdir -p "${STAGED_BUNDLE}/Contents/Helpers"
    for helper in "${HELPERS[@]}"; do
        helper_source="${CLI_BIN_DIR}/${helper}"
        if [[ "${helper}" == "faber-conformance" ]]; then
            helper_source="${REPO_ROOT}/core/target/release/faber-conformance"
        fi
        install -m 755 "${helper_source}" "${STAGED_BUNDLE}/Contents/Helpers/${helper}${HELPER_SUFFIX}"
    done
    for asset_dir in "${ASSET_DIRS[@]}"; do
        if [[ -d "${REPO_ROOT}/${asset_dir}" ]]; then
            cp -R "${REPO_ROOT}/${asset_dir}" "${STAGED_BUNDLE}/Contents/Resources/${asset_dir}"
            find "${STAGED_BUNDLE}/Contents/Resources/${asset_dir}" \( -name "__pycache__" -o -name ".pytest_cache" -o -name "*.pyc" \) -prune -exec rm -rf {} +
        fi
    done
    mkdir -p "${STAGED_BUNDLE}/Contents/Resources/tools/faber-win-agent-ps"
    install -m 644 "${REPO_ROOT}/tools/faber-win-agent-ps/faber-win-agent.ps1" \
        "${STAGED_BUNDLE}/Contents/Resources/tools/faber-win-agent-ps/"
    if [[ -f "${REPO_ROOT}/tools/faber-macos-guest/faber-macos-guest.swift" ]]; then
        mkdir -p "${STAGED_BUNDLE}/Contents/Resources/tools/faber-macos-guest"
        cp "${REPO_ROOT}/tools/faber-macos-guest/faber-macos-guest.swift" "${STAGED_BUNDLE}/Contents/Resources/tools/faber-macos-guest/faber-macos-guest.swift"
        cp "${REPO_ROOT}/tools/faber-macos-guest/GuestPolicy.h" "${STAGED_BUNDLE}/Contents/Resources/tools/faber-macos-guest/"
        bash "${REPO_ROOT}/scripts/build-guest-policy.sh"
        cp "${REPO_ROOT}/core/target/GuestPolicy.o" "${STAGED_BUNDLE}/Contents/Resources/tools/faber-macos-guest/"
    fi
else
    # Mac App Store bundle embeds immutable Design Atlas guidelines (pure YAML/JSON data, zero scripts/helpers).
    if [[ -d "${REPO_ROOT}/guidelines" ]]; then
        cp -R "${REPO_ROOT}/guidelines" "${STAGED_BUNDLE}/Contents/Resources/guidelines"
    fi
fi

cat > "${STAGED_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>FaberApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${BUNDLE_SHORT_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
PLIST

if [[ "${APP_STORE_MODE}" -eq 0 ]]; then
    cat >> "${STAGED_BUNDLE}/Contents/Info.plist" <<'ATSPLIST'
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
ATSPLIST
    # Faber schedules checks itself. Dev builds have no feed or update key.
    if [[ "${PROFILE}" == "stable" ]]; then
        cat >> "${STAGED_BUNDLE}/Contents/Info.plist" <<'SPARKLEPLIST'
    <key>SUPublicEDKey</key>
    <string>Gf2g3nXTv2UQgZQR5rwx6154Xx5AH1ohWSnyhua/OHY=</string>
    <key>SUFeedURL</key>
    <string>https://github.com/xiaolai/faber/releases/latest/download/appcast.xml</string>
    <key>SUEnableAutomaticChecks</key>
    <false/>
    <key>SUAllowsAutomaticUpdates</key>
    <false/>
    <key>SUEnableSystemProfiling</key>
    <false/>
    <key>SURequireSignedFeed</key>
    <true/>
    <key>SUVerifyUpdateBeforeExtraction</key>
    <true/>
    <key>SUAllowsPackageUpdates</key>
    <false/>
SPARKLEPLIST
    fi
else
    cat >> "${STAGED_BUNDLE}/Contents/Info.plist" <<'MASPLIST'
    <key>ITSAppUsesNonExemptEncryption</key>
    <false/>
MASPLIST
fi

cat >> "${STAGED_BUNDLE}/Contents/Info.plist" <<'PLISTTAIL'
</dict>
</plist>
PLISTTAIL

CODESIGN_ARGS=(--force --sign "${SIGN_IDENTITY}")
if [[ "${SIGN_IDENTITY}" != "-" ]]; then
    CODESIGN_ARGS+=(--options runtime --timestamp)
fi

echo "==> Signing staged bundle (identity: ${SIGN_IDENTITY}, entitlements: $(basename "${ENTITLEMENTS_FILE}"))..."
if [[ "${APP_STORE_MODE}" -eq 0 ]]; then
    # Sign nested code inside out, keeping Faber's entitlements on the host only.
    SPARKLE_VERSION_DIR="${SPARKLE_FRAMEWORK}/Versions/Current"
    codesign "${CODESIGN_ARGS[@]}" --preserve-metadata=entitlements "${SPARKLE_VERSION_DIR}/XPCServices/Downloader.xpc"
    for component in XPCServices/Installer.xpc Autoupdate Updater.app; do
        codesign "${CODESIGN_ARGS[@]}" "${SPARKLE_VERSION_DIR}/${component}"
    done
    codesign "${CODESIGN_ARGS[@]}" "${SPARKLE_FRAMEWORK}"
    codesign --verify --deep --strict --all-architectures "${SPARKLE_FRAMEWORK}"
    for helper in "${HELPERS[@]}"; do
        codesign "${CODESIGN_ARGS[@]}" "${STAGED_BUNDLE}/Contents/Helpers/${helper}${HELPER_SUFFIX}"
    done
fi
codesign "${CODESIGN_ARGS[@]}" --entitlements "${ENTITLEMENTS_FILE}" "${STAGED_BUNDLE}"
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

if [[ -n "${NOTARIZE_PROFILE}" ]]; then
    if [[ "${SIGN_IDENTITY}" == "-" ]]; then
        echo "ERROR: --notarize requires a real Developer ID --sign identity." >&2
        exit 1
    fi
    NOTARY_ZIP="${TMP_DIR}/Faber-notarize.zip"
    echo "==> Zipping and submitting ${APP_BUNDLE} for notarization (profile: ${NOTARIZE_PROFILE})..."
    ditto -c -k --keepParent "${APP_BUNDLE}" "${NOTARY_ZIP}"
    xcrun notarytool submit "${NOTARY_ZIP}" --keychain-profile "${NOTARIZE_PROFILE}" --wait
    xcrun stapler staple "${APP_BUNDLE}"
fi

if [[ -n "${DMG_OUTPUT}" ]]; then
    echo "==> Creating DMG at ${DMG_OUTPUT}..."
    DMG_STAGE="${TMP_DIR}/dmg-root"
    mkdir -p "${DMG_STAGE}"
    cp -R "${APP_BUNDLE}" "${DMG_STAGE}/${APP_NAME}"
    ln -s /Applications "${DMG_STAGE}/Applications"
    mkdir -p "$(dirname "${DMG_OUTPUT}")"
    rm -f "${DMG_OUTPUT}"
    hdiutil create -volname "Faber ${APP_VERSION}" -srcfolder "${DMG_STAGE}" -ov -format UDZO "${DMG_OUTPUT}"
    if [[ "${SIGN_IDENTITY}" != "-" ]]; then
        codesign --force --timestamp --sign "${SIGN_IDENTITY}" "${DMG_OUTPUT}"
    fi
    if [[ -n "${NOTARIZE_PROFILE}" ]]; then
        xcrun notarytool submit "${DMG_OUTPUT}" --keychain-profile "${NOTARIZE_PROFILE}" --wait
        xcrun stapler staple "${DMG_OUTPUT}"
    fi
fi

if [[ "${INSTALL_CLI}" -eq 1 ]]; then
    INSTALLED_HELPERS=()
    for helper in "${HELPERS[@]}"; do
        INSTALLED_HELPERS+=("${helper}${HELPER_SUFFIX}")
    done
    echo "==> Installing ${INSTALLED_HELPERS[*]} to ${CLI_INSTALL_DIR}..."
    mkdir -p "${CLI_INSTALL_DIR}"
    CLI_SHARE_DIR="$(cd "${CLI_INSTALL_DIR}/.." && pwd)/share/${SHARE_DIR_NAME}"
    mkdir -p "${CLI_SHARE_DIR}"
    for asset_dir in "${ASSET_DIRS[@]}"; do
        if [[ -d "${APP_BUNDLE}/Contents/Resources/${asset_dir}" ]]; then
            rm -rf "${CLI_SHARE_DIR:?}/${asset_dir}"
            cp -R "${APP_BUNDLE}/Contents/Resources/${asset_dir}" "${CLI_SHARE_DIR}/${asset_dir}"
        fi
    done
    mkdir -p "${CLI_SHARE_DIR}/tools/faber-win-agent-ps"
    install -m 644 "${APP_BUNDLE}/Contents/Resources/tools/faber-win-agent-ps/faber-win-agent.ps1" \
        "${CLI_SHARE_DIR}/tools/faber-win-agent-ps/"
    if [[ -f "${APP_BUNDLE}/Contents/Resources/tools/faber-macos-guest/faber-macos-guest.swift" ]]; then
        mkdir -p "${CLI_SHARE_DIR}/tools/faber-macos-guest"
        cp "${APP_BUNDLE}/Contents/Resources/tools/faber-macos-guest/faber-macos-guest.swift" "${CLI_SHARE_DIR}/tools/faber-macos-guest/faber-macos-guest.swift"
        cp "${APP_BUNDLE}/Contents/Resources/tools/faber-macos-guest/GuestPolicy."{h,o} "${CLI_SHARE_DIR}/tools/faber-macos-guest/"
    fi
    for helper in "${HELPERS[@]}"; do
        helper_name="${helper}${HELPER_SUFFIX}"
        CLI_STAGED="$(mktemp "${CLI_INSTALL_DIR}/.${helper_name}.stage.XXXXXX")"
        install -m 755 "${APP_BUNDLE}/Contents/Helpers/${helper_name}" "${CLI_STAGED}"
        mv -f "${CLI_STAGED}" "${CLI_INSTALL_DIR}/${helper_name}"
    done
    if [[ "${PROFILE}" == "stable" ]]; then
        # One-time cleanup of legacy LaunchAgents so existing machines never run duplicate daemons/radar jobs.
        UID_NUM="$(id -u)"
        for legacy_label in com.lixiaolai.faber.daemon com.lixiaolai.faber.radar; do
            /bin/launchctl bootout "gui/${UID_NUM}/${legacy_label}" 2>/dev/null || true
            rm -f "${HOME}/.faber/daemon/${legacy_label}.plist" "${HOME}/Library/LaunchAgents/${legacy_label}.plist" 2>/dev/null || true
        done
    fi
    echo "OK: Built and verified ${APP_BUNDLE} (${DISPLAY_NAME} ${APP_VERSION}) and installed ${INSTALLED_HELPERS[*]}"
else
    echo "OK: Built and verified ${APP_BUNDLE} (${DISPLAY_NAME} ${APP_VERSION}, entitlements: $(basename "${ENTITLEMENTS_FILE}"))"
    ls -lh "${APP_BUNDLE}/Contents/Resources/Assets.car" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
