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
    // Transcribe a file
    var fileOutput = ""
    var fileName: String?
    var fileBusy = false
    var fileError: String?
    var fileModeID: UUID?
    // AI action on text
    var actionInput = ""
    var actionOutput = ""
    var actionID: UUID?
    var actionBusy = false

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
        fileOutput = ""
        fileError = nil
        return true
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
    }
}
