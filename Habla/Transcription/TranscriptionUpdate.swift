import Foundation

/// Streaming transcription state: `volatile` is the in-flight guess for the audio still
/// being spoken (it may be revised), and `finalized` is text that is already locked in.
/// Keeping them separate lets the UI (and future cursor insertion) commit only what is
/// stable and revise just the unstable tail.
struct TranscriptionUpdate: Sendable, Equatable {
    var volatile: String
    var finalized: String

    /// The full best-guess transcript so far.
    var combined: String {
        if finalized.isEmpty { return volatile }
        if volatile.isEmpty { return finalized }
        return finalized + " " + volatile
    }
}

enum TranscriptionError: LocalizedError {
    case unavailable(String)
    case microphoneDenied

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): message
        case .microphoneDenied: String(localized: "Microphone access was denied. Allow it in System Settings > Privacy & Security > Microphone.")
        }
    }
}
