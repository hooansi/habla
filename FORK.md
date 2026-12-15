# Fork notes

This file records the changes of this fork and the run procedure.
Read this file before you change identity, signing, or model data.
Run every hands-on session in the Tart VM: dogfooding, QA, and E2E
tests. Read `AGENTS.md` first. Do not launch a test build on the host
desktop.

## Identity

- Bundle ID: `com.whoansi.habla`
- Signing certificate: Apple Development: juan.goncalves@hey.com
- Team ID of the certificate: `WNKA29C7J3`
- The project file keeps the upstream team ID. Do not trust the project file.
  `build.sh` sets the bundle ID at build time and re-signs the product.
- Do not run the upstream build and this fork at the same time.
  The app exits when a second instance starts.

## Build

Run one command:

```sh
./build.sh            # build and sign only
./build.sh --install  # build, sign, verify, replace /Applications/Habla.app
```

Product: `build/Build/Products/Release/Habla.app`

`build.sh` does these steps:

1. Build the Release configuration with `xcodebuild`.
   Release has optimization on, assertions off, and no DEBUG code paths.
   Do not use a Debug build for daily use. The model-bundle phase copies
   the two staged models (next section) into the app.
2. Re-sign the whole app with the local Apple Development certificate.
   Do not remove this step. Xcode builds this project ad-hoc.
   An ad-hoc signature changes at every build and macOS drops the TCC
   permissions. The certificate gives a stable designated requirement.
   That requirement keeps the Microphone and Accessibility grants.
3. With `--install`: quit the running app, remove `/Applications/Habla.app`,
   copy the signed product with `ditto`, and verify the installed copy.
   The check rejects an ad-hoc signature and a wrong team.

## Why the permission prompts repeat

macOS stores each TCC grant with the designated requirement of the app.
The `build.sh` product has one stable requirement: bundle ID plus
certificate. Grants persist across installs of that product.

A plain `xcodebuild` product (Xcode UI or CLI, no re-sign step) keeps the
ad-hoc signature. Its requirement holds the code hash. The hash changes
at every build. TCC then reports "Failed to match existing code
requirement" and macOS drops the grants. The Microphone prompt and the
system audio prompt (AudioCapture, for the muffle tap) both return at
the next install. No app code can prevent that. Only the signed install
path prevents it.

Rules:

- Install only with `./build.sh --install`.
- Do not merge-copy over `/Applications/Habla.app` (`cp -R` into the
  existing bundle). Stale files break the sealed resources.
- Do not install a plain `xcodebuild` Release product.
- The Debug app (`com.whoansi.habla.debug`, ad-hoc) has its own grants.
  They reset at each rebuild. That reset is expected. It does not touch
  the Release grants.

To check the result:

```sh
codesign -dv build/Build/Products/Release/Habla.app
defaults read "$PWD/build/Build/Products/Release/Habla.app/Contents/Info" CFBundleIdentifier
```

Expect `Identifier=com.whoansi.habla` and the Apple Development authority.
`spctl` rejects the app. That result is normal for a development certificate.
The app is not notarized. Use the app only on this Mac.

## Bundled models

The app ships with two models and one Core ML encoder inside the bundle.
Dictation works at the first start. No model download is necessary.

Staging folder: `~/Library/Application Support/Habla-bundled-models/`
Keep both files and the encoder folder in that folder. Each Release build
copies them from there.

| File | SHA-256 | Source |
|---|---|---|
| `ggml-large-v3-turbo-q5_0.bin` | `394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2` | ggerganov/whisper.cpp at `5359861c739e955e79d9a303bcbc70fb988958b1` |
| `ggml-large-v3-turbo-encoder.mlmodelc` (folder) | `84bedfe895bd7b5de6e8e89a0803dfc5addf8c0c5bc4c937451716bf7cf7988a` (the zip) | ggerganov/whisper.cpp at `5359861c739e955e79d9a303bcbc70fb988958b1`, file `ggml-large-v3-turbo-encoder.mlmodelc.zip` |
| `Phi-3.5-mini-instruct-Q4_K_M.gguf` | `e4165e3a71af97f1b4820da61079826d8752a2088e313af0c7d346796c38eff5` | bartowski/Phi-3.5-mini-instruct-GGUF at `6d70da17e749a471ccb62ade694486011a75cda3` |

