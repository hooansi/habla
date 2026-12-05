# Fork notes

This file records the changes of this fork and the run procedure.
Read this file before you change identity, signing, or model data.
Run every end-to-end test in the Tart VM: read the E2E section of this
file first. Do not launch a test build on the host desktop.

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
./build.sh
```

Product: `build/Build/Products/Release/YapToText.app`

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

To check the result:

```sh
codesign -dv build/Build/Products/Release/YapToText.app
defaults read "$PWD/build/Build/Products/Release/YapToText.app/Contents/Info" CFBundleIdentifier
```

Expect `Identifier=com.whoansi.habla` and the Apple Development authority.
`spctl` rejects the app. That result is normal for a development certificate.
The app is not notarized. Use the app only on this Mac.

## Bundled models

The app ships with two models inside the bundle. Dictation works at the
first start. No model download is necessary.

Staging folder: `~/Library/Application Support/YapToText-bundled-models/`
Keep both files in that folder. Each Release build copies them from there.

| File | SHA-256 | Source |
|---|---|---|
| `ggml-large-v3-turbo-q5_0.bin` | `394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2` | ggerganov/whisper.cpp at `5359861c739e955e79d9a303bcbc70fb988958b1` |
| `Phi-3.5-mini-instruct-Q4_K_M.gguf` | `e4165e3a71af97f1b4820da61079826d8752a2088e313af0c7d346796c38eff5` | bartowski/Phi-3.5-mini-instruct-GGUF at `6d70da17e749a471ccb62ade694486011a75cda3` |

To check a staged file, run `shasum -a 256 <file>` and compare the table.
A wrong file in the staging folder goes into the bundle without a check.
The build phase does not verify the hash. Verify by hand after a change.

## Safe defaults of this fork

- Audio saving is off by default (`saveAudio`, fresh installs only).
  Text history stays on. Retention stays at 30 days.
- Model downloads use fixed Hugging Face commits, not `resolve/main`.
  Each catalog entry sets `sha256`. The downloader verifies the hash.
  Hash source: Hugging Face LFS metadata at the pinned commit.
  To update a model: change the commit and the hash together.
  Run `ModelCatalogTests` after the change.
- The Tip Jar is removed. This fork has no StoreKit product code.
  The Support view shows links to the upstream project only.
- The custom hotkey default stays Ctrl+Option+Space.
  The primary trigger stays Right Command.
  To use Option+Space: open Settings and record Option+Space as the hotkey.

## First run (manual steps)

Do these steps by hand. Grant each permission only when you decide to.

1. Copy the app to a stable place: `cp -R build/Build/Products/Release/YapToText.app /Applications/`
2. Start the app from `/Applications/YapToText.app`.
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
xcodebuild test -project YapToText.xcodeproj -scheme YapToText -configuration Debug -derivedDataPath build -only-testing:YapToTextTests/ModelCatalogTests
```

Known failures on the untouched upstream base (13, do not chase them here):
`LLMGauntletTests` needs the bundled Phi model of a Release build;
`AutoContextBenchTests` (2) and `CommandStoreTests` (1) fail upstream too.

## End-to-end test in the Tart VM

Use the VM for every end-to-end (E2E) run: launch the app, drive its
surfaces, and take screenshots. Do not run a test build on the host desktop.
The host has the installed app in daily use. A test build on the host can
quit that app, share its settings, and fight its hotkeys.

Facts:

- Tool: Tart 2.42.0. The app is at `/Applications/tart.app`. The CLI link is
  `/opt/homebrew/bin/tart`. The Homebrew tap no longer ships Tart. Get new
  versions from the `cirruslabs/tart` GitHub releases (`tart.tar.gz`).
- VM: `habla-debug`, from `ghcr.io/cirruslabs/macos-tahoe-xcode:latest`.
  The VM disk is at `~/.tart/vms/habla-debug` (140 GB). The guest runs
  macOS 26 with the same Xcode as the host.
- Guest user: `admin`, password `admin`. Use SSH. `tart exec` does not work
  on this image (exit 125, no agent). Do not debug that path again.
- The Debug app has its own package, `com.whoansi.habla.debug`. It has its
  own container, settings, and TCC grants. It never touches host state.
  Give real dictation tests to the host only after a user request: VM audio
  input is not proven.

Procedure:

1. Start the VM with the repo and the staged models as shared folders:

   ```sh
   tart run --dir=habla:/Users/whoansi/Development/habla --dir=models:"/Users/whoansi/Library/Application Support/YapToText-bundled-models" habla-debug
   ```

   Use the graphics form. The `--no-graphics` form gave no IP on first use.
   The Tart window may stay open during the run.
2. Get the guest IP: `tart ip habla-debug`. Wait until ping answers. Early
   SSH attempts can fail while the route settles.
