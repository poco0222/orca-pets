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

echo "Building ${APP_NAME} (${BUILD_CONFIG})..."
BUILD_ARGS=(--package-path "${REPO_ROOT}" -c "${BUILD_CONFIG}")
if [[ -n "${SWIFT_BUILD_SCRATCH_PATH:-}" ]]; then
    BUILD_ARGS+=(--scratch-path "${SWIFT_BUILD_SCRATCH_PATH}")
fi
if SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null)" && [[ -n "${SDK_VERSION}" ]]; then
    # SwiftPM's reproducible link otherwise records the deployment target as the SDK.
    BUILD_ARGS+=(-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "${SDK_VERSION}")
fi
swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
BIN_PATH="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${BIN_PATH}" ]]; then
    echo "Error: built executable not found at '${BIN_PATH}'." >&2
    exit 1
fi

echo "Assembling ${APP_DIR}..."
mkdir -p "${DIST_DIR}"
STAGING_DIR="$(mktemp -d "${DIST_DIR}/.build.XXXXXX")"
trap 'rm -rf "${STAGING_DIR}"' EXIT
STAGED_APP="${STAGING_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${STAGED_APP}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

"${BIN_PATH}" --package-video-pack "${ASSETS_DIR}/VideoPack" "${STAGING_DIR}/VideoPack"
"${BIN_PATH}" --verify-video-pack "${STAGING_DIR}/VideoPack"
mv "${STAGING_DIR}/VideoPack" "${RESOURCES_DIR}/VideoPack"
cp "${REPO_ROOT}/LICENSE" "${RESOURCES_DIR}/LICENSE"
cp "${REPO_ROOT}/THIRD_PARTY_NOTICES.md" "${RESOURCES_DIR}/THIRD_PARTY_NOTICES.md"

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

if [[ -f "${ASSETS_DIR}/AppIcon.png" ]]; then
    ICONSET="${STAGING_DIR}/AppIcon.iconset"
    mkdir "${ICONSET}"
    for size in 16 32 128 256 512; do
        sips -z "${size}" "${size}" "${ASSETS_DIR}/AppIcon.png" --out "${ICONSET}/icon_${size}x${size}.png" >/dev/null
        pixels=$((size * 2))
        sips -z "${pixels}" "${pixels}" "${ASSETS_DIR}/AppIcon.png" --out "${ICONSET}/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "${ICONSET}" -o "${RESOURCES_DIR}/AppIcon.icns"
    plutil -insert CFBundleIconFile -string AppIcon "${CONTENTS_DIR}/Info.plist"
fi

RESOLVED_IDENTITY=""
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    RESOLVED_IDENTITY="${SIGN_IDENTITY}"
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${DEFAULT_LOCAL_IDENTITY}\""; then
    RESOLVED_IDENTITY="${DEFAULT_LOCAL_IDENTITY}"
fi

if [[ -n "${RESOLVED_IDENTITY}" ]]; then
    echo "Signing ${APP_DIR} with identity '${RESOLVED_IDENTITY}'..."
    codesign --force --deep --sign "${RESOLVED_IDENTITY}" "${STAGED_APP}"
else
    echo "Signing ${APP_DIR} ad-hoc ('-')..."
    codesign --force --deep --sign - "${STAGED_APP}"
    echo "Note: ad-hoc signing changes code identity on rebuild. Persistent L1/L2 macOS privacy permissions require a local signing cert (see 'Scripts/setup_local_signing.sh --help')."
fi

codesign --verify --deep --strict "${STAGED_APP}"
if [[ -e "${APP_DIR}" ]]; then mv "${APP_DIR}" "${STAGING_DIR}/previous.app"; fi
if ! mv "${STAGED_APP}" "${APP_DIR}"; then
    if [[ -e "${STAGING_DIR}/previous.app" ]]; then mv "${STAGING_DIR}/previous.app" "${APP_DIR}"; fi
    exit 1
fi
echo "Built and verified: ${APP_DIR}"
