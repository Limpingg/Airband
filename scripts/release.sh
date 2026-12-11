#!/usr/bin/env bash
# Builds a downloadable release on this Mac and publishes it to GitHub.
#
# Usage: ./scripts/release.sh v1.3.0
#
# 1. Builds Airband.app with RELEASE_BUILD=1 (no source path, so the updater stays off)
#    and packages dist/Airband.dmg and dist/Airband.zip. Stops here if the build fails.
# 2. Moves main forward to this commit (fast forward only), tags it and pushes both.
# 3. Creates the GitHub release with .github/release-notes/<tag>.md and both files attached.
# 4. Rebuilds and reinstalls your own copy from source, so your updater keeps working.
#
# Needs: the gh tool signed in (gh auth login).
set -euo pipefail

cd "$(dirname "$0")/.."

say() { printf '\n==> %s\n' "$1"; }
fail() { printf '\nerror: %s\n' "$1" >&2; exit 1; }

tag="${1:-}"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "give a version tag like v1.3.0"
command -v gh >/dev/null || fail "install GitHub's tool first: brew install gh && gh auth login"
gh auth status >/dev/null 2>&1 || fail "sign in first: gh auth login"
[[ -z "$(git status --porcelain)" ]] || fail "you have uncommitted changes. Commit or stash them first."
git rev-parse -q --verify "refs/tags/${tag}" >/dev/null && fail "tag ${tag} already exists"

notes=".github/release-notes/${tag}.md"
[[ -f "$notes" ]] || fail "missing release notes at ${notes}"

# Releases must carry your signing certificate. Downloaded copies only accept updates signed
# with the same one, and it keeps macOS from asking for the microphone again after each update.
say "Checking the signing certificate"
./scripts/setup-signing.sh

say "Building the release app"
# Tag locally first so the app's version reads ${tag#v}, not a dev build number.
# If anything fails before the tag is pushed, the local tag is removed again.
git tag "$tag"
tag_pushed=0
trap '[[ "$tag_pushed" == "1" ]] || git tag -d "$tag" >/dev/null 2>&1 || true' EXIT
RELEASE_BUILD=1 ./scripts/build-app.sh
codesign -d -r- dist/Airband.app 2>/dev/null | grep -q "certificate" \
    || fail "the release build isn't signed with your certificate. Run ./scripts/setup-signing.sh and try again."

say "Packaging"
./scripts/make-dmg.sh
rm -f dist/Airband.zip
ditto -c -k --keepParent dist/Airband.app dist/Airband.zip

say "Publishing ${tag}"
git fetch -q origin main
git merge-base --is-ancestor origin/main HEAD || fail "this commit doesn't build on top of main; can't fast forward"
git push origin "HEAD:main"
git push origin "$tag"
tag_pushed=1
gh release create "$tag" dist/Airband.dmg dist/Airband.zip \
    --title "Airband ${tag}" --notes-file "$notes" --verify-tag

say "Switching this folder to main"
current="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$current" != "main" ]]; then
    git checkout -q main
    git merge -q --ff-only origin/main 2>/dev/null || git pull -q --ff-only
fi

say "Reinstalling your copy from source"
./scripts/install.sh

echo
echo "Released: $(gh release view "$tag" --json url --jq .url)"
