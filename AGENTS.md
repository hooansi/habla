# Agent instructions

Read this file before a hands-on run or a PR screenshot.
Product facts are in `FORK.md`.

## Hands-on runs: use the Tart VM

Run the app by hand only in the VM. This covers dogfooding, QA,
exploratory tests, manual verification, acceptance checks, bug
reproduction, regression hunts, UI review, and E2E tests.
Run unit tests on the host: `xcodebuild test`. Unit tests need no VM.
A test build on the host can quit the installed app, share its settings,
and fight its hotkeys.

Facts:

- Tart 2.42.0: `/Applications/tart.app`. CLI: `/opt/homebrew/bin/tart`.
  Get new versions from `cirruslabs/tart` GitHub releases.
- VM: `habla-debug` (`macos-tahoe-xcode` image, 140 GB).
  Guest: macOS 26, user `admin`, password `admin`. Use SSH.
  `tart exec` fails on this image (exit 125). Do not retry it.
- The Debug app is `com.whoansi.habla.debug`. It has its own container,
  settings, and TCC grants. Host state stays clean.
- VM audio input is not proven. Do real-voice dictation on the host
  only on user request.
- Run stack commands as `GH_REPO=hooansi/habla gh stack ...`.
  Without the pin, `gh` picks the upstream repo and fails.

Procedure:

1. Start the VM. Share the repo and the staged models:

   ```sh
   tart run --dir=habla:/Users/whoansi/Development/habla --dir=models:"/Users/whoansi/Library/Application Support/YapToText-bundled-models" habla-debug
   ```

   Use the graphics form. The `--no-graphics` form gave no IP.
2. Get the IP: `tart ip habla-debug`. Wait for a ping answer.
3. Connect. Use password-only SSH. Key offers break the login:

   ```sh
   sshpass -p admin ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no -o IdentitiesOnly=yes admin@<ip>
   ```

4. In the guest, clone the branch and copy the models:

   ```sh
   git clone "/Volumes/My Shared Files/habla/.git" ~/habla-src
   cd ~/habla-src && git checkout <branch>
   mkdir -p ~/Library/Application\ Support/YapToText-bundled-models
   cp "/Volumes/My Shared Files/models/"* ~/Library/Application\ Support/YapToText-bundled-models/
   ```

5. Build Debug. The product must read `com.whoansi.habla.debug`:

   ```sh
   xcodebuild build -project YapToText.xcodeproj -scheme YapToText -configuration Debug -derivedDataPath ~/build
   defaults read ~/build/Build/Products/Debug/YapToText.app/Contents/Info CFBundleIdentifier
   ```

6. Launch the app. Drive it with the `yap.debug.*` hooks
   (`stagepanel`, `qestage`, `welcome`, `goto`). Post each hook with a
   Swift helper via `DistributedNotificationCenter`,
   `deliverImmediately: true`. `notifyutil` does not reach it.
   Post `yap.debug.marketing on` first: it stops settings writes.
7. Capture with `screencapture -x -l <window-id>` in the guest.
   Pull the file to the host `/tmp` with `scp`. Attach it (next section).
   Quit the Debug app by its `.debug` ID. Stop the VM: `tart stop habla-debug`.

## PR screenshots: attach, never commit

Golden rule: never commit a screenshot. No folder, no hosting branch,
no external host. Save to `/tmp`, upload, embed, delete the local file.

1. This repo has `gh` 2.101.0. Use `--attach` (needs 2.99.0+).
   Write the body to a file. Reference each shot: `![Before](./before.png)`.
2. Attach with the same path: `--attach './before.png#Before the change'`.
   The text after `#` is alt text. `gh` rewrites the reference to the
   hosted URL. Limit: 50 files per command, 10 MB per image.
3. Check the frame first: no keys, tokens, passwords, customer data,
   or other projects. An upload has no delete API.
4. Verify the rendered body. Do not curl the asset URL:

   ```sh
   gh api repos/OWNER/REPO/issues/comments/<id> -H 'Accept: application/vnd.github.html+json' --jq .body_html
   ```

5. Delete the local files. `git status` must show no screenshot.

Fallback: the `uploads.github.com` endpoint is undocumented. Use it
only when `--attach` fails. Do not reverse-engineer a replacement.