To check a staged file, run `shasum -a 256 <file>` and compare the table.
For the encoder, check the zip first. Then unzip it. Stage the folder with
the name in the table. Do not stage the zip.
A wrong file in the staging folder goes into the bundle without a check.
The build phase does not verify the hash. Verify by hand after a change.
The encoder folder has no single file hash. The zip hash is the check.

## Fast transcription (this fork)

Stop-to-text time has three parts in this fork. Keep all three parts.

1. Core ML encoder. whisper.cpp loads `ggml-large-v3-turbo-encoder.mlmodelc`
   from beside the speech model file. It encodes on the Neural Engine.
   Measured on an M5 Pro: 200 ms per 30 s window. The ggml Metal encoder
   needs 550 ms for the same window. The encoder cost is the same for 2 s
   and for 30 s of audio. Whisper always encodes a full 30 s window.
   Transcripts from both encoders are the same on the test clips.
   A model with no encoder folder uses the ggml encoder. Downloaded models
   have no encoder folder at this time. They keep the Metal speed.
   `WHISPER_COREML_ALLOW_FALLBACK` makes that fallback work. Do not remove
   that define. Without it, a model with no encoder folder does not load.
2. Commit during the recording. After 15 s of audio, the engine cuts a
   piece of near 12 s at a real pause. It transcribes the piece at once.
   At stop, only the last piece is open. Short dictations keep one pass.
   Each next piece gets the end of the last text as a prompt. That keeps
   names and style across the cut. A cut with no real pause does not happen.
   Long speech with no pause uses the old end-of-session split.
3. Overlap at stop. Stop kills the live preview decode at once (abort
   callback). It does not wait for that decode. Auto mode reads the first
   400 characters to pick a mode. That read starts at stop on the committed
   text. It runs beside the last decode. It does not wait in line after it.

Limits: the last piece always pays one encoder window (~200 ms with the
Core ML encoder). AI cleanup still runs after the text is complete.
Cleanup time is not part of the three parts above.

## Safe defaults of this fork

- Audio saving is off by default (`saveAudio`, fresh installs only).
  Text history stays on. Retention stays at 30 days.
- Model downloads use fixed Hugging Face commits, not `resolve/main`.
  Each catalog entry sets `sha256`. The downloader verifies the hash.
  Hash source: Hugging Face LFS metadata at the pinned commit.
  To update a model: change the commit and the hash together.
  Run `ModelCatalogTests` after the change.
- The Tip Jar is removed. This fork has no StoreKit product code.
- All sponsor and promo surfaces are removed. The app has no Support
  window, no rating prompt, no GitHub or website links, and no cross-app
  promo. The in-app Help and About pages show local text only.
- The custom hotkey default stays Ctrl+Option+Space.
  The primary trigger stays Right Command.
  To use Option+Space: open Settings and record Option+Space as the hotkey.

## First run (manual steps)

Do these steps by hand. Grant each permission only when you decide to.

1. Install the signed app: `./build.sh --install`. It replaces
   `/Applications/Habla.app` as a whole and verifies the copy.
   Do not copy the app by hand. See "Why the permission prompts repeat".
2. Start the app from `/Applications/Habla.app`.
3. Finish onboarding. Grant Microphone when the app asks.
4. Grant Accessibility in System Settings > Privacy & Security > Accessibility.
   Dictation and paste work without it. Accessibility adds selected-text
   reading and per-app context.
5. The two recommended models are inside the app. Download no model.
   The AI Models page shows both as installed. Other models are optional
   downloads. The app stores downloaded models in its sandbox container.
6. Test: focus a text field in another app, tap Right Command, speak,
   tap Right Command again. The text goes to the focused app.
7. Check History in the app. Each dictation shows text and target app.
   No audio file exists for new dictations.

## Network check

Use LuLu or Little Snitch in alert mode.

1. Block nothing. Start the app. Expect no connection at all.
   The bundled models need no download.
2. Download one optional model. Expect connections to `huggingface.co` and
   its CDN storage host only.
3. Deny any other host and report the host name.
   The app has no telemetry, no updater, and no account server.

## Tests

Tests use the Debug test action (the test target needs testability).
The app for daily use comes from `./build.sh` and is always Release.

```sh
xcodebuild test -project Habla.xcodeproj -scheme Habla -configuration Debug -derivedDataPath build -only-testing:HablaTests/ModelCatalogTests
```

