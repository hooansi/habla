# Agent instructions

Read this file before a hands-on run, a remote VM session, or a PR screenshot.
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
  Guest: macOS 26.6.2, Xcode 27.2, user `admin`, password `admin`.
  Use SSH from the host. `tart exec habla-debug <command>` also works.
  The form `tart exec habla-debug -- <command>` fails (exit 125).
- The guest disk persists at `~/.tart/vms/habla-debug/disk.img`.
  `tart run habla-debug` boots this same disk. `tart stop` keeps it.
  A new VM appears only after `tart clone` or `tart delete habla-debug`.
  The OCI rows in `tart list` are the base image. Do not boot them
  for this work. Do not repeat Tailscale login, SSH keys, or the
  Git clone on a later boot.
- The Debug app is `com.whoansi.habla.debug`. It has its own container,
  settings, and TCC grants. Host state stays clean.
- VM audio input is not proven. Do real-voice dictation on the host
  only on user request.
- Run stack commands as `GH_REPO=hooansi/habla gh stack ...`.
  Without the pin, `gh` picks the upstream repo and fails.

Procedure:

1. Start the VM. Share the repo and the staged models:

   ```sh
   tart run --dir=habla:/Users/whoansi/Development/habla --dir=models:"/Users/whoansi/Library/Application Support/Habla-bundled-models" habla-debug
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
   mkdir -p ~/Library/Application\ Support/Habla-bundled-models
   cp -R "/Volumes/My Shared Files/models/"* ~/Library/Application\ Support/Habla-bundled-models/
   ```

5. Build Debug. The product must read `com.whoansi.habla.debug`:

   ```sh
   xcodebuild build -project Habla.xcodeproj -scheme Habla -configuration Debug -derivedDataPath ~/build
   defaults read ~/build/Build/Products/Debug/Habla.app/Contents/Info CFBundleIdentifier
   ```

6. Launch the app. Drive it with the `yap.debug.*` hooks
   (`stagepanel`, `qestage`, `welcome`, `goto`). Post each hook with a
   Swift helper via `DistributedNotificationCenter`,
   `deliverImmediately: true`. `notifyutil` does not reach it.
   Post `yap.debug.marketing on` first: it stops settings writes.
7. Capture with `screencapture -x -l <window-id>` in the guest.
   Pull the file to the host `/tmp` with `scp`. Attach it (next section).
   Quit the Debug app by its `.debug` ID. Leave the VM running.
   Stop it only when the user asks: `tart stop habla-debug`.

`~/habla-src` is a checkout of the shared host folder for a branch
that is not on GitHub yet. The durable GitHub checkout is `~/AdLab`
(next section). Models in the guest home folder are already on the
disk. The `--dir` shares exist only while `tart run` has those flags.

## Remote agent: same VM

Muse (Bungo) uses this same VM over Tailscale. The host Mac does not
run Tailscale. Bungo joins the tailnet from its own machine.

The node state is on the guest disk (`/Library/Tailscale`). A later
boot rejoins the same node. Do not run `tailscale up` again unless
`tailscale status` says `NeedsLogin`.

- Name: `habla-debug`
- DNS: `habla-debug.tail80ee71.ts.net`
- IP: `100.69.43.54` (use the DNS name; this IP belongs to the node)
- SSH user: `admin`
- Auth: the ed25519 key with comment `hatch` in `~/.ssh/authorized_keys`
- Remote Login: On
- Repo: `/Users/admin/AdLab`, branch `main`, remote `https://github.com/hooansi/habla.git`
- Models: `~/Library/Application Support/Habla-bundled-models/` (both files are present). The Core ML encoder folder `ggml-large-v3-turbo-encoder.mlmodelc` must be there too. Copy it with `cp -R` when you stage models.
- Signing: the Apple Development identity `AF507C74BF2B2E80EEE0D9116722D721F210DEB1` is in the guest login keychain. `build.sh` uses this hash. Do not export the key again.

The guest has no IPv4 route to the internet. GitHub SSH on port 22 times out.
Git and `gh` use HTTPS through a CONNECT proxy on the host Tart bridge:
`http://192.168.64.1:8888`. The host agent
`com.whoansi.habla-vm-github-proxy` starts that proxy at login.
The script is `~/.grok/habla-vm-github-proxy.py` on the host.
Do not switch the remote back to `git@github.com`.
`gh` in the guest is logged in as `hooansi`.
Do not print that token. The guest copy is the same token as the host `gh` login.

Connect:

```sh
ssh -o StrictHostKeyChecking=accept-new admin@habla-debug.tail80ee71.ts.net
```

Do not use `tart ip` for this path. That address is local to the host
and can change. Do not send the VM password to the remote agent.
Do not install a second key.

If that SSH fails, the VM process is stopped or the host Mac is asleep.
Ask the user to start the VM with the `tart run` command above.
The remote agent cannot start Tart.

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
