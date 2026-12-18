# Fork notes

This file records fork identity, decisions, and measurements. Values
that code owns stay in code. This file names the guard test instead.
Read this file before you change identity, signing, or model data.
Agent process rules are in `AGENTS.md`. The per-file change record
is the git history (`git log`). This file holds no change list.

## Identity

- Bundle ID: `com.whoansi.habla`. Debug: bundle ID
  `com.whoansi.habla.debug`, name `Habla Debug`, icon
  `AppIconDebug` (black on orange), orange menu bar dot (guard:
  `DebugAppIdentityTests`). Release keeps `Habla` and `AppIcon`.
  Do not merge the two identities.
- Signing certificate: Apple Development: juan.goncalves@hey.com.
  Team: `WNKA29C7J3` (guard: `BuildIdentityTests`).
- The project file keeps the upstream team ID. Do not trust the
  project file. `build.sh` sets the bundle ID at build time and
  re-signs the product. Bundle IDs per configuration: guard
  `RepoContractTests`.
- Do not run the upstream build and this fork at the same time. The
  app exits when a second instance starts.

## Build

```sh
./build.sh            # build and sign only
./build.sh --install  # build, sign, verify, replace /Applications/Habla.app
```

`build.sh` is the procedure. Read it for the steps. Guard:
`HablaTests/BuildIdentityTests.swift`. Do not remove the re-sign
step. Xcode builds this project ad-hoc. Do not use a Debug build
for daily use.

## Why the permission prompts repeat

macOS stores each TCC grant with the designated requirement of the
app. The `build.sh` product has one stable requirement: bundle ID
plus certificate. Grants persist across installs of that product.

A plain `xcodebuild` product keeps the ad-hoc signature. Its
requirement holds the code hash. The hash changes at every build.
TCC then reports "Failed to match existing code requirement" and
macOS drops the grants. The Microphone prompt and the system audio
prompt both return at the next install. No app code can prevent
that. Only the signed install path prevents it. A plain ad-hoc
install in Dec 2026 reset both grants at each reinstall. That event
is the reason for the guard test.

The Debug app has its own grants. Install Debug with
`./build.sh --debug-install`. It re-signs the Debug product with
the same certificate, so its grants persist across rebuilds like
the Release grants. A plain `xcodebuild` Debug product is ad-hoc:
its grants reset at each rebuild. That reset does not touch the
Release grants.

`spctl` rejects the app. That result is normal for a development
certificate. The app is not notarized. Use the app only on this Mac.

## Bundled models

Dictation works at the first start. No model download is necessary.
Staging folder: `~/Library/Application Support/Habla-bundled-models/`.
Each Release build copies the staged items from there. The build
phase does not verify hashes. Verify with the check script:

```sh
Scripts/check-staged-models.sh
```

The script holds the pinned SHA-256 values. Provenance:

- `ggml-large-v3-turbo-q5_0.bin` and the encoder zip:
  ggerganov/whisper.cpp at `5359861c739e955e79d9a303bcbc70fb988958b1`.
- `Phi-3.5-mini-instruct-Q4_K_M.gguf`:
  bartowski/Phi-3.5-mini-instruct-GGUF at
  `6d70da17e749a471ccb62ade694486011a75cda3`.

For the encoder: check the zip hash (in the script header) first.
Then unzip it. Stage the folder. Do not stage the zip.

## Fast transcription (this fork)

Stop-to-text time has three parts. Keep all three parts. Thresholds
and cut rules live in `Habla/Transcription/WhisperEngine.swift`
(guards: `CommitCutTests`, `WhisperEngineTests`). This section
records the design and the measurements only.

1. Core ML encoder on the Neural Engine. Measured on an M5 Pro:
   200 ms per 30 s window. The ggml Metal encoder needs 550 ms.
   Transcripts from both encoders are the same on the test clips.
   A model with no encoder folder uses the ggml encoder. That path
   needs the fallback define in `Vendor/whisper.cpp/Package.swift`
   (guard: `RepoContractTests`).
2. Commit during the recording. The engine transcribes finished
   pieces at real pauses. At stop, only the last piece is open.
   Each next piece gets the end of the last text as a prompt. That
   keeps names and style across the cut.
3. Overlap at stop. Stop kills the live preview decode at once.
   Auto mode reads the first characters of the committed text at
   stop. That read runs beside the last decode.

Limits: the last piece always pays one encoder window (~200 ms with
the Core ML encoder). AI cleanup still runs after the text is
complete. Cleanup time is not part of the three parts above.

## Safe defaults of this fork

- Audio saving is off by default on fresh installs. Text history
  stays on. Guard: `RepoContractTests`.
- Model downloads use fixed Hugging Face commits with verified
  hashes. Guard: `ModelCatalogTests`. To update a model: change
  the commit and the hash together. Run `ModelCatalogTests`.
- No Tip Jar, no StoreKit product code, no sponsor or promo
  surfaces, no Support window, no rating prompt, no cross-app
  promo. Help and About show local text only.
- Hotkey defaults live in `Habla/Support/AppSettings.swift`. Read
  the code for the values.

## First run (manual steps)

Do these steps by hand. Grant each permission only when you decide
to.

1. Install the signed app: `./build.sh --install`.
2. Start the app from `/Applications/Habla.app`.
3. Finish onboarding. Grant Microphone when the app asks.
4. Grant Accessibility in System Settings > Privacy & Security >
   Accessibility. Dictation and paste work without it.
   Accessibility adds selected-text reading and per-app context.
5. The two recommended models are inside the app. Download no model.
6. Test: focus a text field in another app, tap Right Command,
   speak, tap Right Command again. The text goes to the focused app.
7. Check History in the app. Each dictation shows text and target
   app. No audio file exists for new dictations.

## Network check

Use LuLu or Little Snitch in alert mode.

1. Block nothing. Start the app. Expect no connection at all.
2. Download one optional model. Expect connections to
   `huggingface.co` and its CDN storage host only.
3. Deny any other host and report the host name. The app has no
   telemetry, no updater, and no account server.

## Tests

Tests use the Debug test action (the test target needs
testability). The app for daily use comes from `./build.sh` and is
always Release.

```sh
xcodebuild test -project Habla.xcodeproj -scheme Habla -configuration Debug -derivedDataPath build -only-testing:HablaTests/ModelCatalogTests
```

Known failures on the untouched upstream base (13, do not chase
them here): `LLMGauntletTests` needs the bundled Phi model of a
Release build; `AutoContextBenchTests` (2) and `CommandStoreTests`
(1) fail upstream too.

All `YapToText` naming has the new name `Habla`. GitHub links point
to `hooansi/habla`.
