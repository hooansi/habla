import Foundation
import Observation

/// Owns the Utility pipeline state for the app session. `AppState` owns this
/// store, so the state lives above `UtilityView`. A page switch can destroy
/// the view. The store keeps the loaded file, the inputs and outputs of each
/// card, the selections, and the busy flags. Work that a card starts writes
/// back to this store, so a result lands in the store even if the user
/// leaves the page while the work runs.
///
/// Scope: this store keeps state in memory only. A relaunch starts with an
/// empty pipeline, by design. Nothing here persists to disk.
@MainActor
@Observable
final class UtilityStore {
    // Dictate scratchpad
    var dictateText = ""
    // Transform text
    var transformInput = ""
    var transformOutput = ""
    /// Why the last Transform fell back to the raw text. Nil for a cleaned
    /// result. The card shows this reason above the output.
    var transformFallback: String?
    var transformModeID: UUID?
    var transformBusy = false
    /// Start of the busy Transform run. The card shows elapsed time
    /// against it (QA9 L2). Nil when no run is live.
    var transformStartedAt: Date?
    /// Handle of the busy Transform run, so the card Cancel can stop it.
    var transformTask: Task<Void, Never>?
    // Transcribe a file
    var fileOutput = ""
    var fileName: String?
    var fileBusy = false
    var fileError: String?
    var fileModeID: UUID?
    /// Stage of the in-flight file load. The drop zone label names it.
    enum FileStage {
        case idle, transcribing, polishing
    }
    var fileStage: FileStage = .idle
    /// Identity of the current accepted file load. An accepted load bumps
    /// it. A card cancel bumps it again. A job tail writes only while its
    /// captured id stays current. A late completion from an abandoned
    /// load therefore writes nothing and clears nothing (QA8).
    private(set) var fileLoadID = 0
    /// Why the last file polish fell back to the raw transcript. Nil for a
    /// cleaned result or a raw-by-mode load. The card shows the reason.
    var fileFallback: String?
    // AI action on text
    var actionInput = ""
    var actionOutput = ""
    var actionID: UUID?
    var actionBusy = false
    /// Start of the busy AI action run. The card shows elapsed time
    /// against it (QA9 L2). Nil when no run is live.
    var actionStartedAt: Date?
    /// Handle of the busy AI action run, so the card Cancel can stop it.
    var actionTask: Task<Void, Never>?
    /// Why the last AI action run fell back to the input text. Nil for a
    /// real result. The card shows this reason above the output.
    var actionFallback: String?

    /// Start a new file load. The caller validates the picked or dropped
    /// file first and passes the rejection message, if any. A rejected load
    /// changes only the error: the previous transcript, the loaded file
    /// name, and every downstream output stay as they are, so a wrong-type
    /// pick cannot erase a finished result (QA5 M1). An accepted load
    /// clears the previous transcript and invalidates downstream outputs,
    /// so no card can show the old file's text as the new file's result.
    /// Returns true when the load may proceed to transcription.
    func prepareLoad(rejectionMessage: String?) -> Bool {
        if let rejectionMessage {
            fileError = rejectionMessage
            return false
        }
        invalidateDownstreamOutputs()
        fileLoadID += 1
        fileOutput = ""
        fileError = nil
        fileFallback = nil
        fileStage = .idle
        return true
    }

    /// Whether `id` is still the current accepted load. A job captures the
    /// id at load start. It checks the id before it writes a result, an
    /// error, or the busy state. A stale id means a cancel or a newer load
    /// owns the card now. The stale tail must do nothing (QA8).
    func fileLoadStillCurrent(_ id: Int) -> Bool {
        id == fileLoadID
    }

    /// Resolve the busy load as cancelled. The card frees at once. The
    /// error names the cancel. Nothing was saved. No transcript shows.
    /// The id bump kills the in-flight tail even if its stage work later
    /// returns a value. The controller job abandon runs beside this call.
    func cancelFileLoad() {
        fileLoadID += 1
        fileBusy = false
        fileStage = .idle
        fileError = String(localized: "Transcription cancelled — nothing saved.")
    }

    /// The drop zone busy label for the current stage. Transcribing covers
    /// decode plus Whisper. Polishing covers the AI cleanup pass.
    var fileBusyLabel: String {
        let name = fileName ?? String(localized: "file")
        switch fileStage {
        case .polishing: return String(localized: "Polishing \(name)\u{2026}")
        case .idle, .transcribing: return String(localized: "Transcribing \(name)\u{2026}")
        }
    }

    /// The honest shell-header stage word while a long Utility run is
    /// live, or nil at rest. Utility runs never set the dictation
    /// phase, so without this the header kept naming the last
    /// dictation stage (or Ready) for the whole run (QA22 L2).
    /// Transform and AI action clean text up; a file load transcribes
    /// first, then polishes. Completion or cancel clears the busy
    /// flag, and the header returns to the dictation state.
    var headerBusyWord: String? {
        if transformBusy || actionBusy { return String(localized: "Cleaning up") }
        if fileBusy {
            return fileStage == .polishing
                ? String(localized: "Cleaning up")
                : String(localized: "Transcribing")
        }
        return nil
    }

    /// The raw-fallback caption for the Transcribe card. Nil when the
    /// result was cleaned, or raw by mode choice.
    var fileFallbackCaption: String? {
        guard let fileFallback else { return nil }
        return String(localized: "Raw transcript — cleanup unavailable: \(fileFallback)")
    }

    /// The fallback caption for the AI action card. Nil for a real result.
    /// The output then holds the input text unchanged.
    var actionFallbackCaption: String? {
        guard let actionFallback else { return nil }
        return String(localized: "Original text — AI action unavailable: \(actionFallback)")
    }

    /// Map a controller file stage onto the store stage.
    func noteFileStage(_ stage: DictationController.FileStage) {
        switch stage {
        case .transcribing: fileStage = .transcribing
        case .polishing: fileStage = .polishing
        }
    }

    /// Clear everything downstream of the Transcribe card. A new file load
    /// starts a new pipeline run. The Transform and AI cards must not keep
    /// the previous run's text. The Dictate scratchpad sits above the
    /// Transcribe card, so this method leaves it unchanged. Navigation
    /// never calls this method.
    func invalidateDownstreamOutputs() {
        transformInput = ""
        transformOutput = ""
        transformFallback = nil
        actionInput = ""
        actionOutput = ""
        actionFallback = nil
    }
}
