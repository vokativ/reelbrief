#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="ReelBrief"
APP_BUNDLE="$HOME/Applications/${APP_NAME}.app"
LOCAL_BIN_DIR="$HOME/.local/bin"
MODELS_DIR="$HOME/Library/Application Support/ReelBrief/models"
MODEL_FILE="$MODELS_DIR/ggml-base.en.bin"
LEGACY_MODEL_FILE="$HOME/Library/Application Support/FeedbackRecorder/models/ggml-base.en.bin"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
MODEL_SHA256="a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002"
VAD_MODEL_FILE="$MODELS_DIR/ggml-silero-v5.1.2.bin"
VAD_MODEL_URL="https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin"
VAD_MODEL_SHA256="29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf"

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
if [[ -z "$SDK_VERSION" || "${SDK_VERSION%%.*}" -lt 26 ]]; then
    echo "error: building ReelBrief needs Xcode 26 (the macOS 26 SDK); found SDK '${SDK_VERSION:-none}'." >&2
    echo "       Install Xcode 26, then run: sudo xcode-select -s /Applications/Xcode.app" >&2
    echo "       The built app still runs on macOS 15 and later." >&2
    exit 1
fi
if [[ -z "${SDKROOT:-}" ]]; then
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    export SDKROOT
fi

echo "==> Building ReelBrief (release)..."
cd "$REPO_ROOT"
swift build -c release

BUILD_BIN_DIR="$(swift build -c release --show-bin-path)"
APP_BINARY="$BUILD_BIN_DIR/ReelBrief"
CLI_BINARY="$BUILD_BIN_DIR/reelbrief-process"

if [[ ! -x "$APP_BINARY" ]]; then
    echo "ERROR: Built app binary not found at $APP_BINARY" >&2
    exit 1
fi

if [[ ! -x "$CLI_BINARY" ]]; then
    echo "ERROR: Built CLI binary not found at $CLI_BINARY" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
mkdir -p "$HOME/Applications"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$APP_BINARY" "$APP_BUNDLE/Contents/MacOS/ReelBrief"
chmod +x "$APP_BUNDLE/Contents/MacOS/ReelBrief"
cp "$REPO_ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$REPO_ROOT/LICENSE" "$REPO_ROOT/NOTICE" "$APP_BUNDLE/Contents/Resources/"

if [[ ! -d "$REPO_ROOT/Resources/Sounds" ]]; then
    echo "==> Generating UI sounds..."
    python3 "$REPO_ROOT/scripts/generate-sounds.py" "$REPO_ROOT/Resources/Sounds"
fi
rm -rf "$APP_BUNDLE/Contents/Resources/Sounds"
cp -R "$REPO_ROOT/Resources/Sounds" "$APP_BUNDLE/Contents/Resources/Sounds"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

ICON_PNG="$REPO_ROOT/Resources/AppIcon.png"
ICON_ICNS="$REPO_ROOT/Resources/AppIcon.icns"
if [[ -f "$ICON_PNG" ]]; then
    echo "==> Generating AppIcon.icns from Resources/AppIcon.png..."
    ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"
    sips -z 16 16     "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16.png"      >/dev/null
    sips -z 32 32     "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16@2x.png"   >/dev/null
    sips -z 32 32     "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32.png"      >/dev/null
    sips -z 64 64     "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32@2x.png"   >/dev/null
    sips -z 128 128   "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128.png"    >/dev/null
    sips -z 256 256   "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
    sips -z 256 256   "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256.png"    >/dev/null
    sips -z 512 512   "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
    sips -z 512 512   "$ICON_PNG" --out "$ICONSET_DIR/icon_512x512.png"    >/dev/null
    sips -z 1024 1024 "$ICON_PNG" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$ICONSET_DIR" -o "$ICON_ICNS"
    rm -rf "$(dirname "$ICONSET_DIR")"
fi

if [[ -f "$ICON_ICNS" ]]; then
    cp "$ICON_ICNS" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc signing makes macOS treat every rebuild as a NEW app: Screen Recording and Microphone
