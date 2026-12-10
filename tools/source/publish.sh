#!/bin/bash
# Runs on Linux after the IPA and test jobs: creates the GitHub Release and updates the Flarestore source
# on the `source` branch (served raw; a branch of its own so updating it never starts another build).
# usage: publish.sh <version> <build>   (env: GH_TOKEN, GITHUB_REPOSITORY)
set -euo pipefail
VERSION="$1"; BUILD="$2"
REPO="${GITHUB_REPOSITORY:-Diam0ndNEX/NexUtility}"
TAG="v$VERSION"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

# Release notes: newest CHANGELOG entry, then the commits since the last release.
NOTES="$(mktemp)"
python3 - "$NOTES" <<'PY'
import re, sys
try:
    text = open("docs/CHANGELOG.md", encoding="utf-8").read()
    m = re.search(r"^## .*?$\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    entry = m.group(1).strip() if m else ""
except OSError:
    entry = ""
open(sys.argv[1], "w", encoding="utf-8").write(entry)
PY
PREV="$(gh release list -R "$REPO" --limit 1 --json tagName -q '.[0].tagName' 2>/dev/null || true)"
{
  if [ -s "$NOTES" ]; then echo; fi
  if [ -n "$PREV" ] && git rev-parse -q --verify "refs/tags/$PREV" >/dev/null 2>&1; then
    git log --no-merges --format='- %s' "$PREV..HEAD" | head -30
  else
    git log --no-merges --format='- %s' -n 10
  fi
} >> "$NOTES"
cat "$NOTES"

gh release create "$TAG" NexUtility.ipa NexUtility-Check.ipa -R "$REPO" --target "${GITHUB_SHA:-main}" \
  --title "NexUtility $VERSION" --notes-file "$NOTES" --latest
echo "release $TAG created"

size() { stat -c%s "$1" 2>/dev/null || stat -f%z "$1"; }
WORK="$(mktemp -d)"
git config --global user.name "github-actions[bot]"
git config --global user.email "41898282+github-actions[bot]@users.noreply.github.com"
if git ls-remote --exit-code --heads origin source >/dev/null 2>&1; then
  git fetch -q --depth 1 origin source
  git worktree add -q "$WORK/src" FETCH_HEAD
  (cd "$WORK/src" && git checkout -q -B source)
else
  git worktree add -q --detach "$WORK/src"
  (cd "$WORK/src" && git checkout -q --orphan source && git rm -rqf . >/dev/null 2>&1 || true)
fi
python3 tools/source/update_source.py "$WORK/src/source.json" "$REPO" "$VERSION" "$BUILD" "$TAG" \
  "$(size NexUtility.ipa)" "$(size NexUtility-Check.ipa)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$NOTES"
cp docs/icon.png "$WORK/src/icon.png"
cat > "$WORK/src/README.md" <<MD
# NexUtility Flarestore source

Add this URL in Flarestore (Sources › +):

    https://raw.githubusercontent.com/$REPO/source/source.json

CI rewrites this branch after every build of main. Don't edit it by hand.
MD
gh release upload "$TAG" "$WORK/src/source.json" -R "$REPO" --clobber || true
cd "$WORK/src"
git add -A
git commit -qm "NexUtility $VERSION ($BUILD)"
git push -q origin HEAD:source
echo "source branch updated: https://raw.githubusercontent.com/$REPO/source/source.json"
