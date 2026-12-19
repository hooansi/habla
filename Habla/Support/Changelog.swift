import Foundation

/// The in-app release notes: one entry per shipped (or in-progress) version, newest first.
/// The Home header shows the CURRENT bundle version; clicking it opens this list. Add a new
/// entry here as part of preparing each release.
enum Changelog {
    struct Entry: Identifiable {
        var id: String { version }
        let version: String
        let points: [LocalizedStringResource]
        var texts: [String] { points.map { String(localized: $0) } }
    }

    /// The running app's own version string, stamped dynamically from git tags (or CHANGELOG.md).
    /// The What's New gate: the marketing version alone, so a rebuild or build bump
    /// within the same version never shows the sheet again.
    static var whatsNewKey: String {
        nonEmptyInfoString("HablaForkVersion")
            ?? nonEmptyInfoString("CFBundleShortVersionString")
            ?? "1.0"
    }

    static var currentBuild: String? {
        if let forkBuild = nonEmptyInfoString("HablaForkBuild") {
            return forkBuild == "0" ? nil : forkBuild
        }
        return nonEmptyInfoString("CFBundleVersion")
    }

    static var currentVersion: String {
        if let build = currentBuild {
            return "\(whatsNewKey) (\(build))"
        }
        return whatsNewKey
    }

    static var gitBuildNote: String? {
        guard let commit = nonEmptyInfoString("HablaGitCommit"),
              let tag = nonEmptyInfoString("HablaGitTag"),
              let aheadString = nonEmptyInfoString("HablaGitAhead"),
              let ahead = Int(aheadString),
              ahead > 0
        else { return nil }
        let unit = ahead == 1 ? "commit" : "commits"
        return "\(ahead) \(unit) after \(tag) (\(commit))"
    }

    static var gitCommit: String? {
        nonEmptyInfoString("HablaGitCommit")
    }

