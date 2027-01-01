#!/usr/bin/env bash
# Move engine/ to LightCraft's newest stable release, and the bridge's Cargo.lock with it. Does nothing when there is no newer one.
#   update-engine.sh [tag]    prints the tag when it moved
set -euo pipefail
cd "$(dirname "$0")/.."
stable='^v[0-9]+\.[0-9]+\.[0-9]+$'
tag=${1:-$(git ls-remote --tags --refs https://github.com/storytold/lightcraft 'v*' | sed 's#.*refs/tags/##' | grep -E "$stable" | sort -V | tail -1)}
[ -n "$tag" ] || { echo "no release found" >&2; exit 1; }
[ "$(git -C engine rev-parse --is-shallow-repository)" = false ] || git -C engine fetch -q --filter=blob:none --unshallow origin
git -C engine fetch -q --filter=blob:none origin "+refs/heads/main:refs/remotes/origin/main" "+refs/tags/v*:refs/tags/v*"

# Never back. Releases are on branches of their own, so one release is compared with another by its number, and a commit of
# main with a release by where the release left main.
now=$(git -C engine tag --points-at HEAD | grep -E "$stable" | sort -V | tail -1 || true)
if [ -n "$now" ]; then
  [ "$now" != "$tag" ] && [ "$(printf '%s\n' "$now" "$tag" | sort -V | tail -1)" = "$tag" ] && newer=yes || newer=no
else
  left=$(git -C engine merge-base "$tag^{commit}" origin/main)
  git -C engine merge-base --is-ancestor "$left" HEAD && newer=no || newer=yes
fi
[ $newer = yes ] || { echo "engine/ is not older than $tag" >&2; exit 0; }

git -C engine checkout -q "$tag"
# (the README says which LightCraft this is)
TAG=$tag perl -pi -e 's{<!-- engine -->.*?<!-- /engine -->}{"<!-- engine -->LightCraft " . substr($ENV{TAG}, 1) . " ([release](https://github.com/storytold/lightcraft/releases/tag/$ENV{TAG}))<!-- /engine -->"}e' README.md
# (when the bridge does not even resolve on it, the tests say so)
scripts/sync-lock.sh >&2 || echo "the bridge does not resolve on $tag" >&2
echo "$tag"
