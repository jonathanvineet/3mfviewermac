#!/bin/zsh
# Builds "3MF Viewer.app" (app + Quick Look preview & thumbnail extensions).
#   ./build.sh            build into ./build
#   ./build.sh install    build, copy to /Applications and register the Quick Look extensions
set -euo pipefail
cd "${0:A:h}"

BUILD=build
APP="$BUILD/3MF Viewer.app"
SDK=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
TARGET="$ARCH-apple-macos14.0"
SHARED=(Sources/Shared/*.swift)
FLAGS=(-sdk "$SDK" -target "$TARGET" -O -swift-version 5 -whole-module-optimization)

# Signing identity: first Apple Development cert, else ad-hoc.
IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')}
[[ -z "$IDENTITY" ]] && IDENTITY="-"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/PlugIns"

build_ext() { # name sources... ; plist
  local name=$1 plist=$2; shift 2
  local dir="$APP/Contents/PlugIns/$name.appex"
  mkdir -p "$dir/Contents/MacOS"
  echo "• compiling $name"
  swiftc "${FLAGS[@]}" -module-name "$name" -application-extension -parse-as-library \
    -Xlinker -e -Xlinker _NSExtensionMain \
    "${SHARED[@]}" "$@" -o "$dir/Contents/MacOS/$name"
  cp "$plist" "$dir/Contents/Info.plist"
  codesign --force --sign "$IDENTITY" --entitlements Resources/Extension.entitlements --options runtime --timestamp=none "$dir"
}

build_ext ThreeMFPreview Resources/Preview-Info.plist Sources/Preview/*.swift
build_ext ThreeMFThumbnail Resources/Thumbnail-Info.plist Sources/Thumbnail/*.swift

echo "• compiling app"
swiftc "${FLAGS[@]}" -module-name ThreeMFViewer "${SHARED[@]}" Sources/App/*.swift -o "$APP/Contents/MacOS/ThreeMFViewer"
cp Resources/App-Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign "$IDENTITY" --entitlements Resources/App.entitlements --options runtime --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
echo "✓ built $APP (signed: $IDENTITY)"

if [[ "${1:-}" == "install" ]]; then
  DEST="/Applications/3MF Viewer.app"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREG" -f -R "$DEST"
  pluginkit -a "$DEST/Contents/PlugIns/ThreeMFPreview.appex" || true
  pluginkit -a "$DEST/Contents/PlugIns/ThreeMFThumbnail.appex" || true
  sleep 2
  pluginkit -e use -i com.elco.ThreeMFViewer.Preview || true
  pluginkit -e use -i com.elco.ThreeMFViewer.Thumbnail || true
  qlmanage -r >/dev/null 2>&1 || true
  qlmanage -r cache >/dev/null 2>&1 || true
  killall -q Finder QuickLookUIService 2>/dev/null || true
  echo "✓ installed to $DEST — select a .3mf in Finder and press Space"
fi
