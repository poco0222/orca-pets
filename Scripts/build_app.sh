#!/usr/bin/env bash
set -euo pipefail

BUILD_CONFIG="release"
APP_NAME="MikoPet"
BUNDLE_ID="com.poco.miko-pet"
APP_VERSION="0.1.0"
BUILD_NUMBER="1"
DEFAULT_LOCAL_IDENTITY="MikoPet Local Dev"

usage() {
    cat <<'EOF'
Usage: Scripts/build_app.sh [--debug | --release] [--help]

Builds MikoPet with SwiftPM and packages dist/MikoPet.app.

Options:
  --debug     Build using SwiftPM debug configuration (default: release).
  --release   Build using SwiftPM release configuration.
  -h, --help  Show this help message.

Environment:
  SIGN_IDENTITY  Optional code signing identity. If unset, auto-detects
                 "MikoPet Local Dev" in the login Keychain, otherwise falls
                 back to ad-hoc signing ("-"). Never modifies Keychain.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug)
            BUILD_CONFIG="debug"
            shift
            ;;
        --release)
            BUILD_CONFIG="release"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown argument '$1'" >&2
            usage >&2
            exit 1
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ASSETS_DIR="${REPO_ROOT}/Assets"
DIST_DIR="${REPO_ROOT}/dist"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

SPRITESHEET_SRC="${ASSETS_DIR}/miko-spritesheet.png"
MANIFEST_SRC="${ASSETS_DIR}/miko-animations.json"

for required_asset in "${SPRITESHEET_SRC}" "${MANIFEST_SRC}"; do
    if [[ ! -f "${required_asset}" ]]; then
        echo "Error: missing required asset '${required_asset}'." >&2
        echo "Run 'swift Scripts/merge_miko_assets.swift' to generate repository assets first." >&2
        exit 1
    fi
done

echo "Building ${APP_NAME} (${BUILD_CONFIG})..."
if [[ -n "${SWIFT_BUILD_SCRATCH_PATH:-}" ]]; then
    swift build --package-path "${REPO_ROOT}" --scratch-path "${SWIFT_BUILD_SCRATCH_PATH}" -c "${BUILD_CONFIG}"
    BIN_DIR="$(swift build --package-path "${REPO_ROOT}" --scratch-path "${SWIFT_BUILD_SCRATCH_PATH}" -c "${BUILD_CONFIG}" --show-bin-path)"
else
    swift build --package-path "${REPO_ROOT}" -c "${BUILD_CONFIG}"
    BIN_DIR="$(swift build --package-path "${REPO_ROOT}" -c "${BUILD_CONFIG}" --show-bin-path)"
fi
BIN_PATH="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${BIN_PATH}" ]]; then
    echo "Error: built executable not found at '${BIN_PATH}'." >&2
    exit 1
fi

echo "Assembling ${APP_DIR}..."
rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cp "${SPRITESHEET_SRC}" "${RESOURCES_DIR}/miko-spritesheet.png"
cp "${MANIFEST_SRC}" "${RESOURCES_DIR}/miko-animations.json"

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

RESOLVED_IDENTITY=""
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    RESOLVED_IDENTITY="${SIGN_IDENTITY}"
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${DEFAULT_LOCAL_IDENTITY}\""; then
    RESOLVED_IDENTITY="${DEFAULT_LOCAL_IDENTITY}"
fi

if [[ -n "${RESOLVED_IDENTITY}" ]]; then
    echo "Signing ${APP_DIR} with identity '${RESOLVED_IDENTITY}'..."
    codesign --force --deep --sign "${RESOLVED_IDENTITY}" "${APP_DIR}"
else
    echo "Signing ${APP_DIR} ad-hoc ('-')..."
    codesign --force --deep --sign - "${APP_DIR}"
    echo "Note: ad-hoc signing changes code identity on rebuild. Persistent L1/L2 macOS privacy permissions require a local signing cert (see 'Scripts/setup_local_signing.sh --help')."
fi

codesign --verify --deep --strict "${APP_DIR}"
echo "Built and verified: ${APP_DIR}"
