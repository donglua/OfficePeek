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

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -d "${ROOT_DIR}/../JZOfficeKit" ]]; then
    JZ_OFFICE_ROOT="$(cd "${ROOT_DIR}/../JZOfficeKit" && pwd)"
elif [[ -d "${ROOT_DIR}/../JZOfficeAndroid" ]]; then
    JZ_OFFICE_ROOT="$(cd "${ROOT_DIR}/../JZOfficeAndroid" && pwd)"
elif [[ -d "${ROOT_DIR}/../JZOfficeViewer" ]]; then
    JZ_OFFICE_ROOT="$(cd "${ROOT_DIR}/../JZOfficeViewer" && pwd)"
else
    echo "::error::JZOfficeKit not found at ${ROOT_DIR}/../JZOfficeKit, ${ROOT_DIR}/../JZOfficeAndroid, or ${ROOT_DIR}/../JZOfficeViewer"
    exit 1
fi
APP_BUNDLE="${ROOT_DIR}/build/OfficePeek.app"
APP_ZIP="${ROOT_DIR}/build/OfficePeek.app.zip"

if [[ ! -d "${JZ_OFFICE_ROOT}/viewer-macos/libs/CJZOffice.xcframework" ]]; then
    echo "==> [0/3] Building CJZOffice.xcframework in JZOfficeKit..."
    # JZOfficeKit ships this script without the executable bit (100644); invoke via bash.
    bash "${JZ_OFFICE_ROOT}/scripts/build-macos.sh"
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

echo "==> [2/3] Building OfficePeek universal release executable..."
swift build -c release --arch arm64 --arch x86_64
RELEASE_BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path | tail -n 1)"
RELEASE_BIN="${RELEASE_BIN_DIR}/OfficePeek"
if [[ ! -f "${RELEASE_BIN}" ]]; then
    RELEASE_BIN="${ROOT_DIR}/.build/release/OfficePeek"
fi
ARCHS="$(lipo -archs "${RELEASE_BIN}" 2>/dev/null || true)"
if [[ "${ARCHS}" != *arm64* || "${ARCHS}" != *x86_64* ]]; then
    echo "::error::Release executable is not universal: ${ARCHS:-unknown} (${RELEASE_BIN})"
    exit 1
fi
echo "    Architectures: ${ARCHS}"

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