3. Connect with password-only SSH (key offers break the login):

   ```sh
   sshpass -p admin ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no -o IdentitiesOnly=yes admin@<ip>
   ```

4. In the guest: clone the branch from the shared `.git`, put the models in
   place, and build Debug:

   ```sh
   git clone "/Volumes/My Shared Files/habla/.git" ~/habla-src
   cd ~/habla-src && git checkout <branch>
   mkdir -p ~/Library/Application\ Support/YapToText-bundled-models
   cp "/Volumes/My Shared Files/models/"* ~/Library/Application\ Support/YapToText-bundled-models/
   xcodebuild build -project YapToText.xcodeproj -scheme YapToText -configuration Debug -derivedDataPath ~/build
   ```

   Check the product: `defaults read ~/build/Build/Products/Debug/YapToText.app/Contents/Info CFBundleIdentifier` must print `com.whoansi.habla.debug`.
5. Launch the Debug app, then drive it with the `yap.debug.*` hooks
   (`stagepanel`, `qestage`, `welcome`, `goto`). These hooks exist in Debug
   builds only. Post each notification with a small Swift helper through
   `DistributedNotificationCenter` with `deliverImmediately: true`;
   `notifyutil` does not reach that center. First post
   `yap.debug.marketing on`: it suspends settings writes for the session.
6. Take screenshots inside the guest with `screencapture -x -l <window-id>`.
   Pull each file to the host with `scp`. Quit the Debug app at the end
   (`tell application id "com.whoansi.habla.debug" to quit`).
7. Stop the VM from the host: `tart stop habla-debug`. Leave the VM disk in
   place for the next run.

