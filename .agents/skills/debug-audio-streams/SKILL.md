---
name: debug-audio-streams
description: Prove audio continuity during Habla muffle and dictation by capturing system output into 50 ms level bins and reading the time series, instead of trusting ears or plain logs.
---

# Debug Audio Streams

Use this skill when audio drops, pauses, goes silent, or changes quality during
dictation or muffle sessions, and the question is what the output actually did
over time. Do not debug from perception alone. Capture the stream, export the
bins, and read the numbers.

## Principle

- The ears report a drop. The bins prove it and locate it in time.
- One time series answers three questions: Did output stop? When? On which link?
- Always compare the raw mix, the muffle replay, and the route in the same run.

## Tools in this repo

- The level probe lives in `Habla/Audio/AudioLevelProbe.swift`. It is Debug-only.
  Release builds contain no probe. Never ask for probe data from a Release build.
- The muffle replay bins come from `MuffleProcessor` level bins (Debug-only).
- Drive the probe with debug hooks in `AppDelegate`: `yap.debug.probestart`,
  `yap.debug.probestop`, `yap.debug.muffletest` (plain = engage, `off` = release).
- Post hooks with a small Swift helper through `DistributedNotificationCenter`
  with `deliverImmediately: true`. `notifyutil` does not reach the app.
- Fault lines go to the unified log: subsystem `com.whoansi.habla`, category
  `muffle`. Release keeps these lines. The Debug tracer also writes
  `yapdiag.log` in the Debug app container under `Library/Logs`.
- The CSV lands beside it: `Library/Logs/muffle-probe.csv` in the same container.

## The data

Each row is one 50 ms bin. Columns:

| Column | Meaning |
|---|---|
| `t` | Seconds since probe start |
| `mix_rms`, `mix_peak` | Raw system mix from an observer tap (what apps send) |
| `replay_rms`, `replay_peak` | What the muffle chain writes to the device |
| `replay_in_rms` | What the muffle chain receives |
| `depth` | Filter depth: 0 = open, 1 = fully muffled |
| `engaged` | 1 while a session muffles or eases out |
| `route_hz`, `route_ch` | Output rate and channels: 44100/2 = music link, 16000/1 = voice link |
| `route_running` | HAL reports the output running |
| `volume` | Default output volume scalar, -1 when the device has none |
| `sw_rms`, `sw_peak` | Per-app tap of Superwhisper (`com.superduper.superwhisper`) when it runs |

## Procedure

1. Quit every other Habla build. Two tap chains fight and the data lies.
2. Wear the headset. Buds on a table kill the mic and churn the route.
3. Confirm the Bluetooth headset is the default output. Speakers break the test
   condition: no profile flip exists on speakers.
4. Build and launch the Debug app. Wait for `chain prewarmed on <device>` in
   `yapdiag.log`.
5. Start music or a test tone on the headset.
6. Post `yap.debug.probestart`. Wait 3 s for a clean baseline.
7. Post `yap.debug.muffletest`, or dictate once with the real hotkey. Wait 6 s.
8. Post `yap.debug.muffletest off`, or stop the dictation. Wait 7 s. The release
   holds through the profile flip and eases out after it.
9. Post `yap.debug.probestop`. Read `muffle-probe.csv` from the Debug container.

## Read the result

Run this on the CSV. It counts silent replay bins and finds the route flips:

```sh
python3 - "$CSV" <<'EOF'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
vals = [float(r["replay_rms"]) for r in rows if r["replay_rms"] not in ("", None)]
silent = sum(1 for v in vals if v < 0.001)
print(f"replay bins={len(vals)} silent={silent}")
for a, b in zip(rows, rows[1:]):
    if a["route_hz"] != b["route_hz"]:
        print(f"route flip at t={b['t']}: {a['route_hz']} -> {b['route_hz']}")
EOF
```

Apply these criteria:

- Continuous muffle: depth near 1, engaged = 1, and zero silent replay bins.
- Cold-chain priming gap: silent bins only in the first ~0.3 s after a cold
  engage. Fix by keeping the chain warm, not by tuning the filter.
- Profile flip: `route_hz` drops 44100 -> 16000 when a headset mic opens, and
  returns when the mic closes. The flip itself is expected. Silence around it
  is the bug.
- Ease-out complete: depth returns to 0 after `route_hz` is back on the music
  link.

## Fault lines in the log

The muffle logs one stats line per second while engaged:
`io callbacks=N/s inPeak=X outPeak=Y depth=Z`. Read it as a fault tree:

- `callbacks=0/s`: the aggregate IO cycle is dead. The route flipped under the
  chain. The chain must swap to the new format.
- `inPeak=0` with callbacks running: the tap delivers silence. Check the tap
  and its exclusion list.
- `outPeak=0` with `inPeak>0`: the write path loses the sound. Check the
  aggregate subdevice and stream layout.

## Symptom table

| Symptom in the bins | Cause | Fix direction |
|---|---|---|
| Replay silent for the whole session | IO cycle died at the flip, direct path muted | Swap the chain on route change; fail open with `.mutedWhenTapped` |
| Silent bins only at engage | Cold chain priming (~0.3 s) | Keep the chain warm at depth 0 |
| Drop at stop, then good quality | Release tore down before the flip back | Hold the replay through the flip; ease out on the music link |
| Early release while music plays | One false HAL idle reading | Require sustained idle (1.5 s) before release |
| Filter sounds wrong on the voice link | Coefficients computed at the wrong rate | Configure the filter at the device rate, not the tap rate |
| Music pauses instead of muffling | Pause setting wins over muffle | Muffle takes precedence; substituted-mic sessions skip Pause |

## Compare with another app

- To capture a reference app (Superwhisper), run it alone. Do not run Habla at
  the same time: the hotkeys and taps conflict.
- The probe taps the app's own process output into `sw_rms`. Beeps and replay
  show there. Silence there means the app does not replay system audio at all.
- Read its route columns in the same run. If its `route_hz` also drops to
  16000, its smoothness comes from another input source, not from the link.
- Check which input device it uses before crediting its playback path.

## Pitfalls

- Synthetic key events do not reach the hotkey listener (Accessibility trust).
  Use the debug hooks, or a physical keypress.
- Read the bins before teardown. Teardown resets the meters.
- A tap-only aggregate has no clock and never runs its IO cycle. Give the
  aggregate the output device as a subdevice.
- The probe CSV writes only on `probestop`. A killed app leaves no CSV.
- Treat one idle reading as noise. The HAL lies during renegotiation.
- Keep the CSV and screenshots out of git. They are local evidence, not source.
