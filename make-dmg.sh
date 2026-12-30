#!/bin/sh
# Builds Halo AQI for both kinds of Mac and packs it into a DMG to attach to a GitHub release.
# macOS only, with the Xcode command line tools installed: it uses swiftc, lipo, codesign and hdiutil.
#   ./make-dmg.sh
# Result: build/HaloAQI-<version>.dmg
set -e
cd "$(dirname "$0")"

VERSION="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
BUILD="$(plutil -extract CFBundleVersion raw Info.plist)"
if [ -z "$VERSION" ]; then
  echo "Could not read the version out of Info.plist."
  exit 1
fi
DMG="build/HaloAQI-$VERSION.dmg"
APP="build/Halo AQI.app"

echo "Building Halo AQI $VERSION (build $BUILD), Apple silicon and Intel..."
UNIVERSAL=1 sh build.sh

if [ ! -d "$APP" ]; then
  echo "build.sh did not produce \"$APP\"."
  exit 1
fi
ARCHS="$(lipo -archs "$APP/Contents/MacOS/HaloAQIMenu")"
case "$ARCHS" in
  *arm64*) ;;
  *) echo "The app has no arm64 slice, only: $ARCHS"; exit 1 ;;
esac
case "$ARCHS" in
  *x86_64*) ;;
  *) echo "The app has no x86_64 slice, only: $ARCHS"; exit 1 ;;
esac
echo "Architectures: $ARCHS"

# The app has to sit at the top of the volume, not inside a folder: the app's own updater mounts the DMG and takes
# the first .app it finds at the root.
STAGE="build/dmg"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp OPEN-ME-FIRST.txt "$STAGE/"

rm -f "$DMG"
echo "Writing $DMG..."
hdiutil create -volname "Halo AQI $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
hdiutil verify "$DMG"
rm -rf "$STAGE"

echo
echo "Made $DMG"
shasum -a 256 "$DMG"
