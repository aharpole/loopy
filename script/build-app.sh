#!/bin/bash
# Builds Loopy.app from the SwiftPM executable.
#
#   script/build-app.sh           release build (default)
#   script/build-app.sh debug     debug build
#   script/build-app.sh release   release build
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
if [[ "$CONFIG" != "debug" && "$CONFIG" != "release" ]]; then
  echo "Usage: $0 [debug|release]" >&2
  exit 2
fi

# Command Line Tools may be selected globally even when a full Xcode install is
# available. SwiftUI's build-time macros are shipped with Xcode, so prefer that
# toolchain for this app when the active developer directory is only CLT.
if [[ -z "${DEVELOPER_DIR:-}" ]] && xcode-select -p 2>/dev/null | grep -q '/CommandLineTools$'; then
  found_xcode=0
  for candidate in \
    "/Applications/Xcode.app/Contents/Developer" \
    "/Applications/Xcode 26.app/Contents/Developer" \
    "/Applications/Xcode-beta.app/Contents/Developer"; do
    if [[ -x "$candidate/usr/bin/xcodebuild" ]]; then
      export DEVELOPER_DIR="$candidate"
      found_xcode=1
      break
    fi
  done
  if [[ "$found_xcode" -eq 0 ]]; then
    echo "Loopy needs the full Xcode toolchain for SwiftUI macros. Install Xcode or set DEVELOPER_DIR to its Contents/Developer directory." >&2
    exit 1
  fi
fi

args=(-c "$CONFIG" -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
sign=(--force --sign -)
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  args+=(--arch arm64 --arch x86_64)
  sign=(--force --sign "$SIGN_IDENTITY" --options runtime --timestamp)
fi
swift build "${args[@]}"
bin=$(swift build "${args[@]}" --show-bin-path)
sparkle=.build/artifacts/sparkle/Sparkle
mkdir -p build
tmp=$(mktemp -d build/stage.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/Loopy.app"
contents="$app/Contents"
mkdir -p "$contents"/{MacOS,Resources,Frameworks}
xcrun actool Resources/Loopy.icon --compile "$contents/Resources" \
  --platform macosx --minimum-deployment-target 13.0 --app-icon Loopy \
  --output-partial-info-plist "$tmp/icon.plist" --output-format human-readable-text
for key in CFBundleIconFile CFBundleIconName; do
  [[ $(plutil -extract "$key" raw "$tmp/icon.plist") == "$(plutil -extract "$key" raw Resources/Info.plist)" ]]
done
cp Resources/Info.plist "$contents"
cp "$bin/Loopy" "$contents/MacOS/"
cp "$sparkle/LICENSE" "$contents/Resources/Sparkle-LICENSE.txt"
framework="$contents/Frameworks/Sparkle.framework"
ditto "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$framework"
version="$framework/Versions/B"
for component in "$version"/XPCServices/*.xpc "$version/Autoupdate" "$version/Updater.app" "$framework" "$app"; do
  codesign "${sign[@]}" "$component"
done
codesign --verify --deep --strict "$app"
rm -rf build/Loopy.app
mv "$app" build/
