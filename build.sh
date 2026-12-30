#!/bin/sh
# Builds "build/Halo AQI.app" with the Swift compiler from Xcode or the Command Line Tools. No Xcode project needed.
# UNIVERSAL=1 builds one app carrying both slices, Apple silicon and Intel; make-dmg.sh sets it for the DMG.
set -e
cd "$(dirname "$0")"
APP="build/Halo AQI.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
BIN="$APP/Contents/MacOS/HaloAQIMenu"
if [ "$UNIVERSAL" = "1" ]; then
  # One binary for both kinds of Mac. The macOS SDK can cross-compile either way, so this works on an Apple silicon
  # Mac and on an Intel one, and the DMG comes out the same whichever machine built it.
  mkdir -p build/slices
  for ARCH in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$ARCH-apple-macos13.0" \
      Sources/Logic.swift Sources/main.swift \
      -o "build/slices/HaloAQIMenu-$ARCH"
  done
  lipo -create -output "$BIN" build/slices/HaloAQIMenu-arm64 build/slices/HaloAQIMenu-x86_64
  lipo -archs "$BIN" | sed 's/^/Architectures: /'
else
  ARCH="$(uname -m)"
  swiftc -O -swift-version 5 -target "$ARCH-apple-macos13.0" \
    Sources/Logic.swift Sources/main.swift \
    -o "$BIN"
fi
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Signing. Default is an ad-hoc signature: no certificate, no account, and not notarised. It is for running your own build on your own Mac.
# Ad-hoc code is identified by a hash of the exact build, so macOS asks for Keychain access again after every rebuild.
# Optional: SIGN_ID=<name of a code-signing certificate in YOUR login keychain> ./build.sh
# No certificate is included or assumed. Use only a certificate that is valid for your purpose and not revoked.
# List your identities with: security find-identity -v -p codesigning
if [ -n "$SIGN_ID" ]; then
  codesign --force --deep --sign "$SIGN_ID" "$APP"
  echo "Signed with: $SIGN_ID"
else
  codesign --force --deep --sign - "$APP"
  echo "Signed ad hoc. macOS will ask for Keychain access again after each rebuild (see README: Stop the Keychain prompt)."
fi
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /Identity rule: /p'
echo "Built $APP"
echo "Run: open $APP"
