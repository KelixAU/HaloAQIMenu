#!/bin/sh
# Publishes this folder to github.com/KelixAU/HaloAQIMenu and tags v1.3.3, which makes GitHub build the DMG and
# publish the release. Works the first time and every time after: if the repository is already there, this version
# is added on top of the published history, so the releases stay in one piece. Safe to run twice.
set -e
cd "$(dirname "$0")"
REPO="KelixAU/HaloAQIMenu"
TAG="v1.3.3"
VERSION="1.3.3"
DESC="A macOS menu-bar AQI app: a ring, a trend arrow, a 24-hour chart and air quality alerts. Reads IQAir or WAQI."

need() { command -v "$1" >/dev/null 2>&1 || { echo "Missing $1. $2"; exit 1; }; }
need git "Install Apple's command line tools: xcode-select --install"
need gh  "Install GitHub's command line tool with:  brew install gh"

if ! gh auth status >/dev/null 2>&1; then
  echo "You are not signed in to GitHub yet. Run:  gh auth login"
  echo "Choose GitHub.com, HTTPS, and log in through the browser. Then run this again."
  exit 1
fi

LOGIN="$(gh api user --jq .login)"
echo "Signed in to GitHub as $LOGIN"

EXISTING=0
if gh repo view "$REPO" >/dev/null 2>&1; then
  EXISTING=1
fi

if [ ! -d .git ]; then
  git init -q
fi
git branch -M main
git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$REPO.git"

if [ "$EXISTING" = "1" ]; then
  echo "Repository $REPO is already there: adding $VERSION on top of the published version."
  if ! git fetch -q origin main; then
    echo "Could not read the published history from $REPO."
    echo "Check your connection, then run this again."
    exit 1
  fi
  git reset -q --mixed FETCH_HEAD
else
  echo "Creating repository $REPO."
fi

git add -A
if git diff --cached --quiet; then
  echo "Nothing new to commit."
else
  git -c user.name="$LOGIN" -c user.email="$LOGIN@users.noreply.github.com" commit -qm "Halo AQI Menu $VERSION"
fi

if [ "$EXISTING" = "1" ]; then
  git push origin main
else
  gh repo create "$REPO" --public --source=. --remote=origin --push --description "$DESC"
  gh repo edit "$REPO" --add-topic macos --add-topic air-quality --add-topic swift --add-topic menu-bar >/dev/null 2>&1 || true
fi

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  echo "Tag $TAG already exists locally."
else
  git tag -a "$TAG" -m "Halo AQI Menu $VERSION"
fi
git push origin "$TAG"

echo
echo "Pushed. GitHub is building the DMG now, which takes a few minutes:"
echo "  https://github.com/$REPO/actions"
echo "When it finishes, the release with the DMG is here:"
echo "  https://github.com/$REPO/releases/tag/$TAG"
echo "The 1.3.1 app already installed will offer this version by itself within a day, or straight away from its menu."
