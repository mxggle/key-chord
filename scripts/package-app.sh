#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
PRODUCT_NAME="KeyChord"
BUILD_DIR="${PROJECT_DIR}/.build"
APP_PATH="${BUILD_DIR}/${PRODUCT_NAME}.app"

cd "${PROJECT_DIR}"
plutil -lint "${PROJECT_DIR}/packaging/Info.plist"
APP_VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "${PROJECT_DIR}/packaging/Info.plist")"
APP_BUILD="$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "${PROJECT_DIR}/packaging/Info.plist")"
EXPECTED_VERSION="${PRODUCT_NAME} v${APP_VERSION} (build ${APP_BUILD})"

# Build each slice with the native build system so Command Line Tools alone
# suffice; SwiftPM's combined --arch build requires full Xcode.
typeset -a EXECUTABLE_SLICES
for TARGET_ARCH in arm64 x86_64; do
    TARGET_TRIPLE="${TARGET_ARCH}-apple-macosx14.0"
    # Separate manifests also make subsequent cross-architecture rebuilds safe.
    SCRATCH_DIR="${BUILD_DIR}/package-${TARGET_ARCH}"
    swift build -c release --triple "${TARGET_TRIPLE}" --scratch-path "${SCRATCH_DIR}"
    BIN_DIR="$(swift build -c release --triple "${TARGET_TRIPLE}" --scratch-path "${SCRATCH_DIR}" --show-bin-path)"
    EXECUTABLE_SLICES+=("${BIN_DIR}/${PRODUCT_NAME}")
    if [[ "${TARGET_ARCH}" == "arm64" ]]; then
        RESOURCE_BUNDLE="${BIN_DIR}/KeyChord_KeyChord.bundle"
    fi
done
mkdir -p "${BUILD_DIR}/universal-release"
EXECUTABLE_PATH="${BUILD_DIR}/universal-release/${PRODUCT_NAME}"
lipo -create "${EXECUTABLE_SLICES[@]}" -output "${EXECUTABLE_PATH}"
# `lipo -verify_arch` is rejected by some Command Line Tools releases; compare
# the reported architectures instead.
EXECUTABLE_ARCHS=" $(lipo -archs "${EXECUTABLE_PATH}") "
if [[ "${EXECUTABLE_ARCHS}" != *" arm64 "* || "${EXECUTABLE_ARCHS}" != *" x86_64 "* ]]; then
    print -u2 "Universal executable is missing a slice:${EXECUTABLE_ARCHS}"
    exit 1
fi
if [[ "$("${EXECUTABLE_PATH}" --version)" != "${EXPECTED_VERSION}" ]]; then
    print -u2 "Executable version does not match packaging/Info.plist."
    exit 1
fi

if [[ "${APP_PATH}" != "${PROJECT_DIR}/.build/${PRODUCT_NAME}.app" ]]; then
    print -u2 "Refusing to replace an unexpected bundle path: ${APP_PATH}"
    exit 1
fi

rm -rf "${APP_PATH}"
mkdir -p "${APP_PATH}/Contents/MacOS"
mkdir -p "${APP_PATH}/Contents/Resources"
cp "${EXECUTABLE_PATH}" "${APP_PATH}/Contents/MacOS/KeyChord"
cp "${PROJECT_DIR}/packaging/Info.plist" "${APP_PATH}/Contents/Info.plist"
if [[ -f "${PROJECT_DIR}/packaging/AppIcon.icns" ]]; then
    cp "${PROJECT_DIR}/packaging/AppIcon.icns" "${APP_PATH}/Contents/Resources/AppIcon.icns"
fi
if [[ -d "${RESOURCE_BUNDLE}" ]]; then
    cp -R "${RESOURCE_BUNDLE}" "${APP_PATH}/Contents/Resources/"
fi

SIGNING_IDENTITY="${CODE_SIGN_IDENTITY:-}"
if [[ -z "${SIGNING_IDENTITY}" ]]; then
    SIGNING_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/valid identities found/ { next } /\) [A-F0-9]{40} / { print $2; exit }')"
fi
if [[ -z "${SIGNING_IDENTITY}" ]]; then
    SIGNING_IDENTITY="-"
fi

codesign --force --options runtime --sign "${SIGNING_IDENTITY}" "${APP_PATH}"
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
"${APP_PATH}/Contents/MacOS/KeyChord" --self-test
print "App bundle created: ${APP_PATH}"

# Generate ZIP archive
ZIP_PATH="${BUILD_DIR}/${PRODUCT_NAME}.zip"
ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_PATH}"
print "ZIP archive created: ${ZIP_PATH}"
if [[ -n "${APP_VERSION}" ]]; then
    VERSIONED_ZIP_PATH="${BUILD_DIR}/${PRODUCT_NAME}-v${APP_VERSION}.zip"
    cp "${ZIP_PATH}" "${VERSIONED_ZIP_PATH}"
    print "Versioned ZIP archive created: ${VERSIONED_ZIP_PATH}"
fi

# Generate DMG installer
DMG_ROOT="${BUILD_DIR}/dmg_root"
DMG_PATH="${BUILD_DIR}/${PRODUCT_NAME}.dmg"
rm -rf "${DMG_ROOT}" "${DMG_PATH}"
mkdir -p "${DMG_ROOT}"
cp -R "${APP_PATH}" "${DMG_ROOT}/"
ln -s /Applications "${DMG_ROOT}/Applications"
hdiutil create -volname "${PRODUCT_NAME}" -srcfolder "${DMG_ROOT}" -ov -format UDZO "${DMG_PATH}" >/dev/null
hdiutil verify "${DMG_PATH}" >/dev/null
rm -rf "${DMG_ROOT}"
print "DMG image created: ${DMG_PATH}"
if [[ -n "${APP_VERSION}" ]]; then
    VERSIONED_DMG_PATH="${BUILD_DIR}/${PRODUCT_NAME}-v${APP_VERSION}.dmg"
    cp "${DMG_PATH}" "${VERSIONED_DMG_PATH}"
    print "Versioned DMG image created: ${VERSIONED_DMG_PATH}"
fi

# Checksums use relative filenames so recipients can run shasum -a 256 -c.
CHECKSUM_PATH="${BUILD_DIR}/${PRODUCT_NAME}-v${APP_VERSION}-SHA256SUMS.txt"
(
    cd "${BUILD_DIR}"
    shasum -a 256 "${PRODUCT_NAME}-v${APP_VERSION}.dmg" "${PRODUCT_NAME}-v${APP_VERSION}.zip"
) > "${CHECKSUM_PATH}"
print "SHA-256 checksums created: ${CHECKSUM_PATH}"
