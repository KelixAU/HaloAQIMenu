#!/bin/sh
# Builds the public DMG: one universal app (Apple silicon and Intel), ad-hoc signed, with an
# Applications shortcut inside so the download is a drag and drop.
# Used by .github/workflows/release.yml. For a build of your own Mac only, use ./build.sh.
set -e
cd "$(dirname "$0")"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)
NAME="HaloAQIMenu-${VERSION}-build${BUILD}"

UNIVERSAL=1 bash build.sh

rm -rf dist "$NAME.dmg"
mkdir -p dist
cp -R build/HaloAQIMenu.app dist/HaloAQIMenu.app
ln -s /Applications dist/Applications
cp OPEN-ME-FIRST.txt dist/
cp LICENSE dist/

# Verify the bundle really is both architectures before it is packaged.
lipo -archs "dist/HaloAQIMenu.app/Contents/MacOS/HaloAQIMenu"

hdiutil create -volname "Halo AQI Menu" -srcfolder dist -ov -format UDZO "$NAME.dmg"
echo "Built $NAME.dmg"
