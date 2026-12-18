#!/bin/sh
# Fail when a tracked image sits outside the asset folders.
# PR screenshots go to /tmp and attach with gh --attach. See AGENTS.md.
set -eu
cd "$(git rev-parse --show-toplevel)"
bad=$(git ls-files -- '*.png' '*.jpg' '*.jpeg' \
  | grep -v '^Habla/Assets\.xcassets/' \
  | grep -v '^Habla/AppIcon\.icon/' \
  | grep -v '^Marketing/icon/' \
  | grep -v '^Vendor/' \
  | grep -v '^docs/images/' || true)
if [ -n "$bad" ]; then
  echo "Tracked images outside the asset folders:" >&2
  echo "$bad" >&2
  echo "Move PR screenshots to /tmp and attach them. Do not commit them." >&2
  exit 1
fi
echo "OK: no tracked screenshots."
