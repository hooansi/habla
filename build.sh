#!/bin/bash
# Build the fork in Release configuration. Do not use the Xcode UI for this build.
# Do not use a Debug build for daily use: it has testability on, no optimization,
# and the DEBUG compilation condition (for example the HABLA_SHOOT mode).
#
# Identity of the fork:
# - PRODUCT_BUNDLE_IDENTIFIER sets the bundle ID of the fork.
# - The finished app gets a new signature with the local Apple Development
#   certificate. Its designated requirement (bundle ID + certificate) does not
#   change at a rebuild, so macOS keeps the TCC permissions (Microphone,
#   Accessibility). Do not ship a build with ad-hoc signing ("-") for daily
#   use: the code hash changes at every build and macOS drops the permissions.
# - Xcode cannot create a Mac Development certificate from the command line,
#   so the build itself uses the ad-hoc identity of the project and this
#   script re-signs the product with the hardened runtime. Do not remove the
#   re-sign step.
# - The Release "Bundle AI models" phase copies two model files and one
#   Core ML encoder folder from
#   ~/Library/Application Support/Habla-bundled-models/ (or legacy
#   YapToText-bundled-models/) into the app:
#   ggml-large-v3-turbo-q5_0.bin, ggml-large-v3-turbo-encoder.mlmodelc,
#   and Phi-3.5-mini-instruct-Q4_K_M.gguf.
#   Keep those items in that folder. Without the models the build warns, the
#   app ships with no model, and the first dictation fails. Without the
#   encoder folder the build warns and transcription uses the slow encoder.
#   Verify a staged file with: shasum -a 256 <file>
#   (compare FORK.md / ModelCatalog.swift).
#
# Install: run `./build.sh --install`. It builds, signs, verifies, then
# replaces /Applications/Habla.app as a whole and verifies the installed
# copy. Do not copy a plain xcodebuild product to /Applications. A plain
# product keeps the ad-hoc signature ("-"). Its designated requirement
# holds the code hash. The hash changes at every build. macOS then drops
# the Microphone and system audio grants at the next install, and the
# prompts return. Do not merge-copy over the old app either (`cp -R`
# into an existing bundle). Stale files break the sealed resources.
# The install step removes the old app first. It copies with ditto.
set -euo pipefail
cd "$(dirname "$0")"

CONFIGURATION="Release"
APP_NAME="Habla"
EXPECTED_ID="com.whoansi.habla"
EXPECTED_TEAM="WNKA29C7J3"
SIGN_IDENTITY="AF507C74BF2B2E80EEE0D9116722D721F210DEB1" # Apple Development: juan.goncalves@hey.com (32N5MNV6WA)

INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    # Debug gets the same stable-certificate re-sign as Release. Signed
    # ad-hoc, its designated requirement is the code hash, the hash
    # changes at every rebuild, and TCC drops its grants each time.
    --debug-install) CONFIGURATION="Debug"; APP_NAME="Habla Debug"; EXPECTED_ID="com.whoansi.habla.debug"; INSTALL=1 ;;
    *) echo "Usage: ./build.sh [--install|--debug-install]"; exit 2 ;;
  esac
done
APP="build/Build/Products/$CONFIGURATION/$APP_NAME.app"
INSTALL_APP="/Applications/$APP_NAME.app"

# Fail unless the app has the stable certificate identity. Print the
# designated requirement so each install shows the identity TCC keeps.
verify_signed_app() {
  local app="$1"
  codesign --verify --deep --strict "$app"
  local info
  info="$(codesign -dvv "$app" 2>&1)"
  if echo "$info" | grep -q "adhoc"; then
    echo "FATAL: $app has an ad-hoc signature. TCC grants will not persist." >&2
    exit 1
  fi
  echo "$info" | grep -q "Identifier=$EXPECTED_ID"
  echo "$info" | grep -q "TeamIdentifier=$EXPECTED_TEAM"
  echo "Designated requirement: $(codesign -d -r- "$app" 2>&1 | tail -n 1 | sed 's/^designated => //')"
}

eval "$(Scripts/stamp-version.sh --print)"

xcodebuild \
  -project Habla.xcodeproj \
  -scheme Habla \
  -configuration "$CONFIGURATION" \
  -derivedDataPath build \
  build \
  PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_ID" \
  MARKETING_VERSION="$FORK_VERSION" \
  CURRENT_PROJECT_VERSION="$FORK_BUILD" \
  CODE_SIGN_IDENTITY="-"

# Re-sign the whole bundle with the stable certificate. Keep the entitlements
# of the project. Keep the hardened runtime. No timestamp server: the build
# must not call the network.
codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" \
  --entitlements Habla.entitlements "$APP"
codesign --verify --deep --strict "$APP"

verify_signed_app "$APP"

echo "Built and signed: $APP"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|TeamIdentifier|Authority|flags" || true

if [ "$INSTALL" = 1 ]; then
  if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    osascript -e "tell application id \"$EXPECTED_ID\" to quit" >/dev/null 2>&1 || true
    sleep 2
  fi
  rm -rf "$INSTALL_APP"
  ditto "$APP" "$INSTALL_APP"
  verify_signed_app "$INSTALL_APP"
  echo "Installed and verified: $INSTALL_APP"
fi
