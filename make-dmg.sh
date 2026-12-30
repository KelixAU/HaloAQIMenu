#!/bin/sh
# Builds the public DMG for "Halo AQI": one universal app (Apple silicon and Intel), ad-hoc signed, with an
# Applications shortcut inside so the download is a drag and drop.
# Used by .github/workflows/release.yml. For a build of your own Mac only, use ./build.sh.
set -e
cd "$(dirname "$0")"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)
NAME="Halo AQI-${VERSION}-build${BUILD}"

UNIVERSAL=1 bash build.sh

rm -rf dist "$NAME.dmg"
mkdir -p dist
cp -R "build/Halo AQI.app" "dist/Halo AQI.app"
ln -s /Applications dist/Applications
cp OPEN-ME-FIRST.txt dist/
cp LICENSE dist/

# The DMG is meant to run on both kinds of Mac, so check the app really carries both slices before packaging it
# rather than printing the answer and hoping. A single-architecture build stops here instead of shipping as universal.
ARCHS=$(lipo -archs "dist/Halo AQI.app/Contents/MacOS/HaloAQIMenu")
echo "Architectures: $ARCHS"
case "$ARCHS" in
  *arm64*x86_64*|*x86_64*arm64*) ;;
  *) echo "Not universal ($ARCHS): refusing to package this as the download."; exit 1 ;;
esac

hdiutil create -volname "Halo AQI" -srcfolder dist -ov -format UDZO "$NAME.dmg"
echo "Built $NAME.dmg"
