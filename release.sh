#!/bin/zsh
# Builds VNC Launcher on this Mac and publishes it as a GitHub release.
#
#   ./release.sh 1.2.0            tag v1.2.0, build, upload
#   ./release.sh 1.2.0 --dry-run  build and zip only; no tag, no upload
#
# Needs: a clean working tree on main that matches origin/main, and `gh auth login`.
set -e
cd "${0:A:h}"

VERSION="$1"
DRY_RUN=0
[[ "$2" == "--dry-run" ]] && DRY_RUN=1
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "usage: ./release.sh <major.minor.patch> [--dry-run]" >&2
  exit 1
fi
TAG="v$VERSION"

fail() { echo "error: $*" >&2; exit 1; }

# --- checks -------------------------------------------------------------------
if (( ! DRY_RUN )); then
  command -v gh >/dev/null || fail "GitHub CLI not found (brew install gh)"
  gh auth status >/dev/null 2>&1 || fail "not signed in to GitHub (gh auth login)"
  [[ -z "$(git status --porcelain)" ]] || fail "working tree has uncommitted changes"
  [[ "$(git branch --show-current)" == "main" ]] || fail "not on main"
  git fetch -q origin main
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "main is not in sync with origin/main (push or pull first)"
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && fail "tag $TAG already exists"
  git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null 2>&1 && fail "tag $TAG already exists on GitHub"
fi

# --- build --------------------------------------------------------------------
VERSION="$VERSION" VNCLauncher/build.sh
APP="VNCLauncher/build/VNC Launcher.app"
ZIP="VNCLauncher/build/VNC-Launcher-$VERSION.zip"
# ditto keeps the app's code signature and attributes intact inside the zip.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
codesign --verify --deep --strict "$APP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
echo "Packaged $ZIP"
echo "SHA-256 $SHA"

if (( DRY_RUN )); then
  echo "Dry run: not tagging or uploading."
  exit 0
fi

# --- tag + release ------------------------------------------------------------
NOTES=$(mktemp)
trap 'rm -f "$NOTES"' EXIT
cat > "$NOTES" <<EOF
## Install

1. Download **VNC-Launcher-$VERSION.zip**, unzip it and move **VNC Launcher.app** to Applications.
2. The app isn't notarized by Apple, so macOS blocks it the first time. Either go to
   **System Settings → Privacy & Security** and click **Open Anyway**, or run:
   \`\`\`
   xattr -dr com.apple.quarantine "/Applications/VNC Launcher.app"
   \`\`\`

Requires macOS 13 or later and TigerVNC's \`vncviewer\` (\`brew install tiger-vnc\`).

SHA-256 of the zip: \`$SHA\`
EOF

git tag -a "$TAG" -m "VNC Launcher $VERSION"
git push -q origin "$TAG"
gh release create "$TAG" "$ZIP" --title "VNC Launcher $VERSION" --notes-file "$NOTES" --generate-notes --verify-tag
echo "Released $TAG"
