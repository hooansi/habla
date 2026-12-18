# Habla

**Free, local, private dictation for Mac.**

People are typing less and dictating more these days, especially prompts.
Most apps have some built-in transcription now, but it works differently in
every app, and each one starts from zero. Habla is one dictation layer
across all of them: the same key, the same cleanup, and one central
dictionary, so the names and terms you teach it once just work in every app.

Habla is a customized fork of the open source dictation app first made by
[Ryleigh Newman](https://ryleighnewman.com). What is changed in this version:

- **Text lands faster.** While you speak, Habla already transcribes
  finished chunks at your natural pauses, and the bundled speech model runs
  its encoder on the Neural Engine (200 ms per 30-second window, vs 550 ms
  the usual way). When you stop, only the tail is left, so even a
  minutes-long dictation lands almost at once.
- **Music keeps playing, muffled.** Instead of pausing the music while
  you dictate, Habla muffles it, as if it were playing in the next room. The
  moment you finish, it is back at full quality. No pause, no jolt.
- **It works from the first launch.** Whisper Large v3 Turbo for speech and
  Phi-3.5 Mini for cleanup ship inside the app. It works offline out of the
  box, and there is nothing to download to get started.
- **Stripped down, basic setup.** Nothing extra, and the defaults are
  simple: no audio saved by default (text history only), one simple
  black-and-grey look, and model downloads pinned to fixed versions and
  checked by hash.
- **It lives in the menu bar.** Close the window and the Dock icon goes
  away. Habla stays one click, or one key, away, and out of sight the
  rest of the time.

Full list and reasons: [FORK.md](FORK.md).

![Habla home window: Tap to Talk, the day count, and the last dictation](docs/images/home.png)

<img src="docs/images/listening.png" width="640" alt="Dictation panel: a live dot wave, the elapsed time, and a stop button">

<img src="docs/images/menu-bar.png" width="340" alt="Menu bar popover: Tap to Talk, mode and microphone pickers, and recent dictations">

## What it does

- **Dictate anywhere.** One key in any app, text at your cursor. Tap to
  start and stop, or hold to talk, and remap the key to anything.
- **Auto mode.** Habla reads each dictation and shapes it for where it is
  going: an email comes out as an email, a quick message stays casual.
- **Modes for everything.** Raw, Clean Up, Email, Note, Message, and Code
  Comment are built in, each one editable, and you can make your own.
  Press 1 to 9 mid-dictation to switch.
- **Quick Edit.** Select text in any app and just say the change, shorten
  it, fix the tone, translate it. The result replaces the selection.
- **It fits right in.** Dictate into the middle of a sentence and the case,
  spacing, and punctuation adapt to the words around your cursor.
- **It learns your words.** One dictionary fixes the names it mishears,
  everywhere. Voice commands type any text when you say a phrase.
- **Nothing gets lost.** Every dictation is kept on your Mac, with
  playback, search, and export. It also transcribes audio and video files.
- **Made to be usable by everyone.** Habla works with VoiceOver, Voice
  Control, and Full Keyboard Access, and it speaks 27 languages.

## Requirements

- macOS 14 or later on Apple Silicon.
- Microphone access, so it can hear you.
- Accessibility access, so it can type into other apps. Without it, your
  words are copied to the clipboard instead.

## Privacy

Audio and text stay on your Mac, no account, no analytics, no tracking.
History is a local file, and this fork saves no audio by default. The only
network call the app can make is a model download that you start yourself.
The full policy is in [PRIVACY.md](PRIVACY.md), and the source is all here
under GPL-3.0, so none of it has to be taken on faith.

## Build

```bash
git clone https://github.com/hooansi/habla.git
cd habla
./build.sh            # build and sign
./build.sh --install  # install to /Applications/Habla.app
```

You need Xcode 26 or later and the staged models.
See [FORK.md](FORK.md) for the model list and build details.

## More

- Release notes: [CHANGELOG.md](CHANGELOG.md)
- License: GPL-3.0, see [LICENSE](LICENSE)
