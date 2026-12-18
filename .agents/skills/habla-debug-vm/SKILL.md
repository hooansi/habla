---
name: habla-debug-vm
description: >-
  Use for a hands-on Habla run in the durable habla-debug Tart VM, for a
  remote VM session over Tailscale, or to rebuild the habla-base lane
  image. Holds the boot, SSH, build, and capture steps. For parallel
  runs use the vm-lane skill instead.
---

# Durable VM: habla-debug

Facts:

- Tart: `/opt/homebrew/bin/tart`. VM `habla-debug` (`macos-tahoe-xcode`
  image). Guest user `admin`, password `admin`.
- The guest disk persists. `tart run habla-debug` boots the same disk.
  `tart stop` keeps it. Do not repeat Tailscale login, SSH keys, or the
  Git clone on a later boot. Do not boot the OCI base image rows.
- `tart exec habla-debug <command>` works. The form with `--` fails
  (exit 125).
- VM audio input is not proven. Do real-voice dictation on the host
  only on user request. Never play speech aloud to feed a guest
  microphone: guest audio output uses the host speakers.

## Local procedure

1. Start the VM with the repo and the staged models shared:

   ```sh
   tart run --dir=habla:/Users/whoansi/Development/habla --dir=models:"/Users/whoansi/Library/Application Support/Habla-bundled-models" habla-debug
   ```

   Use the graphics form for this durable VM.
2. Get the IP: `tart ip habla-debug`. Wait for a ping answer.
3. Connect with password-only SSH. Key offers break the login:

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

5. Build Debug. Check the bundle ID with `defaults read`. The guard
   test `RepoContractTests` pins the Debug and Release IDs.

   ```sh
   xcodebuild build -project Habla.xcodeproj -scheme Habla -configuration Debug -derivedDataPath ~/build
   defaults read ~/build/Build/Products/Debug/Habla.app/Contents/Info CFBundleIdentifier
   ```

6. Launch the app. Drive it with the `yap.debug.*` hooks. Find the
   full list in `Habla/App/AppDelegate.swift` (search `yap.debug`).
   Post each hook with a Swift helper via
   `DistributedNotificationCenter`, `deliverImmediately: true`.
   `notifyutil` does not reach it. Post `yap.debug.marketing on`
   first: it stops settings writes. For live-looking audio, post
   `yap.debug.fakemic` with object `on`, then `yap.debug.toggle`.
   The fake feed drives the spectrum and the level only. The recorded
   audio stays real. Post `yap.debug.fakemic` with object `off` at
   the end. Debug builds only.
7. Capture with `screencapture -x -l <window-id>` in the guest. Pull
   the file to host `/tmp` with `scp`. Quit the Debug app by its
   `.debug` ID. Leave the VM running. Stop it only when the user
   asks: `tart stop habla-debug`.

`~/habla-src` is a checkout of the shared host folder for a branch
that is not on GitHub yet. Models in the guest home folder are
already on the disk. The `--dir` shares exist only while `tart run`
has those flags.

## Remote agent: same VM

Muse (Bungo) uses this VM over Tailscale. The host Mac does not run
Tailscale. Node state is on the guest disk. A later boot rejoins the
same node. Do not run `tailscale up` again unless `tailscale status`
says `NeedsLogin`.

- DNS: `habla-debug.tail80ee71.ts.net`. SSH user: `admin`.
- Auth: the ed25519 key with comment `hatch` in
  `~/.ssh/authorized_keys`. Remote Login: On.
- Repo: `/Users/admin/AdLab`, branch `main`, remote
  `https://github.com/hooansi/habla.git`.
- Models: `~/Library/Application Support/Habla-bundled-models/`.
  The Core ML encoder folder must be there too. Copy it with `cp -R`
  when you stage models.
- Signing: the Apple Development identity is in the guest login
  keychain. `build.sh` pins its hash. Do not export the key again.

Connect:

```sh
ssh -o StrictHostKeyChecking=accept-new admin@habla-debug.tail80ee71.ts.net
```

The guest has no IPv4 route to the internet. Git and `gh` use HTTPS
through a CONNECT proxy on the host Tart bridge:
`http://192.168.64.1:8888`. Do not switch the remote back to
`git@github.com`. `gh` in the guest is logged in as `hooansi`. Do
not print that token. Do not use `tart ip` for this path. Do not
send the VM password to the remote agent. Do not install a second
key. If SSH fails, the VM is stopped or the host Mac is asleep. Ask
the user to start the VM. The remote agent cannot start Tart.

## Rebuild the lane base image

Do this after an Xcode or image change. Never test in the base.

1. Clone the image: `tart clone ghcr.io/cirruslabs/macos-tahoe-xcode:latest habla-base`.
   Set the display: `tart set habla-base --display 1440x900pt`.
2. Boot it headless with the repo and models shares (`--dir`). In
   the guest: set the three host names to `habla-base`, turn Remote
   Login on, set sleep to off, set the git proxy values.
3. Copy the models and the sources (`~/habla-src`). Run one Debug
   build to `~/build`. This warms the cache for every clone.
4. Copy the two `com.whoansi.habla.debug` TCC rows (Microphone,
   user database; Accessibility, system database) from a guest that
   holds the grants. SIP is off in this image. Plain `sqlite3`
   imports work.
5. Stop the Setup Assistant for good. Set each `DidSee*` key in
   `com.apple.SetupAssistant` to true. Set
   `MiniBuddyShouldLaunchToResumeSetup` to false. Set
   `LastSeenBuddyBuildVersion` to the current build. Reboot the
   guest. Confirm that a screenshot shows a plain desktop.
6. Stop the base: `tart stop habla-base`. Run it only to rebuild it.
