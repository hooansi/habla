# Agent instructions

Product facts are in `FORK.md`. This file holds only rules that no
test, script, or type can enforce. Each guarded fact names its guard.

## Run location

- Run the app by hand only in the Tart VM: dogfooding, QA, manual
  verification, bug reproduction, UI review, E2E tests. A host test
  build can quit the installed app, share its settings, and fight
  its hotkeys.
- Run unit tests on the host: `xcodebuild test`. Unit tests need no VM.
- Durable VM steps: skill `habla-debug-vm`. Parallel runs: skill
  `vm-lane`. Never share `habla-debug` between agents. Apple permits
  two macOS VMs per Mac. Never use `--random-serial` on a clone.

## Host installs: signed builds only

Install on the host with `./build.sh --install` only. Never install a
plain `xcodebuild` product. Never copy the app by hand. An ad-hoc
signature changes at each build. macOS then drops the Microphone and
system audio grants. Guard: `HablaTests/BuildIdentityTests.swift`.
Why: `FORK.md`, section "Why the permission prompts repeat".

## Coordinates (no code home)

- Tart CLI: `/opt/homebrew/bin/tart`. VM: `habla-debug`. Guest user
  `admin`, password `admin`.
- Remote access: `habla-debug.tail80ee71.ts.net`. Details: skill
  `habla-debug-vm`.
- Staged models: `~/Library/Application Support/Habla-bundled-models/`.
  Verify: `Scripts/check-staged-models.sh`.
- Stack commands: `GH_REPO=hooansi/habla gh stack ...`. Without the
  pin, `gh` picks the upstream repo and fails.
- Bundle IDs, the Core ML fallback define, and the `saveAudio`
  default: guard `HablaTests/RepoContractTests.swift`. Model pins:
  guard `HablaTests/ModelCatalogTests.swift`. Read the code for the
  values. Do not copy values into docs.

## Visual changes: no tests

Do not add tests for changes that only move pixels: spacing, margins,
padding, alignment, colors, and other look-and-feel values. A source
pin only reads the constant back. It proves nothing about the look.
The only real test is a screenshot test, and this repo does not use
screenshot tests. Verify a visual change with before and after
screenshots in the VM instead. See "PR screenshots" below.

## PR screenshots: attach, never commit

Save each shot to `/tmp`. Attach with `gh --attach`. Delete the
local file. Check the frame first: no keys, tokens, passwords,
customer data, or other projects. An upload has no delete API.
Guard: `Scripts/check-no-screenshots.sh`. Steps: skill `pr`.

## Tests

Write a unit test for behavior: a store, a parser, a guard, or a
decision. Do not write a unit test for layout, width, spacing,
color, or other look. Check the look in the app.

When you remove a control, a file, a row, or other code, delete it.
Do not add a test that the removed thing is gone. Do not add a
source-text test that only restates a SwiftUI modifier or a view
string.

## Audio faults

Prove audio faults from level bins, not from ears or plain logs.
Procedure and fault tree: skill `debug-audio-streams`.
