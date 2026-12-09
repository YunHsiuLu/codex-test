#!/bin/zsh
set -eu
cd -- "${0:A:h}"
SOURCE_DIR="$PWD"
PROJECT_DIR="${SOURCE_DIR:h}"
WORKSPACE_DIR="${PROJECT_DIR:h}"
OUTPUT_DIR="${1:-$WORKSPACE_DIR}"
APP_PATH="$OUTPUT_DIR/FinanceDesk.app"
BUILD_DIR="$SOURCE_DIR/.build"
mkdir -p "$BUILD_DIR/module-cache" "$OUTPUT_DIR"
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
# Build first; do not alter a previously working app if compilation fails.
xcrun swiftc -swift-version 5 -O -parse-as-library \
  -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$BUILD_DIR/module-cache" \
  Sources/Market.swift Sources/Store.swift Sources/Views.swift Sources/App.swift \
  -o "$BUILD_DIR/FinanceDesk"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BUILD_DIR/FinanceDesk" "$APP_PATH/Contents/MacOS/FinanceDesk"
cp "$PROJECT_DIR/stocks.json" "$APP_PATH/Contents/Resources/stocks.json"
python3 - "$APP_PATH" "$PROJECT_DIR" <<'PY'
import plistlib
import sys
from pathlib import Path
app, project = sys.argv[1:]
info = {
    'CFBundleExecutable': 'FinanceDesk',
    'CFBundleIdentifier': 'tw.cksh.financedesk',
    'CFBundleName': 'Finance Desk',
    'CFBundleDisplayName': 'Finance Desk',
    'CFBundlePackageType': 'APPL',
    'CFBundleShortVersionString': '1.0.0',
    'CFBundleVersion': '1',
    'LSMinimumSystemVersion': '13.0',
    'LSUIElement': True,
    'NSHighResolutionCapable': True,
    'FinanceProjectPath': project,
}
with (Path(app) / 'Contents' / 'Info.plist').open('wb') as f:
    plistlib.dump(info, f)
PY
codesign --force --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"
print "已建立：$APP_PATH"