# permissions are lost each time (and stale "ReelBrief" entries pile up in System Settings).
# For day-to-day development, sign with your own certificate once:
#   security find-identity -v -p codesigning
#   mkdir -p .local && echo "Apple Development: Your Name (TEAMID)" > .local/signing-identity
if [[ -z "${SIGN_IDENTITY:-}" && -f "$REPO_ROOT/.local/signing-identity" ]]; then
    SIGN_IDENTITY="$(head -n1 "$REPO_ROOT/.local/signing-identity")"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ENTITLEMENTS_FILE="$REPO_ROOT/Resources/ReelBrief.entitlements"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "==> Ad-hoc signing $APP_BUNDLE (permissions reset on every rebuild — see .local/signing-identity above)..."
    codesign --force --deep --sign - "$APP_BUNDLE"
else
    echo "==> Signing $APP_BUNDLE with \"$SIGN_IDENTITY\" + Hardened Runtime..."
    codesign --force --deep --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS_FILE" \
        --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Installing reelbrief-process symlink to $LOCAL_BIN_DIR/reelbrief-process..."
mkdir -p "$LOCAL_BIN_DIR"
ln -sf "$CLI_BINARY" "$LOCAL_BIN_DIR/reelbrief-process"

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [[ "$MACOS_MAJOR" -ge 26 && "${REELBRIEF_FORCE_WHISPER_MODEL:-0}" != "1" ]]; then
    echo "==> macOS $MACOS_MAJOR has built-in speech recognition: skipping the Whisper model download."
    MODEL_SUMMARY="not needed (built-in Apple speech; set REELBRIEF_FORCE_WHISPER_MODEL=1 to download anyway)"
else
    echo "==> Checking Whisper model at $MODEL_FILE..."
    mkdir -p "$MODELS_DIR"
    if [[ ! -s "$MODEL_FILE" ]]; then
        if [[ -s "$LEGACY_MODEL_FILE" ]]; then
            echo "    Migrating existing Whisper model from $LEGACY_MODEL_FILE..."
            cp "$LEGACY_MODEL_FILE" "$MODEL_FILE"
        else
            echo "    Downloading ggml-base.en.bin (~148 MB) from Hugging Face..."
            TMP_MODEL="${MODEL_FILE}.download"
            rm -f "$TMP_MODEL"
            curl -fL --retry 3 --retry-delay 2 -o "$TMP_MODEL" "$MODEL_URL"
            if [[ "$(shasum -a 256 "$TMP_MODEL" | cut -d' ' -f1)" != "$MODEL_SHA256" ]]; then
                rm -f "$TMP_MODEL"
                echo "error: the downloaded ggml-base.en.bin did not match its expected SHA-256; it was discarded." >&2
                echo "       Run this script again to retry the download." >&2
                exit 1
            fi
            mv "$TMP_MODEL" "$MODEL_FILE"
            echo "    Model downloaded to $MODEL_FILE"
        fi
    else
        echo "    Model already present."
    fi

    # Small silence detector (<1 MB) for accurate word timing. Optional: a failure only warns.
    if [[ ! -s "$VAD_MODEL_FILE" ]]; then
        echo "    Downloading the silence detector (~1 MB) from Hugging Face..."
        TMP_VAD="${VAD_MODEL_FILE}.download"
        rm -f "$TMP_VAD"
        if curl -fL --retry 3 --retry-delay 2 -o "$TMP_VAD" "$VAD_MODEL_URL" \
            && [[ "$(shasum -a 256 "$TMP_VAD" | cut -d' ' -f1)" == "$VAD_MODEL_SHA256" ]]; then
            mv "$TMP_VAD" "$VAD_MODEL_FILE"
            echo "    Silence detector downloaded to $VAD_MODEL_FILE"
        else
            rm -f "$TMP_VAD"
            echo "    warning: could not download the silence detector; word timing may be less exact." >&2
        fi
    else
        echo "    Silence detector already present."
    fi
    MODEL_SUMMARY="$MODEL_FILE"
fi

echo ""
echo "Build complete!"
echo "  App:    $APP_BUNDLE"
echo "  CLI:    $LOCAL_BIN_DIR/reelbrief-process -> $CLI_BINARY"
echo "  Speech: $MODEL_SUMMARY"
