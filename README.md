# Habla

**Free, open source speech to text for Mac. Runs entirely on your Mac, with on-device AI cleanup.**

Habla turns your voice into text in any app on your Mac. Press one key, talk, and
your words land wherever your cursor is, cleaned up and punctuated, with the speech model
and the cleanup model running on the Mac itself. Nothing ever leaves your machine: no
account, no cloud, no subscription, no word cap.

It is a private fork of the open-source macOS dictation app originally created by
[Ryleigh Newman](https://ryleighnewman.com). See [PRIVACY.md](PRIVACY.md) for what the
app does and does not collect, and [FORK.md](FORK.md) for fork details.

## Overview

Tap Right Command anywhere on your Mac, say what you want to write, and tap again. The
speech model (Whisper Large v3 Turbo) and the cleanup model (Phi-3.5 Mini) both ship
inside the app, so it works offline from the first launch. Auto mode reads each dictation
and shapes it for where it is going, Quick Edit rewrites any selected text by voice, and
everything else in the sidebar is optional.

## What's new in 1.5.4

- Habla is now in 27 languages: English, then Arabic, Chinese (Simplified and Traditional), Czech, Danish, Dutch, Finnish, French, German, Hebrew, Hungarian, Indonesian, Italian, Japanese, Korean, Norwegian, Polish, Portuguese (Brazil), Russian, Slovak, Spanish, Swedish, Thai, Turkish, Ukrainian, and Vietnamese. Pick one in Settings > General, or let it follow your Mac
- Improved VoiceOver and Voice Control support: every control, slider, color swatch, and pop-up element now has a spoken name, the dictation pop-up and Quick Edit card are announced by name, and the keyboard focus ring is back for Full Keyboard Access
- Fixed a crash when Intelligent Insert put your clipboard back after a slow app, such as Gmail in Safari
- Fixed long dictations going silent partway through: if the microphone stops sending audio, Habla restarts it within seconds and the dictation keeps going
- Your words land in the app you switched to while talking, and never in a window that only popped up while they were being transcribed
- Inserting into an empty text field, such as a Slack or Messages composer, no longer waits several seconds: Intelligent Insert's read of the surrounding text returns at once when the field answers with nothing
- Dictating over a selected word in a web app replaces the word again, instead of landing after it when the page is slow to answer
- Digits spoken one at a time, such as a verification code, go in as bare digits
- A long dictation that loops a pair of sentences is caught, and cleanup output that grows past the dictation, repeats it, or stops mid-sentence is replaced by the raw transcript
- Dictations longer than 30 seconds no longer lose words at each 30-second mark, or their final second: the audio is now cut at pauses before transcription
- Clean Up output that leaves off the end of a dictation is replaced by the full transcript, for increased precision on long passages

Full release history in [CHANGELOG.md](CHANGELOG.md).

## A tour

![Powerful local dictation!](Marketing/posters/01-hero.jpg)

Open Habla and the whole app is on one screen: your dictation and Quick Edit keys,
Intelligent Insert, the after-transcription switches, and your stats. The floating panel
shows your voice as a live wave while you talk, in whichever layout you like.

![I created this because my hands don't work](Marketing/posters/02-punchline.jpg)

Habla is an accessibility tool first. One key runs everything, that key can be any
key, and dictation can fully replace typing. It works alongside VoiceOver, Voice Control,
and Full Keyboard Access.

![Edit anything by voice](Marketing/posters/03-quick-edit.jpg)

Select some text in any app, tap your Quick Edit key, and say the change: shorten it,
fix the tone, capitalize it, translate it. The result lands right where the selection
was. Small, exact requests like "change this to Thursday" are instant and skip the AI.

![It hears you through anything](Marketing/posters/04-listening-engine.jpg)

Background noise is removed before transcription, quiet voices are lifted to full
clarity by measuring your voice against the room, and the decoder digs deeper when the
room gets loud. Whispering next to a running 3D printer transcribes cleanly.

![It fits right in](Marketing/posters/05-intelligent-insert.jpg)

Intelligent Insert reads the words around your cursor before your text lands. Dictate a
phrase into the middle of a sentence and it starts lowercase, takes one clean space, and
leaves no stray period behind.

![Teach it your words](Marketing/posters/06-personalize.jpg)

Dictionaries fix the names it mishears, and fixing the same word twice makes the app
offer to remember it. Commands type anything you say: "insert phone number" types your
real number, "insert smiley face" types the emoji.

![The whole app, right in your menu bar](Marketing/posters/07-menubar.jpg)

Click the Habla icon to start a dictation, switch mode or microphone, transcribe a file,
regenerate your last dictation as any mode, or insert it again. The icon turns
red while recording, shows a spinner while transcribing, and flashes green when your text lands.

![AI pipelines, tuned your way](Marketing/posters/08-ai-pipelines.jpg)

Every mode is its own pipeline: transcription, dictionaries, cleanup model, output style.
Raw Transcription, Clean Up, Note, Email, Message, and Code Comment are built in, every one is
editable in plain language, and you can press 1 to 9 mid-dictation to switch, or let
Auto pick for you.

![Watch the pipeline work](Marketing/posters/09-pipeline-live.jpg)

Every dictation keeps its receipts: the audio, what the speech model heard, what the AI
delivered, and the model, mode, and timings behind it. Every dictation is saved on your
Mac with playback, search, and export, and if the app or the Mac dies mid-sentence, the
audio survives and is transcribed on the next launch.

![Nothing leaves your Mac](Marketing/posters/10-privacy.jpg)

On-device speech recognition, local AI models built in, no analytics, no tracking, no
accounts. The code is open source under GPL-3.0, so every one of those claims can be
checked instead of trusted.

## How it compares

| | Habla | Wispr Flow | superwhisper | MacWhisper | Apple Dictation |
|---|---|---|---|---|---|
| Cost | Free, forever | Subscription | Free tier, paid tiers | Paid, one time | Free |
| Where your voice goes | Never leaves your Mac | Cloud | Local or cloud | Local | Local |
| Open source | Yes, GPL-3.0 | No | No | No | No |
| Works offline | Yes, from first launch | No | Yes | Yes | Yes |
| AI cleanup of what you said | Yes, on device | Yes | Yes | Yes | No |
| Edit selected text by voice | Yes | No | No | No | No |
| Account required | No | Yes | No | No | No |
| Built for accessibility | Yes, VoiceOver and Voice Control | Not stated | Not stated | Not stated | Yes |

## Everything it does

- **Dictate anywhere.** One tap of Right Command starts dictation in any app, and the
  text is typed right at the cursor. Tap to toggle or hold to talk, pause with Space,
  cancel with Esc, and remap the key to anything.
- **Intelligent Insert.** Dictate into the middle of a sentence and the case, spacing,
  and punctuation adapt to the text around your cursor. Dictate over a selection and the
  replacement takes its shape. Turn it off per app if an app dislikes it.
- **Quick Edit.** Select text in any app, tap your Quick Edit key, and say the change.
  Rewrite, shorten, fix tone, translate, or swap a word exactly as you say it.
- **Auto mode.** It reads each dictation and picks the right format on its own: an email
  comes out as an email, a quick message stays casual, everything else is cleaned up.
  End with "make that formal" or "as a bullet list" and it follows the instruction.
- **Modes for everything.** Raw Transcription, Clean Up, Email, Note, Message, Code Comment, or
  write your own with custom instructions and give each app its own default. Press 1
  through 9 mid-dictation to switch.
- **Send it for me.** Choose a key per app (Return or Command Return) that is pressed the
  moment your words land, so a dictated message goes out on its own.
- **Hears you through anything.** Background-noise removal, adaptive amplification that
  measures your voice against the room, and deeper decoding when it gets loud.
- **Fully on device.** The speech model and the cleanup model ship inside the app. It
  works offline from the first launch. Bring your own Whisper or GGUF model if you like,
  and let the models follow your power source on the Energy page.
- **Teach it your words.** Dictionaries fix the names it mishears. Commands type anything
  you say. Say "add this to my dictionary" over a selection and it is learned.
- **Never lose a word.** Crash recovery rescues interrupted dictations. Full history with
  playback, search, export, and statistics, all computed locally.
- **Transcribe any file.** Drop in audio or video, get the text.
- **27 languages.** The app speaks yours: pick one in Settings, or let it follow your Mac.
- **Built for accessibility.** Works with VoiceOver, Voice Control, and Full Keyboard
  Access, one key runs everything, and dictation can fully replace typing.

## Requirements

- macOS 14 (Sonoma) or later, Apple Silicon. On macOS 26 the interface picks up the new Liquid Glass look.
- Xcode 26+ to build from source.
- AI modes use the bundled Phi-3.5 Mini model. On macOS 26 you can choose Apple Intelligence for cleanup
  instead. Raw Transcription needs neither.

## Permissions

- **Microphone (required):** so it can hear you.
- **Accessibility (required for automatic pasting):** macOS only lets apps with this
  permission type into other apps. Without it, Habla still transcribes everything and
  copies the result to your clipboard.

## Privacy

The formal policy is in [PRIVACY.md](PRIVACY.md); the short version:

- Audio is processed on device and is never uploaded.
- History stores your transcripts as JSON in the app's own container on your Mac, and
  optionally the audio of each dictation next to them so you can play a recording back.
  Turn off "save audio with history" in Settings to keep text only, choose how much
  history is retained, or delete any entry, and its audio is removed with it.
- No network calls in normal use. The only exception is a model download you start yourself. No analytics,
  no account, no tracking of any kind.
- The entire source is here, so none of this has to be taken on faith.

### The boring details

- **Audio.** Captured from the microphone, transcribed in memory on your Mac. While a
  dictation is running, the audio is also written to a file inside the app's sandboxed
  container as a crash-recovery net. With "save audio with history" on that file is kept
  alongside the History entry for playback; with it off, the file is deleted the moment
  the dictation ends.
- **Raw transcript.** What the speech model heard, before any cleanup. Kept in History
  (alongside the cleaned text) so you can always compare the two: each entry has a
  "Show what was heard" toggle. History is a plain JSON file in the app's container:
  `~/Library/Containers/.../Data/Library/Application Support/Habla/history.json`.
- **Cleaned text.** Produced on device by the bundled local model, or by Apple Intelligence if you
  choose it on macOS 26. The prompt and your text never leave the machine.
- **Model downloads.** The ONLY network traffic the app can generate, and only when you
  explicitly click a download button: models are fetched over HTTPS from Hugging Face and
  stored in the app's container. No request carries anything about you or your dictations.
- **Crash logs.** Standard Apple crash reporting only, governed by your macOS analytics
  settings. The app has no crash SDK of its own and phones home to nothing.
- **Update checks.** None.
- **Settings, dictionaries, modes.** JSON files in the same sandboxed container. Deleting
  the app deletes all of it.

## Building

```bash
git clone https://github.com/hooansi/habla.git
cd habla
./build.sh
```

Or open `Habla.xcodeproj`, select the `Habla` scheme, and press Cmd-R for Debug.

## Questions people ask

**Is there a free alternative to Wispr Flow?**
This is one. Habla does the same job, costs nothing, and runs on your Mac instead of a
server, so there is no subscription and no account.

**Is there an open-source superwhisper alternative?**
Yes. The whole app is here under GPL-3.0, including the speech and AI pipeline, so you can
read exactly what happens to your voice.

**Does it work offline?**
Yes, from the first launch. The speech model and the AI cleanup model are inside the app.

**Does my voice get sent anywhere?**
No. There are no network calls at all unless you click a button to download an optional
model. The Privacy section above documents every byte.

**Is it really free? What is the catch?**
No catch. No paid tier, no locked features, no ads, no data collection. I built it
because I need it, and charging disabled people for the ability to type felt wrong.

**Which Macs does it run on?**
macOS 14 (Sonoma) or later on Apple Silicon.

## Support

Habla is free with no locked features. Bug reports and ideas are welcome in Issues.
