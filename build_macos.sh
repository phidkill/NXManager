#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DERIVED_DATA="$ROOT/build/native"
STAGING_DIR="$DERIVED_DATA/staging"
STAGED_APP="$STAGING_DIR/NXManager.app"
OUTPUT_DIR="$ROOT/dist"
OUTPUT_APP="$OUTPUT_DIR/NXManager.app"

cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

# AppIcon.png is the single source image; refresh the asset catalog sizes from it.
for dimension in 16 32 64 128 256 512 1024; do
  sips -z "$dimension" "$dimension" "$ROOT/NativeApp/AppIcon.png" \
    --out "$ROOT/NativeApp/Assets.xcassets/AppIcon.appiconset/icon_${dimension}.png" >/dev/null
done

mkdir -p "$OUTPUT_DIR"
rm -rf "$STAGING_DIR"
xcodebuild -project "$ROOT/NativeApp/NXManager.xcodeproj" \
  -scheme NXManager -configuration Release -sdk macosx \
  -derivedDataPath "$DERIVED_DATA" \
  CONFIGURATION_BUILD_DIR="$STAGING_DIR" \
  CODE_SIGNING_ALLOWED=NO build

mkdir -p "$STAGED_APP/Contents/Resources"
xcrun actool --compile "$STAGED_APP/Contents/Resources" \
  --platform macosx --minimum-deployment-target 14.0 \
  --app-icon AppIcon --target-device mac --output-format human-readable-text \
  --output-partial-info-plist "$DERIVED_DATA/AppIconInfo.plist" \
  "$ROOT/NativeApp/Assets.xcassets"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' \
  -c 'Add :CFBundleIconName string AppIcon' \
  "$STAGED_APP/Contents/Info.plist"
codesign --force --deep --sign - "$STAGED_APP"

rm -rf "$OUTPUT_APP"
mv "$STAGED_APP" "$OUTPUT_APP"
rm -rf "$DERIVED_DATA/Build/Products/Release"
echo "Application created: $OUTPUT_APP"
