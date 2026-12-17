#!/bin/bash
# Use a private local remote so these tests never update a real release.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git init -q --bare "$work/remote.git"
git init -q -b master "$work/server"
cp -R scripts "$work/server/"
cd "$work/server"
git remote add origin "$work/remote.git"
git config user.name tester
git config user.email tester@example.org
echo 0.1.0 > VERSION
git add VERSION scripts
git commit -qm initial
git tag v1.0.0
git push -q origin master v1.0.0
export GITHUB_SHA GITHUB_REF=refs/heads/master GITHUB_OUTPUT="$work/output"
export GITHUB_ACTOR=tester GITHUB_ACTOR_ID=123 GITHUB_RUN_ID=42
GITHUB_SHA=$(git rev-parse HEAD)
git checkout -q --detach
version=$(python3 scripts/next-version.py minor)
test "$version" = 1.1.0
scripts/release-tag "$version"
commit=$(git rev-parse HEAD)
test "$(git --git-dir="$work/remote.git" rev-parse master)" = "$commit"
test "$(git --git-dir="$work/remote.git" rev-parse 'v1.1.0^{commit}')" = "$commit"
test "$(git diff --name-only HEAD^ HEAD)" = VERSION
test "$(cat VERSION)" = 1.1.0
git checkout -q --detach "$GITHUB_SHA"
scripts/release-tag "$version"
test "$(tail -1 "$GITHUB_OUTPUT")" = "commit=$commit"
if GITHUB_RUN_ID=43 scripts/release-tag "$version"; then exit 1; fi
if scripts/release-tag 1.2.0; then exit 1; fi
test -z "$(git ls-remote origin refs/tags/v1.2.0)"
echo 'PASS atomic release, retry and stale build checks'
