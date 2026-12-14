#!/bin/zsh
# Builds "3MF Viewer.app" (app + Quick Look preview & thumbnail extensions).
#
#   ./build.sh            build for this Mac into ./build
#   ./build.sh install    build, copy to /Applications and register the Quick Look extensions
#   ./build.sh dist       universal (Apple Silicon + Intel) release build -> build/3MF-Viewer-<version>.dmg
#
# Release signing (dist):
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)"   sign with a Developer ID certificate
#   NOTARY_PROFILE=<profile>                                   also notarize + staple, using a profile made with
#                                                              `xcrun notarytool store-credentials <profile>`
#   With no DEVELOPER_ID the release is ad-hoc signed (works, but users must click "Open Anyway" once).
set -euo pipefail
cd "${0:A:h}"

MODE=${1:-}
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/App-Info.plist)
BUILD=build
APP="$BUILD/3MF Viewer.app"
SDK=$(xcrun --show-sdk-path --sdk macosx)
MIN_OS=12.0
SHARED=(Sources/Shared/*.swift)

if [[ "$MODE" == "dist" ]]; then
  ARCHS=(arm64 x86_64)
  if [[ -n "${DEVELOPER_ID:-}" ]]; then IDENTITY="$DEVELOPER_ID"; else IDENTITY="-"; fi
else
  ARCHS=($(uname -m))
  # Local builds: first Apple Development cert, else ad-hoc.
  IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')}
  [[ -z "$IDENTITY" ]] && IDENTITY="-"
fi

SIGN_FLAGS=(--force --sign "$IDENTITY" --options runtime)
if [[ "$IDENTITY" == Developer\ ID* ]]; then SIGN_FLAGS+=(--timestamp); else SIGN_FLAGS+=(--timestamp=none); fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/PlugIns" "$BUILD/obj"

# compile <output> <module> <extra swiftc flags...> -- <sources...>  (one slice per arch, then lipo)
compile() {
  local out=$1 module=$2; shift 2
  local flags=() srcs=() seen=0
  for a in "$@"; do
    if [[ "$a" == "--" ]]; then seen=1; elif (( seen )); then srcs+=("$a"); else flags+=("$a"); fi
  done
  local slices=()
  for arch in $ARCHS; do
    local slice="$BUILD/obj/$module-$arch"
    swiftc -sdk "$SDK" -target "$arch-apple-macos$MIN_OS" -O -swift-version 5 -whole-module-optimization \
      -module-name "$module" "${flags[@]}" "${srcs[@]}" -o "$slice"
    slices+=("$slice")
  done
  lipo -create "${slices[@]}" -output "$out"
}

build_ext() { # name plist sources...
  local name=$1 plist=$2; shift 2
  local dir="$APP/Contents/PlugIns/$name.appex"
  mkdir -p "$dir/Contents/MacOS"
  echo "• compiling $name ($ARCHS)"
  compile "$dir/Contents/MacOS/$name" "$name" -application-extension -parse-as-library \
    -Xlinker -e -Xlinker _NSExtensionMain -- "${SHARED[@]}" "$@"
  cp "$plist" "$dir/Contents/Info.plist"
  codesign "${SIGN_FLAGS[@]}" --entitlements Resources/Extension.entitlements "$dir"
}

build_ext ThreeMFPreview Resources/Preview-Info.plist Sources/Preview/*.swift
build_ext ThreeMFThumbnail Resources/Thumbnail-Info.plist Sources/Thumbnail/*.swift

echo "• compiling app ($ARCHS)"
compile "$APP/Contents/MacOS/ThreeMFViewer" ThreeMFViewer -- "${SHARED[@]}" Sources/App/*.swift
cp Resources/App-Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign "${SIGN_FLAGS[@]}" --entitlements Resources/App.entitlements "$APP"
codesign --verify --deep --strict "$APP"
rm -rf "$BUILD/obj"
echo "✓ built $APP ($ARCHS, macOS $MIN_OS+, signed: $IDENTITY)"

if [[ "$MODE" == "install" ]]; then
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

if [[ "$MODE" == "dist" ]]; then
  DMG="$BUILD/3MF-Viewer-$VERSION.dmg"
  STAGE="$BUILD/dmg"
  rm -rf "$STAGE" "$DMG"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  cp "Resources/Install Instructions.txt" "$STAGE/"
  hdiutil create -volname "3MF Viewer" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
  rm -rf "$STAGE"
  [[ "$IDENTITY" != "-" ]] && codesign --force --sign "$IDENTITY" --timestamp "$DMG"

  if [[ -n "${NOTARY_PROFILE:-}" && "$IDENTITY" != "-" ]]; then
    echo "• notarizing (this takes a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  elif [[ "$IDENTITY" == "-" ]]; then
    echo "! ad-hoc signed: users must allow it once (see Install Instructions.txt). Set DEVELOPER_ID + NOTARY_PROFILE to remove that step."
  fi
  shasum -a 256 "$DMG"
  echo "✓ $DMG"
fi