    private static func nonEmptyInfoString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static let entries: [Entry] = [
        Entry(version: "Unreleased", points: [
            "The dictation key and the Quick Edit key can be one key, such as Left Command or Left Shift. A combination still works",
            "Return in the Words draft fields adds the substitution. A missing Replace with field beeps and marks that field. After a successful add, focus returns to Heard",
            "The dictation key field keeps its width. A long hint now truncates in the field. It does not push past the card",
        ]),
        Entry(version: "Fork v0.1.2", points: [
            "Third release of this fork on GitHub",
            "Dictation muffles sound from other apps on every output. Playback stays on. The pause and muffle settings are gone",
            "A dictation that starts during a call works again",
            "The expanded dictation card fades the dot line with the card",
            "The Modes tab shows its content",
            "The settings pop-up preview box fits the card",
            "The menu-bar glyph matches the app icon",
            "Outside agents can add dictionary words through habla://dictionary/add",
            "Dictation settings no longer show the broken Show pop-up button",
            "Item lists animate when rows change",
            "Settings > About names this fork, the original app, and the GPL-3.0 license. The app version comes from git tags",
            "This release is a lite build. It has no AI models in the zip. It downloads the models on first use. It uses the standard encoder path",
        ]),
        Entry(version: "Fork v0.1.1", points: [
            "Second release of this fork on GitHub. That release shipped with bundle version 1.5.4 (22)",
            "The heartbeat loading pulse is smooth. The dots grow and fade in one motion",
            "The compact clock and stop button fade at the lock",
            "This release is a lite build. It has no AI models in the zip. It downloads the models on first use. It uses the standard encoder path",
        ]),
        Entry(version: "Fork v0.1.0", points: [
            "First release of this fork on GitHub. That release shipped with bundle version 1.5.4 (22). This fork is based on the app by Ryleigh Newman. The 1.x versions below are the upstream history of that app",
            "Text lands faster. The app transcribes finished chunks at your pauses. On a build with the bundled models, the speech encoder runs on the Neural Engine",
            "Music keeps playing, muffled, as if it plays in the next room. It returns to full quality when you finish the dictation",
            "The defaults are simple. The app saves no audio on a fresh install. Model downloads have a fixed version and a checked hash. No tip jar, no sponsor links, no rating prompt",
            "The app lives in the menu bar. Close the window and the Dock icon goes away",
            "This release is a lite build. It has no AI models in the zip. It downloads the models on first use. It uses the standard encoder path",
        ]),
        Entry(version: "1.5.4 (22)", points: [
            "Habla is now in 27 languages: English, then Arabic, Chinese (Simplified and Traditional), Czech, Danish, Dutch, Finnish, French, German, Hebrew, Hungarian, Indonesian, Italian, Japanese, Korean, Norwegian, Polish, Portuguese (Brazil), Russian, Slovak, Spanish, Swedish, Thai, Turkish, Ukrainian, and Vietnamese. Pick one in Settings > General, or let it follow your Mac",
            "Improved VoiceOver and Voice Control support: every control, slider, color swatch, and pop-up element now has a spoken name, the dictation pop-up and Quick Edit card are announced by name, and the keyboard focus ring is back for Full Keyboard Access",
            "Fixed a crash when Intelligent Insert put your clipboard back after a slow app, such as Gmail in Safari",
            "Fixed long dictations going silent partway through: if the microphone stops sending audio, Habla restarts it within seconds and the dictation keeps going",
            "Your words land in the app you switched to while talking, and never in a window that only popped up while they were being transcribed",
            "Inserting into an empty text field, such as a Slack or Messages composer, no longer waits several seconds: Intelligent Insert's read of the surrounding text returns at once when the field answers with nothing",
            "Dictating over a selected word in a web app replaces the word again, instead of landing after it when the page is slow to answer",
            "Digits spoken one at a time, such as a verification code, go in as bare digits",
            "A long dictation that loops a pair of sentences is caught, and cleanup output that grows past the dictation, repeats it, or stops mid-sentence is replaced by the raw transcript",
            "Dictations longer than 30 seconds no longer lose words at each 30-second mark, or their final second: the audio is now cut at pauses before transcription",
            "Clean Up output that leaves off the end of a dictation is replaced by the full transcript, for increased precision on long passages",
        ]),
        Entry(version: "1.5.3 (21)", points: [
            "The dictation pop-up and the Quick Edit pop-up can be dragged again on macOS 27",
            "Rebuilt media pausing: a paused video stays paused when you dictate, and videos in Safari and web-based apps now pause and resume too",
        ]),
        Entry(version: "1.5.2 (19)", points: [
            "The app warns when the room or the fans are too loud for the microphone to hear you",
            "Language auto-detection, plus Polish and fourteen more languages",
            "Apple Speech has been removed: Whisper is the only speech engine",
            "Bluetooth hearing aids and headsets keep their full sound quality: the app records from the microphone you chose, and Music comes back at full quality after every dictation",
            "Fixed a crash and a freeze when a Bluetooth device connected mid-dictation",
            "Intelligent Insert is more reliable in Gmail, chat pages, and Electron apps",
            "Dictating over a selection replaces it the way it was written",
            "Quick Edit swaps a word or phrase exactly as you say it",
            "Cleanup no longer drops words you said",
            "Hallucinated speaker labels and stage directions are gone",
            "Miscellaneous bug fixes",
        ]),
        Entry(version: "1.5.1 (16)", points: [
            "Dictating into a terminal works better: reading the text around your cursor uses invisible keystrokes that a terminal treats as its own shortcuts, so that read is now skipped there instead of triggering commands and losing the text",
            "Intelligent Insert can be turned off for particular apps: the list sits right under its switch on the [General settings](yap://dictation), with terminals already in it",
            "Cancelling a dictation no longer throws it away: it is still transcribed and saved to History, marked as cancelled, so a stray Escape cannot lose what you said. It is never inserted anywhere",
            "Keeping cancelled dictations is on by default, alongside the other saving options in [Settings > History & audio](yap://settings)",
            "The app watches how well it can actually hear you: if the microphone signal drops well below your own normal, the [General settings](yap://dictation) says so and names the likely cause, instead of quietly mishearing more and more",
        ]),
        Entry(version: "1.5 (15)", points: [
            "Send it for me: choose a key per app (Return or \u{2318}Return) that is pressed the moment your words land, so a dictated message or prompt goes out on its own",
            "Quick Edit follows your request: rewrite, change tone, translate, capitalize. Case changes apply instantly, and it says so when nothing changed or when what you said was not an edit",
            "Quick Edit has its own pop-up: pick where it opens, drag it anywhere and it stays, and give it its own colors. The key taps to start and stop by default",
            "The dictation pop-up stays wherever you drag it; layout, position, snap-back, and colors live in General settings with a live preview",
            "Cancelling a dictation closes the pop-up in one motion, the same way every time",
            "Intelligent Insert follows you when you switch apps mid-dictation, keeps working in chat apps, and closes the previous sentence when you dictate just before its period",
            "Dictionaries group every spelling of a word into one folder, the app's own name is recognized however it is heard, and suggested sound-alikes never include plurals, truncations, or real words",
            "A sign-off is spelled the way you gave the app your name",
            "Cleanup never bleeps a word you said or adds a label or a copy of the original; invented speaker names, wrapping quotes, and silent-clip phrases are removed",
            "Erase All Data in Settings > Advanced starts the app over from the welcome screen",
            "Every setting has one home, and onboarding shows the real pop-ups with their controls",
        ]),
        Entry(version: "1.4 (14)", points: [
            "Spoken punctuation follows the standard dictation convention: say “is it working now, question mark” and get “is it working now?” with no stray mark left behind",
            "Punctuation names spoken in the middle of a sentence stay as words; they become the mark only at the end of a clause",
            "Quiet speech: auto-amplify now measures your voice against the room instead of a fixed level, and the app warns when the Mac’s input volume is low and can raise it for you",
            "Cleanup can no longer drop a sentence or add an ellipsis you did not say",
            "A long dictation that ends in silence no longer repeats its last sentence over and over, and long dictations clean up faster",
            "Fixed a crash when changing the input device; the microphone meter in Settings now follows the chosen input",
            "Fixed hallucinated speaker labels such as “Male speaker:” appearing in transcripts and being learned as vocabulary",
            "Intelligent Insert reads around the cursor more reliably in web and Electron apps, with fewer keystrokes and fewer system beeps",
            "A notice under Intelligent Insert explains the beep and how to silence it in Sound settings",
            "The menu bar spinner is visible on a light menu bar",
            "Light mode has a firmer window background and clearer card edges",
            "The first dictation after idle is faster, and the microphone lets go properly after every dictation",
            "Restore Defaults in Settings > Advanced puts every setting back, with a confirmation and an Undo button",
            "The Homebrew build can use the microphone",
        ]),
        Entry(version: "1.3.1 (12)", points: [
            "Dictation is over twice as fast, with a new default speech model",
            "The app is about a gigabyte smaller",
            "Intelligent Insert is faster and now works in far more apps",
            "Your clipboard is handed back right after a dictation is pasted",
            "Auto mode no longer turns what you say into a list on its own",
            "Energy settings now switch the cleanup model with the power source, not just the dictation model",
            "The AI Models page shows what each model is for, with accuracy and speed ratings",
            "A rewritten in-app Help covering Quick Edit, Intelligent Insert, and energy",
            "Apple's speech services are no longer started when you dictate with Whisper",
            "Fewer system beeps in apps that do not support reading the text around your cursor",
            "Now installable with Homebrew",
            "Bug fixes, including the menu bar spinner running backwards",
        ]),
        Entry(version: "1.3 (9)", points: [
            "Dictation is over twice as fast",
            "New lighter default speech model, and the app is 1GB smaller",
            "Background noise is removed before transcribing",
            "Learns your vocabulary from your recent dictations",
            "Smarter, faster text insertion",
            "Smoother animations and many small fixes",
        ]),
        Entry(version: "1.2 (8)", points: [
            "Dramatically faster from stop to text: the AI cleanup reuses its work between dictations, both the speech and AI models warm up at launch, and needless extra passes were trimmed, so your words appear almost instantly",
            "New master switch: turn off post-transcription analysis for the fastest possible raw transcription, or leave it on for modes, formatting, and cleanup",
            "Your dictionary now shapes what the app HEARS, not just what it types, so your names and terms come out right the first time",
            "When you fix the same misheard word twice, the app offers to remember it for good",
            "A microphone health check in Settings shows how clearly you are being heard, with specific tips to improve it",
            "Better accuracy in noisy rooms and for fast speech",
            "Words you finish saying right as you press stop are no longer clipped",
            "The waveform responds the instant you start talking, with no startup lag",
            "The pop-up and its menus collapse the moment you stop, without waiting",
            "Energy-aware transcription: plugged in uses the full model, on battery it switches to the lighter one to save power - automatically, or set your own per mode",
            "An Energy page in Settings that reads your Mac and recommends the right models for it",
            "Long recordings now stream out as you go, cut at natural pauses, instead of leaving you on a spinner",
            "Ending a dictation never starts audio or video that was not already playing; a paused player is only resumed if the app actually paused it",
            "Intelligent Insert adapts to the text around your cursor in more apps, including web editors",
            "Fixed a freeze that could happen at the start of a dictation while checking Music",
        ]),
        Entry(version: "1.1.1 (6)", points: [
            "The microphone releases about a second after each dictation ends - the orange indicator only shows while you dictate",
            "\u{201C}Keep the microphone warm\u{201D} now genuinely lets go when off, or when its standby window ends",
            "Launch and app switching never touch the microphone",
            "Releasing a hold-to-talk key always ends the session, even mid-startup",
            "The pop-up's opening animation is identical every time",
            "Inserting text no longer stalls the closing animation",
            "Intelligent Insert reads the surrounding text more reliably",
        ]),
        Entry(version: "1.1 (4)", points: [
            "Quick Edit: select text in any app, press your key, say the change",
            "Voice corrections: \u{201C}scratch that\u{201D}, \u{201C}replace X with Y\u{201D}, \u{201C}add this to my dictionary\u{201D}",
            "Rebuilt listening engine: noisy rooms, whispers, and shouting all transcribe cleanly",
            "Auto-gain with a peak guard and soft limiter - loud speech never distorts",
            "Deeper decoding in noise recovers dropped words; fast speech gets a second listen",
            "Long pauses are compressed; silence and background noise insert nothing",
            "The half-second before your key press is captured, so first words are never clipped",
            "Any key can be a trigger, not just modifiers; conflicting bindings are flagged red",
            "Intelligent Insert: mid-sentence dictation adapts case, spacing, and punctuation",
            "Insert Last types into the app you were just using",
            "Dictation never affects other apps' audio; media pause only triggers for real players",
            "Re-choreographed pop-up: the wave winds into a spinning ring while it thinks",
            "AI cleanup is much faster after the first run; lower idle CPU",
            "Separate accent, pop-up, and waveform colors, plus a full RGB mode",
            "One-click AI cleanup toggle per mode; bring your own Whisper or GGUF models",
            "Crash recovery from the first moment of audio; Quick Edit commands stay out of History",
            "VoiceOver announces every state; pop-up controls are accessibility actions",
            "Dozens of fixes, including cleanup never paraphrasing your words",
        ]),
        Entry(version: "1.0 (3)", points: [
            "Released on the Mac App Store",
            "Recording pop-up polish: cleaner edges and sizing",
            "AI cleanup prompts tuned to preserve your exact wording and tone",
            "Faster path from stopping a dictation to text on screen",
        ]),
        Entry(version: "1.0 (2)", points: [
            "Auto mode: each dictation is read and routed to the right treatment on its own",
            "Auto mode knows the destination app: Mail leans email, Messages stays casual, editors lean code",
            "End a dictation with \u{201C}make that formal\u{201D} or \u{201C}as a bullet list\u{201D} to steer the result",
            "Select text first and Auto mode shapes your dictation as a fitting reply",
            "Tap a bare modifier key (like Right \u{2318}) to start and stop dictation",
            "Redesigned menu bar popover with one-click regenerate options",
            "Smoother live text animation while transcribing",
            "Welcome tour and dictionary improvements",
            "Heavy new automated test suites for transcription cleanup quality",
        ]),
        Entry(version: "1.0 (1)", points: [
            "The first Habla build: free, on-device dictation for the Mac",
            "Whisper transcription entirely on your Mac - nothing ever leaves it",
            "AI cleanup with Apple Intelligence or the bundled on-device model",
            "Modes: Raw, Clean Up, Note, Email, Message, and Code",
            "Dictionaries, spoken commands, history, and statistics",
        ]),
    ]
}