Known failures on the untouched upstream base (13, do not chase them here):
`LLMGauntletTests` needs the bundled Phi model of a Release build;
`AutoContextBenchTests` (2) and `CommandStoreTests` (1) fail upstream too.

## Agent rules

Agent process rules live in `AGENTS.md`: hands-on runs in the Tart VM and
PR screenshots by attachment. Read that file before any hands-on run.

## Phase 4 note: muffle mode (not built)

Goal: duck background audio during dictation instead of pause.

Facts from the current code:

- `DictationController` calls `MediaPauser.pauseIfPlaying()` at start and
  `resumeIfPaused()` at end. The setting is `pauseMediaDuringDictation`.
- `AudioRecorder.disableOtherAudioDucking` sets the voice-processing ducking
  level to `.min`. The app disables the system duck on purpose.

Plan for a later change:

1. Add a setting with three values: pause, duck, off. Keep pause as default.
2. Add the hook in `DictationController` at the same points as the pause calls.
3. For duck mode, test the system voice-processing duck first.
   It needs no new permission. Measure the effect on Music and browsers.
4. True system-wide muffle needs capture of the system output mix and
   custom processing. That needs a new audio path and new permissions.
   Do not add it without a design decision and a permission review.

## Change list of this fork

Status key: M = modified file, D = deleted file, A = added file.
This list covers each path in `git status`. No other file has a change.

