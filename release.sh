#!/bin/zsh
# Packages a release for Homebrew:
#   dist/3MF-Viewer-<version>.zip   3MF Viewer.app, universal, signed ad hoc
#   dist/3mf-viewer.rb              the cask, pointing at the GitHub release
# Usage: ./release.sh 1.0
# Then upload the zip to a GitHub release tagged v<version> and copy 3mf-viewer.rb
# into the tap repo (jonathanvineet/homebrew-tap, Casks/3mf-viewer.rb).
set -euo pipefail
cd "$(dirname "$0")"

VERSION=${1:?usage: ./release.sh <version>}
REPO=jonathanvineet/3mfviewermac

for plist in Resources/App-Info.plist Resources/Preview-Info.plist Resources/Thumbnail-Info.plist; do
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$plist"
done

./build.sh dist

STAGE=dist/stage
ZIP=dist/3MF-Viewer-$VERSION.zip
rm -rf dist
mkdir -p "$STAGE"
cp -R "build/3MF Viewer.app" "$STAGE/"
xattr -cr "$STAGE"
ditto -c -k --norsrc "$STAGE" "$ZIP"
rm -rf "$STAGE"

SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
sed -e "s/@VERSION@/$VERSION/" -e "s/@SHA256@/$SHA/" -e "s|@REPO@|$REPO|g" Packaging/3mf-viewer.rb > dist/3mf-viewer.rb

echo "built $ZIP ($SHA)"
echo "built dist/3mf-viewer.rb"
