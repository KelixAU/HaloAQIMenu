#!/bin/sh
# Publishes build/HaloAQI-<version>.dmg as a GitHub release on the repository the app updates itself from.
# The tag is the version the app reads, so it is taken from Info.plist, never typed by hand.
# Needs the GitHub CLI, signed in once with: gh auth login
#   ./make-dmg.sh && ./publish.sh
set -e
cd "$(dirname "$0")"

VERSION="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
TAG="v$VERSION"
DMG="build/HaloAQI-$VERSION.dmg"
REPO="KelixAU/HaloAQIMenu"

if [ ! -f "$DMG" ]; then
  echo "No $DMG yet. Run ./make-dmg.sh first."
  exit 1
fi
if ! command -v gh >/dev/null 2>&1; then
  echo "The GitHub CLI is not installed. Install it with: brew install gh"
  exit 1
fi
if ! gh auth status >/dev/null 2>&1; then
  echo "Not signed in to GitHub yet. Run: gh auth login"
  exit 1
fi

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  echo "Tag $TAG is already here."
else
  git tag -a "$TAG" -m "Halo AQI $VERSION"
fi
git push origin "$TAG"

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "Release $TAG is already up: replacing the DMG on it."
  gh release upload "$TAG" "$DMG" --repo "$REPO" --clobber
else
  gh release create "$TAG" "$DMG" --repo "$REPO" --title "Halo AQI $VERSION" --notes-file RELEASE-NOTES.md
fi

echo
gh release view "$TAG" --repo "$REPO" --json url,assets --jq '"Release: " + .url, (.assets[] | "Asset:   " + .name)'
