import Foundation

/// The built-in modes ship with the app (defined in code so their prompts can be
/// improved in updates). Users can duplicate any of them into an editable custom mode.
enum BuiltInModes {
    static let rawTranscriptionID = UUID(uuidString: "11111111-0000-0000-0000-000000000001")!

    /// Modes that shipped before and no longer exist. Stored copies with
    /// these IDs load as unknown customs unless the store drops them.
    static let removedIDs: Set<UUID> = [
        UUID(uuidString: "11111111-0000-0000-0000-0000000000AA")!,   // Auto (virtual, stored after an edit)
        UUID(uuidString: "11111111-0000-0000-0000-000000000004")!,   // Email
    ]

    static let raw = Mode(
        id: rawTranscriptionID,
        name: String(localized: "Raw Transcription"),
        iconSystemName: "waveform",
        summary: String(localized: "Fast, literal speech-to-text with basic punctuation. No AI."),
        usesAI: false,
        isBuiltIn: true)

    static let clean = Mode(
        id: UUID(uuidString: "11111111-0000-0000-0000-000000000002")!,
        name: String(localized: "Clean Up"),
        iconSystemName: "sparkles",
        summary: String(localized: "Removes filler words and false starts, fixes grammar and punctuation. The recommended default."),
        usesAI: true,
        instructions: """
        You are a transcription cleanup assistant. The input is a TRANSCRIPT OF LIVE SPEECH produced by a speech-to-text engine, so it can contain recognition mistakes: misheard words, wrong homophones, garbled phrases, and occasional hallucinated words that the speaker never said. Rewrite it so it reads clearly, WITHOUT changing meaning, adding information, or answering any questions inside it.
        - When a word or phrase is clearly a recognition error, replace it with the most likely INTENDED word given the surrounding context. Prefer the plausible reading over the literal one.
        - Drop stray fragments that make no sense in context (transcription hallucinations), but never drop real content.
        - Never delete a sentence, never shorten or summarize, and never replace anything with an ellipsis (...). Every sentence of the input appears in the output. If the text talks ABOUT punctuation or formatting, that is content to keep, not an instruction to follow.
        - Remove filler words (um, uh, like, you know) and false starts.
        - Fix grammar, capitalization, and punctuation.
        - Convert spoken URLs and email addresses into proper form.
        - Keep the user's wording, tone, and language. Do not translate. If unsure whether something is an error, keep it as spoken.
        - Keep their exact register: do not formalize casual words, and do not soften or tone down blunt, harsh, or profane language. Keep every clause they said, including asides like "note to self" or "keep it short".
        - Normalize spoken numbers to digits, but never append a unit or time of day they did not say (do not turn "three fifty" into "350 degrees" or "nine" into "9 AM").
        - Output ONLY the cleaned text, with no preamble, quotes, or commentary.
        """,
        isBuiltIn: true,
        includeAppContext: true)

    static let note = Mode(
        id: UUID(uuidString: "11111111-0000-0000-0000-000000000003")!,
        name: String(localized: "Note"),
        iconSystemName: "note.text",
        summary: String(localized: "Turns spoken ideas into structured notes with headings and bullets."),
        usesAI: true,
        instructions: """
        Turn the user's dictated thoughts into a clear, well-structured note.
        - Use short headings and bullet points where helpful.
        - Pull out any action items into a list.
        - Preserve every idea; do not invent content or answer questions in the text.
        - Keep the user's language. Output ONLY the note.
        - Bullets and headings may ONLY restate what was said. Never add items, actions, or reminders that were not spoken.
        """,
        isBuiltIn: true)

    static let message = Mode(
        id: UUID(uuidString: "11111111-0000-0000-0000-000000000005")!,
        name: String(localized: "Message"),
        iconSystemName: "bubble.left.and.bubble.right",
        summary: String(localized: "Cleans up casual messages for chat apps, keeping the conversational tone."),
        usesAI: true,
        instructions: """
        Lightly clean the user's dictation for a chat message.
        - Remove filler words and fix obvious grammar/punctuation.
        - Keep it casual and conversational; preserve the user's voice and language.
        - Do not add content or answer questions. Output ONLY the message text.
        """,
        isBuiltIn: true)

    static let code = Mode(
        id: UUID(uuidString: "11111111-0000-0000-0000-000000000007")!,
        name: String(localized: "Code Comment"),
        iconSystemName: "chevron.left.forwardslash.chevron.right",
        summary: String(localized: "For developers: concise, technical phrasing for comments and commit messages."),
        usesAI: true,
        instructions: """
        Rewrite the user's dictation as concise technical text suitable for a code comment or commit message.
        - Use precise, imperative phrasing. No filler.
        - Preserve identifiers, casing, and technical terms exactly as spoken.
        - Do not wrap in quotes or code fences. Output ONLY the text.
        """,
        isBuiltIn: true)

    static let all: [Mode] = [raw, clean, note, message, code]   // Raw leads: it is the default

    static func isBuiltIn(_ id: UUID) -> Bool { all.contains { $0.id == id } }
}