| Status | File | What changed | Why | What it affects |
|---|---|---|---|---|
| A | `build.sh` | New build script. It builds Release with the fork bundle ID and re-signs the app with the local Apple Development certificate and the hardened runtime. The Release phase bundles the two staged models and the Core ML encoder folder. The header comment names all three staged items. `--install` quits the running app, replaces `/Applications/Habla.app` as a whole with `ditto`, and verifies the installed copy (strict codesign, bundle ID, team, no ad-hoc signature). It prints the designated requirement. | Xcode cannot sign this target with the certificate from the command line. An ad-hoc build loses TCC grants at each rebuild. A plain `xcodebuild` install in Dec 2026 reset the Microphone and system audio grants at each reinstall (TCC: "Failed to match existing code requirement"). | Build and install only. No effect on app logic. |
| A | `FORK.md` | This file. | Record identity, procedure, and decisions in one place. | Documentation only. |
| A | `HablaTests/BuildIdentityTests.swift` | New test. It reads `build.sh` and checks the certificate hash, the re-sign and verify commands, and the `--install` clean-replace contract (remove old app, `ditto`, team check, no merge copy). | A plain ad-hoc install reset the TCC grants in Dec 2026. Keep the signed install path from regress. | Test only. |
| A | `AGENTS.md` | Agent instructions: hands-on runs in the Tart VM, PR screenshots by attachment, and host installs with `./build.sh --install` only (never a plain `xcodebuild` product or a hand copy). | Keep agent process rules out of the fork record. Give agents one entry point. Stop an ad-hoc install from resetting the TCC grants. | No product effect. |
| M | `Habla/Models/ModelCatalog.swift` | Whisper URL helper uses commit `5359861c739e955e79d9a303bcbc70fb988958b1`. Each of the 17 downloadable entries sets `sha256`. Six language-model URLs use fixed commits. A comment records the hash source and the update rule. | `resolve/main` is mutable. The downloader had a hash check but no hash values. | Model downloads only. A changed file at the source now fails with a checksum error. It does not change model choice or transcription. |
| M | `Habla/Support/AppSettings.swift` | Fresh-install default of `saveAudio` is now `false`. The settings key is `com.whoansi.habla.settings`. The restore scratch suite is `com.whoansi.habla.restore-scratch`. Load now forces the stored pop-up color values to `#0F0F0F` and `#9E9E9E`. | Do not store audio by default. Do not use the upstream settings key. Use one fixed theme. | New installs get no audio files. Text history stays on. A stored `true` value of an old install still wins; this fork has no old install. Presets of the upstream build do not import. Old color values do not change the pop-up look. |
| M | `Habla/Support/PresetPorter.swift` | The settings key is `com.whoansi.habla.settings`. | The key must match `AppSettings`. | Preset export and import of this fork only. |
| D | `Habla/Support/TipJarService.swift` | File deleted. It held the StoreKit product IDs and the purchase code. | The products belong to the upstream App Store account. They cannot work under the bundle ID of this fork. | No payment code in the build. No effect on dictation, models, or history. |
| D | `Habla/Settings/SupportSettingsView.swift` | File deleted. The Support window is removed. | Remove the sponsor and support upsell surface. | No Support window in the app. |
| D | `Habla/Support/SupportWindow.swift` | File deleted. The Support window controller is removed. | Remove the sponsor and support upsell surface. | No Support window in the app. |
| M | `Habla/Settings/AboutView.swift` | The GitHub box, the Support box, the web and personal site links, and the cross-app promo are removed. | Remove sponsor, GitHub, and cross-app promo surfaces. | About view only. Version, story, and diagnostics stay. |
| M | `Habla/UI/ContentView.swift` | The GitHub foot link, the Support foot button, and the Support search entry are removed. Search no longer lists accent color or pop-up colors. | Remove sponsor and GitHub surfaces. Remove dead color destinations. | Sidebar footer and settings search only. |
| M | `Habla/UI/MenuBarView.swift` | The heart Support button is removed from the foot row. | Remove the sponsor and support upsell surface. | Menu bar popover foot row only. |
| M | `HablaTests/ModelCatalogTests.swift` | New test `testDownloadableModelsArePinnedAndVerified`. It rejects `resolve/main` URLs and missing or short `sha256` values. | Keep the pin rule under test. | Test target only. No effect on the app. |
| M | `Habla.xcodeproj/project.pbxproj` | The app target Debug bundle ID is now `com.whoansi.habla.debug`. Release stays `com.whoansi.habla`. Test bundle IDs do not change. The Bundle AI models phase also copies the staged `ggml-large-v3-turbo-encoder.mlmodelc` folder in Release and warns when it is not there. | Give the Debug build its own package, as with an Android debug build. The Debug app then runs beside the installed app and keeps its own container and permissions. The encoder folder must sit beside the bundled speech model so whisper.cpp finds it. | Debug builds and the test host for the bundle ID. Release bundle content for the phase: the app grows by 1.2 GB. `build.sh` passes the Release ID on the command line, so the daily build ID does not change. |
| M | `Habla/App/AppDelegate.swift` | The menu bar waveform tint reads the stored visualizer color, then the stored accent. Load pins both values to grey. | Use one fixed theme. Keep the standby icon as a template. | Menu bar waveform only. The grey marks a live session. |
| M | `Habla/Assets.xcassets/AccentColor.colorset/Contents.json` | The accent is now near-black in light mode. The accent is white in dark mode. | Use a fixed monochrome accent with safe contrast. | All views that use `Color.accentColor`. Prominent buttons keep a readable label. |
| M | `Habla/Settings/GeneralSettingsView.swift` | The Appearance card is gone. The menu bar visualizer color picker is gone. The preset list and color bindings are gone. | Remove accent customization. | Settings > General only. No color control remains there. |
| M | `Habla/Support/Help.swift` | The floating panel help no longer names colors. | Match the Dictation page. | Help text only. |
| M | `Habla/UI/DesignSystem.swift` | The color getters use the tint styles again. No new theme type stands beside them. Load pins the stored values, so each getter returns black or grey. The brand gradients use grey steps. | Pin the values in one place. Keep the tint mechanism. | Dictation pop-up, Quick Edit card, previews, and menu demos. Status colors keep their job. |
| M | `Habla/UI/DictationPage.swift` | The Pop-up colors card is gone. Dead color bindings and the dead tint preview are gone. | Remove pop-up color customization. Keep layout and position controls. | Dictation page only. The live pop-up preview stays. |
| M | `Habla/UI/PopupPreviews.swift` | The preview chrome keeps the primary-based fill. The pinned tint makes the card read dark. | Show the pinned theme in settings. | Dictation pop-up preview only. |
| M | `Habla/UI/QuickEditPage.swift` | The Pop-up colors card is now a preview-only Pop-up card. Dead color bindings are gone. | Remove Quick Edit color customization. | Quick Edit page only. The live card preview stays. |
| M | `Habla/UI/QuickEditTutorial.swift` | The onboarding picker keeps preview, layout, position, and menu bar icon. All color rows, strength rows, RGB rows, preset dots, and the accent cycle are gone. | Remove onboarding color customization. | Onboarding appearance step only. Choices apply at once. |
| M | `Habla/UI/QuickEditWindow.swift` | The card content uses the dark scheme. The glass tint comes from the pinned tint value. | Keep the card dark and readable in light mode. | Quick Edit card only. Text stays white on black. |
| M | `Habla/UI/RecordingPanelView.swift` | The panel content uses the dark scheme. The glass tint comes from the pinned tint value. | Keep the panel dark and readable in light mode. | Dictation pop-up only. Text stays white on black. |
| M | `Habla/UI/WaveformView.swift` | The default ribbons use white and grey. A grey tint steps brightness only. | Give the wave one grey scale. Do not add color to a grey tint. | All waveform views that use the default style. The success and failure ring keeps green and red as a status signal. |
| M | `Habla/UI/WelcomeView.swift` | The appearance step is now Pop-up layout. The aurora uses white and grey. | Name the step for the controls that remain. | Onboarding only. |
| M | `HablaTests/AccentContrastTests.swift` | The test checks the load pin through the tint mechanism. A reload must hold `#0F0F0F` and `#9E9E9E`. | Keep the fixed theme under test. | Test target only. No effect on the app. |
| M | `Vendor/whisper.cpp/Package.swift` | New target `whisperCoreML` builds the two upstream Core ML encoder files with ARC. The whisper target now sets `WHISPER_USE_COREML` and `WHISPER_COREML_ALLOW_FALLBACK`. | Use the Neural Engine encoder (200 ms per window in place of 550 ms). The encoder files need ARC. The other files need no ARC. One target cannot do both. The fallback define keeps models with no encoder folder in service. | Transcription speed for the bundled Turbo model. Other models use the old encoder path. The product name does not change. |
| M | `Habla/Transcription/WhisperEngine.swift` | Commit now starts at 15 s (was 140 s) with cuts near 12 s. New `commitCutIndex` cuts only at a real pause. New `commitContextTail` and `decodePrompt` prime each piece with the last text. Decodes take an abort flag. Stop and cancel trip it. The preview reads only audio with no commit and sends committed text as final text. New `committedTextSnapshot`. A backoff stops repeat scans when no cut is possible. | Do the encoder work during the recording, not after stop. Do not wait for a preview decode at stop. Keep names and style across a cut. | Dictations over ~15 s only. Short dictations keep one pass. Live typing types committed text first once a commit lands. Volatile preview text comes after it. |
| M | `Habla/Dictation/DictationController.swift` | At stop, Auto classification starts on the committed text (500 characters or more) beside the last decode. The verdict point uses that result only when the fast checks on the full text do not settle the mode. The digits path and the error path cancel the early task. | The classification read needs the first 400 characters only. The commits have that text before stop. Run both jobs at the same time. | Auto mode on long dictations that need the AI tiebreak. The mode choice does not change. The wait after stop is shorter. |
| M | `HablaTests/WhisperEngineTests.swift` | New class `WhisperCommitEndToEndTests`. It feeds a 50 s file through the engine. A commit must land before the end. The final text must have the first and last sentences. The test skips with no fixtures. | Keep the commit path under test with the real engine and model. | Test target only. No effect on the app. |
| A | `HablaTests/CommitCutTests.swift` | New tests for `commitCutIndex` and `commitContextTail` with made-up level data: cut in a real pause, no cut in full speech, no cut at a short dip, no cut at the live edge. | Keep the cut rules under test with no model file. | Test target only. No effect on the app. |
| D | `Habla/Transcription/UnavailableEngine.swift` | File removed. `WhisperEngine` with no model file is the no-model path. It gives the same message. | One speech engine type is enough. A second type only for the error case is dead weight. | The no-model error text does not change. |
| M | `Habla/Transcription/TranscriptionEngine.swift` → `Habla/Transcription/TranscriptionUpdate.swift` | The `TranscriptionEngine` protocol is removed. The file now holds `TranscriptionUpdate` and `TranscriptionError` only. The controller holds `WhisperEngine` in the clear. | The protocol had one real implementation. The second one is now gone. Casts in the controller are gone too. | No behavior change. |
| M | `Habla/Transcription/SpeechEnhancer.swift` | New `windowRMS` function. `analyze` uses it. | Hold the one copy of the 100 ms RMS loop here. `WhisperEngine` had three more copies. Now it has none. | No behavior change. Same windows, same levels. |
| M | `Habla/App/AppDelegate.swift` | The Dock tile now follows the main window. A watch on window close, key, and main notices sets the activation policy from one rule: show the tile only while a main window is open and the Dock icon setting is on. `reloadDockIcon` uses the same rule. | Close the window like in SuperWhisper: the tile leaves the Dock and the app stays in the menu bar. | Close drops the tile. Menu bar Open, a relaunch, or a Dock click brings the tile back. Hides with `orderOut` (menu bar popover, debug hooks) do not count as a close. The Dock icon setting off keeps the tile away at all times. |
| M | `Habla/UI/HomeView.swift` | The Dock icon row shows a caption in both states. The on caption states the close rule and the menu bar path back. | State the new close rule where the user sets the icon. | Home page text only. |
| A | `HablaTests/DockIconPolicyTests.swift` | New test checks the Dock tile rule for all four setting and window pairs. | Keep the rule under test. | Test target only. No effect on the app. |
| A | `Habla/Assets.xcassets/ProminentFill.colorset/Contents.json`, `Habla/Assets.xcassets/OnProminentFill.colorset/Contents.json` | New color pair. The fill is near-black in light mode and white in dark mode. The label color is the inverse value in each mode. | A solid fill needs a label color with a design of its own. The accent flips with the mode, so a fixed white label fails on the fill in dark mode. | Prominent controls that use the pair. The accent keeps the ink and tint jobs. |
| M | `Habla/UI/WelcomeView.swift`, `Habla/UI/DesignSystem.swift` | The Welcome CTA and the demo mode chips use the prominent pair. The glass helper has the name `yapGlassProminent` and tints with the prominent fill. | The white CTA label had no contrast on the white dark-mode accent fill. The button showed as a blank pill. | Onboarding CTA and demo chips. The label reads in each mode. Tint washes and page dots keep the accent. |
| M | `Habla/UI/MenuBarView.swift`, `Habla/UI/RecordingPanelView.swift`, `Habla/UI/QuickEditTutorial.swift` | The Start Dictation pill, the panel mode chips, and the tutorial word highlight use the prominent pair. The recording state keeps white on the muted red. | Each label was white on an accent fill. Each label had no contrast in dark mode. The panel uses the dark scheme at all times, so its chip digit had no contrast in each mode. | Menu bar popover, dictation pop-up chips, and the Quick Edit tutorial. Accent washes at low opacity stay in place. |
| A | `Habla/Audio/CallActivity.swift` | New type. It reads the HAL process list for a process other than this app that captures input, and it gives the plan for a dictation start: direct capture and no playback change when a call holds the mic. | A call app (FaceTime, Zoom, Teams) owns the input route with a voice unit. The app must know that state at start. No code read it before. | Dictation start only. A free mic keeps the normal start. |
| M | `Habla/Audio/AudioRecorder.swift` | New `preferDirectCapture` flag. `start()` binds the capture device with the bare HAL unit (`DirectInput`) before the engine attempts when the flag is set. A direct failure falls through to the engine attempts. | The engine input node opens the system default first and caches its format. A call voice unit sets that route format, so the engine arm can fail or deliver silence during a call. The bare unit binds the device itself and reads the real format. | Dictations that start while another app captures input. Other dictations keep the old attempt order. |
| M | `Habla/Dictation/DictationController.swift` | At start, the controller reads `CallActivity`, sets `recorder.preferDirectCapture`, and skips the media pause and the muffle when a call holds the mic. It logs the call app names. | The media key can land on the call. The muffle tap dulls the far end of the call. Both must stand down during a call. | Dictation start during a call. The end of the dictation needs no change: no pause means no resume. |
| A | `HablaTests/CallActivityTests.swift` | New tests. They check the shared-mic detection (own capture alone is no call, output alone is no call, an empty list is no call) and the start plan for a call and for a free mic. | Keep the call rule under test with no hardware. | Test target only. No effect on the app. |

All `YapToText` naming, Xcode targets, folders, schemes, entitlements, links, and
internal queue labels have been renamed to `Habla` (with GitHub links pointing to
`hooansi/habla`). `Habla.xcodeproj/project.pbxproj` keeps the upstream team ID
for project-level config; `build.sh` passes `PRODUCT_BUNDLE_IDENTIFIER=com.whoansi.habla`
and re-signs the Release product.
