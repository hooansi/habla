import Foundation
import Observation

/// The model catalog plus live install/selection state. Named "Library" (not "Store") to
/// avoid confusion with ModeStore.
@MainActor
@Observable
final class ModelLibrary {
    private(set) var catalog: [ModelInfo]
    let downloads = ModelDownloadManager()
    private let userStore = UserModelStore()

    init(catalog: [ModelInfo] = ModelCatalog.all) {
        var available = catalog
        if #unavailable(macOS 26.0) {
            // No Apple Intelligence before macOS 26: hide the Apple entry so nobody can select
            // a cleanup model that cannot exist here. Whisper + GGUF carry everything.
            available.removeAll { $0.runtime == .apple }
        }
        self.catalog = available + userStore.models
        downloads.refreshInstalled(catalog: self.catalog)
    }

    // MARK: User-added models

    // Derived from the tracked catalog, not from UserModelStore directly: the
    // store is not observable, so reading it in a view left the "Your own
    // models" row missing after an import until the page was recreated (QA3).
    var userModels: [ModelInfo] { catalog.filter { isUserModel($0) } }
    func isUserModel(_ model: ModelInfo) -> Bool { model.id.hasPrefix("user-") }

    /// Validate + import a model file the user picked. Throws UserModelError with a
    /// human-readable message when the file isn't a supported format.
    @discardableResult
    func addUserModel(from url: URL) throws -> ModelInfo {
        let info = try userStore.add(from: url)
        catalog.append(info)
        downloads.refreshInstalled(catalog: catalog)
        return info
    }

    func removeUserModel(_ model: ModelInfo) {
        // Only models the user imported may be removed here. Catalog entries -
        // bundled or downloadable - stay: removing one would strand its row
        // with no way back short of relaunch.
        guard isUserModel(model) else { return }
        userStore.remove(model)
        catalog.removeAll { $0.id == model.id }
    }

    /// Delete a catalog model's downloaded file. The catalog row stays, so
    /// the model can be downloaded again. User models and built-ins are not
    /// touched here. User models go through `removeUserModel`. Bundled
    /// models stay protected inside `ModelDownloadManager.delete`.
    func removeCatalogDownload(_ model: ModelInfo) {
        guard !isUserModel(model), !model.isBuiltIn else { return }
        downloads.delete(model)
    }

    /// The ID that takes over the role of a model that loses its file. The
    /// default for the kind wins when it is selectable. Next is the first
    /// selectable model of the kind in catalog order. The removed model
    /// never wins. An empty string means that no model remains: no row
    /// shows as selected, and dictation reports the missing model.
    func replacementID(afterRemoving removed: ModelInfo) -> String {
        let pool = removed.kind == .speech ? speechModels : languageModels
        let candidates = pool.filter { $0.id != removed.id && isSelectable($0) }
        let preferredID = removed.kind == .speech
            ? "whisper-large-v3-turbo-q5"
            : "apple-foundation"
        if candidates.contains(where: { $0.id == preferredID }) { return preferredID }
        return candidates.first?.id ?? ""
    }

    /// The selection pair after `removed` loses its file. A model that is
    /// not selected changes nothing. A selected model hands its role to
    /// `replacementID(afterRemoving:)`.
    func selectionAfterRemoving(_ removed: ModelInfo, speechID: String, languageID: String)
        -> (speechID: String, languageID: String) {
        var result = (speechID: speechID, languageID: languageID)
        if removed.kind == .speech, speechID == removed.id {
            result.speechID = replacementID(afterRemoving: removed)
        } else if removed.kind == .language, languageID == removed.id {
            result.languageID = replacementID(afterRemoving: removed)
        }
        return result
    }

    var speechModels: [ModelInfo] { catalog.filter { $0.kind == .speech } }
    var languageModels: [ModelInfo] { catalog.filter { $0.kind == .language } }

    // The AI Models page libraries. These lists hold catalog
    // models only. A user model stays in the catalog for the
    // pickers, and lists once under "Your own models" (QA14).
    var librarySpeechModels: [ModelInfo] {
        speechModels.filter { !downloads.isBundled($0) && !isUserModel($0) }
    }
    var libraryLanguageModels: [ModelInfo] {
        languageModels.filter { !downloads.isBundled($0) && !isUserModel($0) }
    }

    func model(id: String) -> ModelInfo? { catalog.first { $0.id == id } }

    /// The first Whisper speech model that is actually on disk, so dictation still works when
    /// the selected one is missing. nil = nothing downloaded yet.
    func catalogFallbackWhisperURL() -> (url: URL, name: String)? {
        for model in speechModels where model.runtime != .apple {
            if let url = downloads.localURL(for: model) { return (url, model.displayName) }
        }
        return nil
    }

    func state(for model: ModelInfo) -> ModelDownloadState {
        model.isBuiltIn ? .installed : (downloads.states[model.id] ?? .notInstalled)
    }

    /// A model can be selected as active only if it's built-in or fully downloaded.
    func isSelectable(_ model: ModelInfo) -> Bool {
        model.isBuiltIn || state(for: model).isInstalled
    }

    func localURL(forID id: String) -> URL? {
        guard let model = model(id: id) else { return nil }
        return downloads.localURL(for: model)
    }
}
