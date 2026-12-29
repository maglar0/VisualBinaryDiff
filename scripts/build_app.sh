#!/bin/bash
# Builds VisualBinaryDiff.app in the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
ROOT="$PWD"

# Keep SwiftPM / Clang caches inside the workspace so the build also works in
# sandboxes where the default ~/Library caches are not writable.
mkdir -p "$ROOT/.build/clang-cache" "$ROOT/.build/swift-cache" "$ROOT/.build/tmp"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$ROOT/.build/clang-cache}"
export SWIFT_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$ROOT/.build/swift-cache}"
export TMPDIR="$ROOT/.build/tmp"

if [ -n "${VBD_TRIPLE:-}" ]; then
    # Optional cross-compilation (used by CI to build an Apple Silicon app
    # from an Intel macOS runner).
    swift build --disable-sandbox -c "$CONFIG" --triple "$VBD_TRIPLE"
    BIN_DIR="$(swift build --disable-sandbox -c "$CONFIG" --triple "$VBD_TRIPLE" --show-bin-path)"
else
    swift build --disable-sandbox -c "$CONFIG"
    BIN_DIR="$(swift build --disable-sandbox -c "$CONFIG" --show-bin-path)"
fi
APP="$ROOT/VisualBinaryDiff.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/VisualBinaryDiff" "$APP/Contents/MacOS/VisualBinaryDiff"

if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>VisualBinaryDiff</string>
    <key>CFBundleIdentifier</key>
    <string>local.visualbinarydiff</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Visual Binary Diff</string>
    <key>CFBundleDisplayName</key>
    <string>Visual Binary Diff</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

# Ad-hoc sign so macOS is happy launching the freshly built bundle locally.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP ($CONFIG)"
