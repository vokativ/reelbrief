#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${WORKSPACE_DIR}/.." && pwd)"

ARCH="${ARCH:-x86_64}"
VERSION="${VERSION:-0.1.0}"
OUT_DIR="${OUT_DIR:-${WORKSPACE_DIR}/dist}"
APPDIR="${WORKSPACE_DIR}/target/AppDir"
UPDATE_INFO="gh-releases-zsync|vokativ|reelbrief|latest|ReelBrief-*${ARCH}.AppImage.zsync"

echo "==> Building reelbrief-cli (release)..."
(cd "${WORKSPACE_DIR}" && cargo build --release --locked -p reelbrief-cli)

BIN_PATH="${WORKSPACE_DIR}/target/release/reelbrief-cli"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: release binary not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "==> Staging AppDir at ${APPDIR}..."
rm -rf "${APPDIR}"
mkdir -p \
  "${APPDIR}/usr/bin" \
  "${APPDIR}/usr/share/applications" \
  "${APPDIR}/usr/share/metainfo" \
  "${APPDIR}/usr/share/icons/hicolor/256x256/apps" \
  "${OUT_DIR}"

cp "${BIN_PATH}" "${APPDIR}/usr/bin/reelbrief-cli"
chmod +x "${APPDIR}/usr/bin/reelbrief-cli"

cp "${SCRIPT_DIR}/com.reelbrief.app.desktop" "${APPDIR}/com.reelbrief.app.desktop"
cp "${SCRIPT_DIR}/com.reelbrief.app.desktop" "${APPDIR}/usr/share/applications/com.reelbrief.app.desktop"
cp "${SCRIPT_DIR}/com.reelbrief.app.metainfo.xml" "${APPDIR}/usr/share/metainfo/com.reelbrief.app.metainfo.xml"
install -Dm644 "${REPO_ROOT}/LICENSE" "${APPDIR}/usr/share/licenses/reelbrief/LICENSE"
install -Dm644 "${REPO_ROOT}/NOTICE" "${APPDIR}/usr/share/licenses/reelbrief/NOTICE"

if [[ -f "${REPO_ROOT}/Resources/AppIcon.png" ]]; then
  cp "${REPO_ROOT}/Resources/AppIcon.png" "${APPDIR}/com.reelbrief.app.png"
  cp "${REPO_ROOT}/Resources/AppIcon.png" "${APPDIR}/usr/share/icons/hicolor/256x256/apps/com.reelbrief.app.png"
fi

cat > "${APPDIR}/AppRun" <<'EOF'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "${0}")")"
exec "${HERE}/usr/bin/reelbrief-cli" "$@"
EOF
chmod +x "${APPDIR}/AppRun"

APPIMAGETOOL="${APPIMAGETOOL:-$(command -v appimagetool || true)}"
if [[ -z "${APPIMAGETOOL}" ]]; then
  echo "Error: appimagetool not found in PATH. Download appimagetool-${ARCH}.AppImage and set APPIMAGETOOL." >&2
  exit 1
fi

OUTPUT_APPIMAGE="${OUT_DIR}/ReelBrief-${VERSION}-${ARCH}.AppImage"
echo "==> Building AppImage with embedded zsync delta updates..."
ARCH="${ARCH}" "${APPIMAGETOOL}" \
  -u "${UPDATE_INFO}" \
  "${APPDIR}" \
  "${OUTPUT_APPIMAGE}"

echo "==> Created:"
echo "    ${OUTPUT_APPIMAGE}"
echo "    ${OUTPUT_APPIMAGE}.zsync"
