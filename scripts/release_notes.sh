#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
changes_only=false
[[ "${1:-}" == --changes ]] && { changes_only=true; shift; }
version=${1:?Usage: scripts/release_notes.sh [--changes] MAJOR.MINOR.PATCH [ZIP]}
notes=$(awk -v version="$version" '
  /^## / {
    if (found) exit
    if ($2 == version && $3 == "-") found = 1
    next
  }
  found { print }
  END { if (!found) exit 1 }
' CHANGELOG.md) || { echo "Missing changelog entry for $version" >&2; exit 1; }
if $changes_only; then
  printf '%s\n' "$notes"
  exit
fi
archive="Framelift-$version-macOS-arm64.zip"
zip=${2:-dist/$archive}
[[ -s "$zip" && "${zip##*/}" == "$archive" ]] || { echo "Expected a nonempty $archive" >&2; exit 1; }
digest=$(shasum -a 256 < "$zip" | awk '{print $1}')
url="https://github.com/${GITHUB_REPOSITORY:-talha90a1/framelift}/releases/download/v$version"
printf '**[Download Framelift %s for Mac](%s/%s)** · Apple Silicon · macOS 27 or later\n\n' "$version" "$url" "$archive"
printf '## What changed\n%s\n\n' "$notes"
cat .github/RELEASE_NOTES.md
printf '\nSHA-256 of the Mac ZIP\n\n`%s`\n\n' "$digest"
printf '[Download the source with dependencies and build instructions](%s/Framelift-%s-source.tar.gz)\n\n</details>\n' "$url" "$version"