Review screenshots live on the `review-images-fixed-theme` branch under
`review-images/fixed-theme/`. The repo is private: embed each file in a PR
comment with its `blob/<branch>/<path>?raw=true` URL. A raw
`raw.githubusercontent.com` URL does not render for logged-in readers.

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
| A | `build.sh` | New build script. It builds Release with the fork bundle ID and re-signs the app with the local Apple Development certificate and the hardened runtime. The Release phase bundles the two staged models. | Xcode cannot sign this target with the certificate from the command line. An ad-hoc build loses TCC grants at each rebuild. | Build only. No effect on app logic. |
| A | `FORK.md` | This file. | Record identity, procedure, and decisions in one place. | Documentation only. |
| M | `YapToText/Models/ModelCatalog.swift` | Whisper URL helper uses commit `5359861c739e955e79d9a303bcbc70fb988958b1`. Each of the 17 downloadable entries sets `sha256`. Six language-model URLs use fixed commits. A comment records the hash source and the update rule. | `resolve/main` is mutable. The downloader had a hash check but no hash values. | Model downloads only. A changed file at the source now fails with a checksum error. It does not change model choice or transcription. |
| M | `YapToText/Support/AppSettings.swift` | Fresh-install default of `saveAudio` is now `false`. The settings key is `com.whoansi.habla.settings`. The restore scratch suite is `com.whoansi.habla.restore-scratch`. Load now forces the stored pop-up color values to `#0F0F0F` and `#9E9E9E`. | Do not store audio by default. Do not use the upstream settings key. Use one fixed theme. | New installs get no audio files. Text history stays on. A stored `true` value of an old install still wins; this fork has no old install. Presets of the upstream build do not import. Old color values do not change the pop-up look. |
| M | `YapToText/Support/PresetPorter.swift` | The settings key is `com.whoansi.habla.settings`. | The key must match `AppSettings`. | Preset export and import of this fork only. |
| D | `YapToText/Support/TipJarService.swift` | File deleted. It held the StoreKit product IDs and the purchase code. | The products belong to the upstream App Store account. They cannot work under the bundle ID of this fork. | No payment code in the build. No effect on dictation, models, or history. |
| M | `YapToText/Settings/SupportSettingsView.swift` | The StoreKit view is replaced by a small links-only view. It has no product list, no purchase action, and no restore action. | Show support links. Do not show a dead payment UI. | Support window only. |
| M | `YapToText/Support/SupportWindow.swift` | Window title is now Support YapToText. The header comment matches the new view. | The old title named a donation flow that does not exist here. | Support window title and comments only. |
| M | `YapToText/Settings/AboutView.swift` | The support box text says this fork has no in-app tips. The button label is Support. One comment uses the same word. | Remove tip wording that does not apply to this fork. | About view text only. The button still opens the Support window. |
| M | `YapToText/UI/ContentView.swift` | The sidebar button and help text say Support. The search entry says Support with upstream-link keywords. Search no longer lists accent color or pop-up colors. | Same reason: no tip flow in this fork. Remove dead color destinations. | Sidebar labels and settings search only. The button action does not change. |
| M | `YapToText/UI/MenuBarView.swift` | The heart button help text and accessibility label say Support YapToText. | Same reason: no tip flow in this fork. | Menu bar tooltip and VoiceOver label only. The button action does not change. |
| M | `YapToTextTests/ModelCatalogTests.swift` | New test `testDownloadableModelsArePinnedAndVerified`. It rejects `resolve/main` URLs and missing or short `sha256` values. | Keep the pin rule under test. | Test target only. No effect on the app. |
| M | `YapToText/App/AppDelegate.swift` | The menu bar waveform tint is now fixed grey `0.62`. It no longer reads a stored visualizer color or accent. | Use one fixed theme. Keep the standby icon as a template. | Menu bar waveform only. The grey marks a live session. |
| M | `YapToText/Assets.xcassets/AccentColor.colorset/Contents.json` | The accent is now near-black in light mode. The accent is white in dark mode. | Use a fixed monochrome accent with safe contrast. | All views that use `Color.accentColor`. Prominent buttons keep a readable label. |
| M | `YapToText/Settings/GeneralSettingsView.swift` | The Appearance card is gone. The menu bar visualizer color picker is gone. The preset list and color bindings are gone. | Remove accent customization. | Settings > General only. No color control remains there. |
| M | `YapToText/Support/Help.swift` | The floating panel help no longer names colors. | Match the Dictation page. | Help text only. |
| M | `YapToText/UI/DesignSystem.swift` | `YapTheme` fixes the panel at white `0.06` and the wave at white `0.62`. The panel and wave getters return those values. The brand gradients use grey steps. | Put the fixed theme in one place. | Dictation pop-up, Quick Edit card, previews, and menu demos. Status colors keep their job. |
| M | `YapToText/UI/DictationPage.swift` | The Pop-up colors card is gone. Dead color bindings and the dead tint preview are gone. | Remove pop-up color customization. Keep layout and position controls. | Dictation page only. The live pop-up preview stays. |
| M | `YapToText/UI/PopupPreviews.swift` | The preview chrome base is now black at opacity `0.82`. | Show the real fixed theme in settings. | Dictation pop-up preview only. |
| M | `YapToText/UI/QuickEditPage.swift` | The Pop-up colors card is now a preview-only Pop-up card. Dead color bindings are gone. | Remove Quick Edit color customization. | Quick Edit page only. The live card preview stays. |
| M | `YapToText/UI/QuickEditTutorial.swift` | The onboarding picker keeps preview, layout, position, and menu bar icon. All color rows, strength rows, RGB rows, preset dots, and the accent cycle are gone. | Remove onboarding color customization. | Onboarding appearance step only. Choices apply at once. |
| M | `YapToText/UI/QuickEditWindow.swift` | The card gets a black base. The card content uses the dark scheme. | Keep the card black and readable in light mode. | Quick Edit card only. Text stays white on black. |
| M | `YapToText/UI/RecordingPanelView.swift` | The panel chrome gets a black base. The panel content uses the dark scheme. | Keep the panel black and readable in light mode. | Dictation pop-up only. Text stays white on black. |
| M | `YapToText/UI/WaveformView.swift` | The default ribbons use white and grey. A grey tint steps brightness only. | Give the wave one grey scale. Do not add color to a grey tint. | All waveform views that use the default style. The success and failure ring keeps green and red as a status signal. |
| M | `YapToText/UI/WelcomeView.swift` | The appearance step is now Pop-up layout. The aurora uses white and grey. | Name the step for the controls that remain. | Onboarding only. |
| M | `YapToTextTests/AccentContrastTests.swift` | The test now writes bright stored colors and checks the fixed result. A reload must hold `#0F0F0F` and `#9E9E9E`. | Keep the fixed theme under test. | Test target only. No effect on the app. |
| M | `YapToText.xcodeproj/project.pbxproj` | The app target Debug bundle ID is now `com.whoansi.habla.debug`. Release stays `com.whoansi.habla`. Test bundle IDs do not change. | Give the Debug build its own package, as with an Android debug build. The Debug app then runs beside the installed app and keeps its own container and permissions. | Debug builds and the test host only. `build.sh` passes the Release ID on the command line, so the daily build does not change. |

Files with the old name string that have no change, with reason:

- `YapToText/Audio/AudioRecorder.swift` keeps two dispatch-queue labels with
  the upstream name. They are internal labels. They are not a bundle ID, not a
  team ID, and not a permission key. The file is a high-risk transcription
  file. Do not edit it for a label.
- `YapToText/Support/SupportLinks.swift` and the About view keep upstream web
  links. A link opens only after a click. It is not a network call of the app
  and not an identifier of this build.
- `YapToText.xcodeproj/project.pbxproj` keeps the upstream team ID and test
  bundle ID. The Debug app bundle ID is `com.whoansi.habla.debug` in the
  project. The Release app bundle ID stays `com.whoansi.habla`. `build.sh`
  passes the Release ID on the command line and re-signs the product.
