#!/bin/bash
# Resolve the fork version from the latest semver tag (vX.Y.Z), falling back
# to the latest "## Fork vX.Y.Z" heading in CHANGELOG.md when git metadata
# is unavailable (e.g. rsync --exclude .git or a source tarball).
#
# Usage:
#   stamp-version.sh <output-header-path>   Write C #defines for Info.plist preprocessing
#   stamp-version.sh --print                Print FORK_VERSION=... and FORK_BUILD=...
set -euo pipefail

SRC="${SRCROOT:-$(cd "$(dirname "$0")/.." && pwd)}"

SHORT=""
BUILD=""
GIT_TAG=""
GIT_AHEAD=""
GIT_COMMIT=""

if command -v git >/dev/null 2>&1 && git -C "$SRC" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  DESC=$(git -C "$SRC" describe --tags --match 'v[0-9]*.[0-9]*.[0-9]*' --exclude '*-*' --long --abbrev=7 2>/dev/null || true)
  if [ -n "$DESC" ]; then
    GIT_TAG="${DESC%-*-g*}"
    REST="${DESC#"$GIT_TAG"-}"
    GIT_AHEAD="${REST%%-*}"
    GIT_COMMIT="${REST#*-g}"
    SHORT="${GIT_TAG#v}"
  else
    GIT_COMMIT=$(git -C "$SRC" rev-parse --short=7 HEAD 2>/dev/null || true)
  fi
  BUILD=$(git -C "$SRC" rev-list --count HEAD 2>/dev/null || true)
fi

if [ -z "$SHORT" ] && [ -f "$SRC/CHANGELOG.md" ]; then
  SHORT=$(sed -n 's/^## Fork v\([0-9][0-9.]*\).*/\1/p' "$SRC/CHANGELOG.md" | head -n 1)
fi

if [ -z "$SHORT" ]; then
  SHORT="${MARKETING_VERSION:-1.5.4}"
fi

if [ -z "$BUILD" ]; then
  BUILD="0"
fi

if [ "${1:-}" = "--print" ]; then
  printf 'FORK_VERSION=%s\nFORK_BUILD=%s\n' "$SHORT" "$BUILD"
  exit 0
fi

OUT="${1:-${DERIVED_FILE_DIR:?}/BuildVersion.h}"
mkdir -p "$(dirname "$OUT")"

CONTENT=$(cat <<EOF
#define HABLA_MARKETING_VERSION $SHORT
#define HABLA_BUILD_VERSION $BUILD
#define HABLA_GIT_TAG $GIT_TAG
#define HABLA_GIT_AHEAD $GIT_AHEAD
#define HABLA_GIT_COMMIT $GIT_COMMIT
EOF
)

if [ ! -f "$OUT" ] || [ "$(cat "$OUT")" != "$CONTENT" ]; then
  printf '%s\n' "$CONTENT" > "$OUT"
fi
