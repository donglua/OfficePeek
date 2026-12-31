#!/usr/bin/env bash
set -euo pipefail

# In CI, mirror output to a log file and, on failure, surface its tail as an
# error annotation: run logs need admin rights to download, annotations do not.
if [[ "${CI:-}" == "true" && -z "${OFFICEPEEK_BUILD_LOG:-}" ]]; then
    OFFICEPEEK_BUILD_LOG="$(mktemp -t officepeek-build.XXXXXX.log)"
    export OFFICEPEEK_BUILD_LOG
    exec > >(tee "${OFFICEPEEK_BUILD_LOG}") 2>&1
    trap 'status=$?; if [[ ${status} -ne 0 ]]; then sleep 1; echo "::error::$(tail -c 6000 "${OFFICEPEEK_BUILD_LOG}" | python3 -c "import sys; print(sys.stdin.read().replace(chr(37),chr(37)+\"25\").replace(chr(13),chr(37)+\"0D\").replace(chr(10),chr(37)+\"0A\"))")"; fi' EXIT
fi

HOST_ARCH="$(uname -m)"
TARGET_ARCH="${OFFICEPEEK_ARCH:-${HOST_ARCH}}"
if [[ "${TARGET_ARCH}" != "arm64" && "${TARGET_ARCH}" != "x86_64" ]]; then
    echo "::error::Unsupported target architecture: ${TARGET_ARCH} (expected arm64 or x86_64)"
    exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Package.swift hard-codes ../JZOfficeKit/viewer-macos; keep the build script in sync
# instead of accepting other sibling names that SwiftPM cannot resolve.
JZ_OFFICE_ROOT="${ROOT_DIR}/../JZOfficeKit"
if [[ ! -d "${JZ_OFFICE_ROOT}/viewer-macos" ]]; then
    echo "::error::JZOfficeKit not found at ${JZ_OFFICE_ROOT}; Package.swift depends on ../JZOfficeKit/viewer-macos"
    exit 1
fi
JZ_OFFICE_ROOT="$(cd "${JZ_OFFICE_ROOT}" && pwd)"
APP_BUNDLE="${ROOT_DIR}/build/OfficePeek.app"
APP_ZIP="${ROOT_DIR}/build/OfficePeek.app.zip"

SDK_DIR="${JZ_OFFICE_ROOT}/viewer-macos/libs/CJZOffice.xcframework"
SDK_REV_FILE="${JZ_OFFICE_ROOT}/viewer-macos/libs/.officepeek-sdk-rev"
CURRENT_SDK_REV="$(git -C "${JZ_OFFICE_ROOT}" rev-parse HEAD 2>/dev/null || echo unknown)"
SDK_NEEDS_BUILD=0
if [[ ! -d "${SDK_DIR}" ]]; then
    SDK_NEEDS_BUILD=1
elif [[ "${CURRENT_SDK_REV}" != "unknown" ]]; then
    if [[ ! -f "${SDK_REV_FILE}" ]]; then
        # 首次启用版本标记的旧 xcframework 无法确认来源，宁可重建一次。
        echo "==> CJZOffice.xcframework has no revision marker; rebuilding for ${CURRENT_SDK_REV}..."
        SDK_NEEDS_BUILD=1
    elif [[ "$(cat "${SDK_REV_FILE}")" != "${CURRENT_SDK_REV}" ]]; then
        echo "==> CJZOffice.xcframework was built for another JZOfficeKit revision; rebuilding for ${CURRENT_SDK_REV}..."
        SDK_NEEDS_BUILD=1
    fi
fi
if [[ "${SDK_NEEDS_BUILD}" -eq 1 ]]; then
    echo "==> [0/3] Building CJZOffice.xcframework in JZOfficeKit..."
    # JZOfficeKit ships this script without the executable bit (100644); invoke via bash.
    bash "${JZ_OFFICE_ROOT}/scripts/build-macos.sh"
    printf '%s\n' "${CURRENT_SDK_REV}" > "${SDK_REV_FILE}"
fi

echo "==> [1/3] Running OfficePeek unit tests..."
cd "${ROOT_DIR}"
CLT_TESTING_PLUGIN="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ -f "${CLT_TESTING_PLUGIN}" ]]; then
    swift test --enable-swift-testing --disable-xctest \
        -Xswiftc -load-plugin-library -Xswiftc "${CLT_TESTING_PLUGIN}"
else
    swift test --enable-swift-testing --disable-xctest
fi

echo "==> [2/3] Building OfficePeek release executable (${TARGET_ARCH})..."
BUILD_ARGS=(-c release)
if [[ "${TARGET_ARCH}" != "${HOST_ARCH}" ]]; then
    # Cross-arch builds must avoid Xcode 26 swiftbuild's multi-arch binaryTarget link bug.
    BUILD_ARGS+=(--build-system native --arch "${TARGET_ARCH}")
fi
swift build "${BUILD_ARGS[@]}"
RELEASE_BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path | tail -n 1)"
RELEASE_BIN="${RELEASE_BIN_DIR}/OfficePeek"
if [[ ! -f "${RELEASE_BIN}" ]]; then
    RELEASE_BIN="${ROOT_DIR}/.build/release/OfficePeek"
fi
ARCHS="$(lipo -archs "${RELEASE_BIN}" 2>/dev/null || true)"
if [[ "${ARCHS}" != "${TARGET_ARCH}" ]]; then
    echo "::error::Release executable architecture mismatch: expected ${TARGET_ARCH}, got ${ARCHS:-unknown} (${RELEASE_BIN})"
    exit 1
fi
echo "    Architecture: ${ARCHS}"

echo "==> [3/3] Packaging macOS application bundle (${APP_BUNDLE})..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp -f "${RELEASE_BIN}" "${APP_BUNDLE}/Contents/MacOS/OfficePeek"
cp -f "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
if [[ -n "${OFFICEPEEK_VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "${OFFICEPEEK_VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
    echo "    Applied OFFICEPEEK_VERSION=${OFFICEPEEK_VERSION} to Info.plist"
fi
if [[ -n "${OFFICEPEEK_BUILD_NUMBER:-}" ]]; then
    plutil -replace CFBundleVersion -string "${OFFICEPEEK_BUILD_NUMBER}" "${APP_BUNDLE}/Contents/Info.plist"
fi
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp -f "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
printf "APPL????" > "${APP_BUNDLE}/Contents/PkgInfo"

if command -v strip >/dev/null 2>&1; then
    strip -x "${APP_BUNDLE}/Contents/MacOS/OfficePeek" >/dev/null 2>&1 || true
fi

echo "==> Signing ad-hoc and verifying..."
codesign --force --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

(
    cd "${ROOT_DIR}/build"
    rm -f "${APP_ZIP}"
    zip -qry "OfficePeek.app.zip" "OfficePeek.app"
)

APP_SIZE="$(du -sh "${APP_BUNDLE}" | awk '{print $1}')"
ZIP_SIZE="$(du -sh "${APP_ZIP}" | awk '{print $1}')"
echo "==> Successfully packaged ${APP_BUNDLE} (${APP_SIZE})"
echo "    Archive: ${APP_ZIP} (${ZIP_SIZE})"
echo "    Launch with: open \"${APP_BUNDLE}\""
