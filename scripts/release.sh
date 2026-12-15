#!/bin/bash
# Usage: scripts/release.sh 1.2.0
# Bumps VERSION, commits, tags v1.2.0 and pushes; GitHub Actions builds and publishes the release.
set -euo pipefail
cd "$(dirname "$0")/.."

NEW="${1:-}"
[[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 <major.minor.patch>" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first." >&2; exit 1; }
git rev-parse -q --verify "refs/tags/v$NEW" >/dev/null && { echo "Tag v$NEW already exists." >&2; exit 1; }

echo "$NEW" > VERSION
git add VERSION
git commit -q -m "Release v$NEW"
git tag "v$NEW"
git push origin HEAD "v$NEW"
echo "Pushed v$NEW. Track the build at https://github.com/ankittanwar456/MacDiskScanner/actions"
