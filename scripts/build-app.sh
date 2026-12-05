#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="FeedbackRecorder"
APP_BUNDLE="$HOME/Applications/${APP_NAME}.app"
LOCAL_BIN_DIR="$HOME/.local/bin"
MODELS_DIR="$HOME/Library/Application Support/FeedbackRecorder/models"
MODEL_FILE="$MODELS_DIR/ggml-base.en.bin"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"

echo "==> Building FeedbackRecorder (release)..."
cd "$REPO_ROOT"
swift build -c release

BUILD_BIN_DIR="$(swift build -c release --show-bin-path)"
APP_BINARY="$BUILD_BIN_DIR/FeedbackRecorderApp"
CLI_BINARY="$BUILD_BIN_DIR/feedback-process"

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

cp "$APP_BINARY" "$APP_BUNDLE/Contents/MacOS/FeedbackRecorderApp"
chmod +x "$APP_BUNDLE/Contents/MacOS/FeedbackRecorderApp"
cp "$REPO_ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

echo "==> Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Installing feedback-process symlink to $LOCAL_BIN_DIR/feedback-process..."
mkdir -p "$LOCAL_BIN_DIR"
ln -sf "$CLI_BINARY" "$LOCAL_BIN_DIR/feedback-process"

echo "==> Checking Whisper model at $MODEL_FILE..."
mkdir -p "$MODELS_DIR"
if [[ ! -s "$MODEL_FILE" ]]; then
    echo "    Downloading ggml-base.en.bin (~148 MB) from Hugging Face..."
    TMP_MODEL="${MODEL_FILE}.download"
    rm -f "$TMP_MODEL"
    curl -fL --retry 3 --retry-delay 2 -o "$TMP_MODEL" "$MODEL_URL"
    mv "$TMP_MODEL" "$MODEL_FILE"
    echo "    Model downloaded to $MODEL_FILE"
else
    echo "    Model already present."
fi

echo ""
echo "Build complete!"
echo "  App:   $APP_BUNDLE"
echo "  CLI:   $LOCAL_BIN_DIR/feedback-process -> $CLI_BINARY"
echo "  Model: $MODEL_FILE"
