# Agent instructions

This file tells agents how to work in this repo. Product facts and fork
decisions live in `FORK.md`. Read this file before you run the app by hand
or put screenshots on a pull request.

## Hands-on runs: use the Tart VM

Use the VM for every session that runs the app by hand. The rule covers
dogfooding (daily use of a test build), QA and exploratory test sessions,
manual verification of a change, acceptance checks, bug reproduction,
regression hunts, UI and screenshot review, and end-to-end (E2E) tests.
Unit tests need no VM: run them with `xcodebuild test` on the host.
Do not run a test build on the host desktop for any hands-on purpose.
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
  Do real-voice dictation on the host only after a user request: VM audio
  input is not proven.
- PR stacks: run `gh stack` as `GH_REPO=hooansi/habla gh stack ...`.
  Without the pin, `gh` resolves the upstream repo and fails.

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
   Pull each file to the host with `scp` into `/tmp`. Attach it to the PR
   (next section). Delete the local file after upload. Quit the Debug app
   at the end (`tell application id "com.whoansi.habla.debug" to quit`).
7. Stop the VM from the host: `tart stop habla-debug`. Leave the VM disk in
   place for the next run.

## PR screenshots: attach, never commit

Never commit screenshots to the repo to show them on a pull request. Do not
put them in `docs/`, `.github/`, `assets/`, or any other folder. Do not make
a branch to host them. Do not use external image hosts for private-repo
shots. Save each shot outside the repo (`/tmp`), upload it to GitHub, embed
the returned URL, then delete the local file.

Method: `gh` 2.99.0 and later has `--attach` on `pr create`, `pr edit`,
`pr comment`, `issue create`, `issue edit`, and `issue comment`. This repo
has `gh` 2.101.0. Use `--attach`.

1. Write the PR body or comment to a file. Reference each local shot:
   `![Before the change](./before.png)`.
2. Attach each file with the same path: `--attach './before.png#Before the change'`.
   The text after `#` is the alt text. A reference in the body keeps its own
   alt text. `gh` uploads the file to `user-attachments` storage and rewrites
   the reference to the hosted URL. A file with no reference in the body goes
   to the end of the text.
3. Attach many files in one command: repeat `--attach`. The limit is 50
   files per command. Images go up to 10 MB. Compress or trim first.
4. Check the frame before upload: no API keys, tokens, passwords, cookies,
   token URLs, customer names, other projects, or personal data. An upload
   has no delete API. It stays even with no reference.
5. Verify the rendered body, not the asset URL:

   ```sh
   gh api repos/OWNER/REPO/issues/comments/<id> -H 'Accept: application/vnd.github.html+json' --jq .body_html
   ```

   Count the `<img` tags. A direct `curl` of the asset URL can return 404
   on a private repo before render.
6. Delete the local files. Check `git status`: no screenshot file may stand
   in the repo.

Fallback: the direct `uploads.github.com/user-attachments/assets` endpoint
is undocumented and can change. Use it only if `gh --attach` is missing or
fails. Do not reverse-engineer a replacement. Report the failure.
