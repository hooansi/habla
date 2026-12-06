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
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Build/Products/Release/Habla.app"
SIGN_IDENTITY="AF507C74BF2B2E80EEE0D9116722D721F210DEB1" # Apple Development: juan.goncalves@hey.com (32N5MNV6WA)

xcodebuild \
  -project Habla.xcodeproj \
  -scheme Habla \
  -configuration Release \
  -derivedDataPath build \
  build \
  PRODUCT_BUNDLE_IDENTIFIER=com.whoansi.habla \
  CODE_SIGN_IDENTITY="-"

# Re-sign the whole bundle with the stable certificate. Keep the entitlements
# of the project. Keep the hardened runtime. No timestamp server: the build
# must not call the network.
codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" \
  --entitlements Habla.entitlements "$APP"
codesign --verify --deep --strict "$APP"

echo "Built and signed: $APP"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|TeamIdentifier|Authority|flags" || true
