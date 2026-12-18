---
name: vm-lane
description: >-
  Use for every hands-on Habla run in a VM when other agents may work on
  this host at the same time: QA, UI review, screenshots, bug
  reproduction, E2E checks. Reserve a private VM lane with
  Scripts/vm-lane.py. Do not share habla-debug with other agents.
---

# VM lanes

Apple permits two macOS VMs per Mac. `Scripts/vm-lane.py` treats these
two slots as lanes. `acquire` puts you in a FIFO queue. The call
returns only after a lane opens and your private VM has booted.
`release` deletes the VM and opens the lane for the next agent.

Facts:

- The lane VM is a clone of `habla-base`. Each agent gets its own VM,
  screen, clipboard, hotkeys, and audio state.
- The base holds the models, one warm Debug build (`~/habla-src`,
  `~/build`), the TCC grants for `com.whoansi.habla.debug`, and the
  GitHub proxy settings. It holds no Tailscale identity and no `gh`
  token. Do PR work on the host.
- `habla-debug` is a durable VM for the remote agent (Bungo). It eats
  one slot while it runs. Never stop, clone, or test in it.
- A lease lasts 120 minutes by default. An expired lease loses its VM
  without a warning. Run `heartbeat --lane <id>` before the lease ends.
  `acquire` sets `HABLA_VM_LANE` only in its own shell. A fresh shell
  has no lane id. A bare `heartbeat` or `release` then fails with
  `no such lane: None`. Pass `--lane <id>` from the `acquire` output,
  or run the command in the `acquire` shell.
- Exit code 75 from `acquire` means the wait timed out. Read `status`.
  Wait. Try again later. Do not start a raw `tart run`.

## Procedure

1. Reserve a lane. Use your branch name as the owner label. Mount
   your own worktree. This call can block for minutes in the queue:

   ```sh
   eval "$(python3 Scripts/vm-lane.py acquire --owner <branch> --workdir "$PWD")"
   ```

   This sets `HABLA_VM_NAME`, `HABLA_VM_IP`, `HABLA_VM_LANE`, and
   `HABLA_VM_SSH`. Save the output to a file if later shell calls need
   the values again.

2. Sync your sources and build in the guest. The warm `~/build`
   makes the build fast. A first build after a sync can fail within
   seconds for a transient reason. Run the build one more time before
   you treat a failure as real:

   ```sh
   tart exec "$HABLA_VM_NAME" /bin/zsh -lc '
     rsync -a --exclude .git --exclude build "/Volumes/My Shared Files/habla/" ~/habla-src/
     cd ~/habla-src
     xcodebuild build -project Habla.xcodeproj -scheme Habla -configuration Debug -derivedDataPath ~/build'
   ```

   Do not use `git clone` from the shared folder. A worktree `.git`
   file points at a host path. That path does not exist in the guest.

3. Launch the app. Drive it with the `yap.debug.*` hooks as AGENTS.md
   describes. Post each hook with a Swift helper in the guest. Post
   `yap.debug.marketing on` first.

4. Capture in the guest: `screencapture -x -l <window-id> /tmp/shot.png`.
   Copy the file to the shared folder with a unique dotfile name.
   Move it to the host `/tmp` at once. Delete the dotfile. Leave no
   screenshot in the worktree.

5. Release the lane when the run ends. Do this also after a failure.
   A fresh shell needs `--lane <id>`; the `acquire` shell reads
   `HABLA_VM_LANE` on its own:

   ```sh
   python3 Scripts/vm-lane.py release --lane "$HABLA_VM_LANE"
   ```

## Rules

- Never run raw `tart run`, `tart stop`, or `tart delete` on
  `habla-base`, `habla-debug`, or a lane VM you do not hold.
- Never add `--random-serial` to a clone. A new serial makes macOS
  show the Setup Assistant over the desktop.
- Never kill `mbuseragent` or the Setup Assistant in a guest. The
  kill ends the GUI login session. If a setup pane covers the
  desktop, release the lane and report the fault.
- Keep the lane only for the hands-on part of the task. Build and
  think outside the lane where you can.
- One guard for long runs: `python3 Scripts/vm-lane.py heartbeat --lane "$HABLA_VM_LANE"`.
  In a fresh shell, pass the lane id from the `acquire` output.

Queue design and defaults: `Scripts/vm-lane.py` and its `--help`.
Base image recipe: skill `habla-debug-vm`.
