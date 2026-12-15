import XCTest
@testable import Habla

/// QA14 M2: removing the SELECTED catalog model's download deleted the file
/// at once, with no confirmation and no selection reset. The selection kept
/// pointing at the missing model (grey radio, dictation dead until a manual
/// re-pick). User-model removal already confirmed and reset the selection;
/// catalog removal must do the same. Pure library logic is exercised here;
/// view wiring is pinned in the source (SwiftUI state cannot be read back).
final class QA14ModelRemoveTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Persistence.overrideDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        if let dir = Persistence.overrideDirectory { try? FileManager.default.removeItem(at: dir) }
        Persistence.overrideDirectory = nil
        super.tearDown()
    }

    // MARK: Helpers

    @MainActor
    private func libraryWithInstalled(_ ids: [String]) -> (ModelLibrary, [String: ModelInfo]) {
        let library = ModelLibrary()
        var byID: [String: ModelInfo] = [:]
        for id in ids {
            guard let model = library.model(id: id), let fileName = model.fileName else {
                XCTFail("missing catalog model \(id)")
                continue
            }
            byID[id] = model
            let url = Persistence.modelsDirectory.appendingPathComponent(fileName)
            try? Data(repeating: 0x61, count: 16).write(to: url)
        }
        library.downloads.refreshInstalled(catalog: library.catalog)
        return (library, byID)
    }

    // MARK: Selection after removal

    /// The QA14 case: Q5 is selected and is the model being removed. The
    /// replacement must be another installed model, never Q5 itself.
    @MainActor
    func testRemovingSelectedQ5SelectsAnotherInstalledSpeechModel() {
        let (library, models) = libraryWithInstalled([
            "whisper-large-v3-turbo-q5", "whisper-small",
        ])
        let after = library.selectionAfterRemoving(
            models["whisper-large-v3-turbo-q5"]!,
            speechID: "whisper-large-v3-turbo-q5",
            languageID: "phi-3.5-mini-instruct-q4")
        XCTAssertEqual(after.speechID, "whisper-small",
                       "removing the selected Q5 must hand its role to an installed model")
        XCTAssertEqual(after.languageID, "phi-3.5-mini-instruct-q4",
                       "a speech removal must not touch the cleanup selection")
    }

    /// Removing a selected non-default speech model prefers the default Q5
    /// when Q5 is installed, matching the user-model reset target.
    @MainActor
    func testRemovingSelectedSpeechPrefersDefaultQ5WhenInstalled() {
        let (library, models) = libraryWithInstalled([
            "whisper-base", "whisper-large-v3-turbo-q5", "whisper-small",
        ])
        let after = library.selectionAfterRemoving(
            models["whisper-base"]!,
            speechID: "whisper-base",
            languageID: "phi-3.5-mini-instruct-q4")
        XCTAssertEqual(after.speechID, "whisper-large-v3-turbo-q5")
    }

    /// No speech model remains: the selection must say so (empty), not keep
    /// pointing at the deleted file. Dictation already reports a missing
    /// model honestly; the radio must not claim a deleted model is selected.
    @MainActor
    func testRemovingOnlySpeechModelClearsSpeechSelection() {
        let (library, models) = libraryWithInstalled(["whisper-large-v3-turbo-q5"])
        let after = library.selectionAfterRemoving(
            models["whisper-large-v3-turbo-q5"]!,
            speechID: "whisper-large-v3-turbo-q5",
            languageID: "phi-3.5-mini-instruct-q4")
        XCTAssertEqual(after.speechID, "",
                       "with no model left, no row may show as selected")
    }

    /// Cleanup removal strands cleanup the same way: a selected Llama hands
    /// its role to Apple Intelligence (built-in), matching the user-model path.
    @MainActor
    func testRemovingSelectedLanguageModelSelectsAppleFoundation() {
        let (library, models) = libraryWithInstalled(["llama-3.2-1b-instruct-q4"])
        let after = library.selectionAfterRemoving(
            models["llama-3.2-1b-instruct-q4"]!,
            speechID: "whisper-large-v3-turbo-q5",
            languageID: "llama-3.2-1b-instruct-q4")
        XCTAssertEqual(after.languageID, "apple-foundation")
        XCTAssertEqual(after.speechID, "whisper-large-v3-turbo-q5",
                       "a cleanup removal must not touch the speech selection")
    }

    /// Without the Apple entry (older macOS catalog), a removed cleanup
    /// model falls to the next installed cleanup model, then to no selection.
    @MainActor
    func testLanguageFallbackWithoutAppleUsesNextInstalledModel() {
        let catalog = ModelCatalog.all.filter {
            ["llama-3.2-1b-instruct-q4", "llama-3.2-3b-instruct-q4"].contains($0.id)
        }
        let library = ModelLibrary(catalog: catalog)
        for model in catalog {
            let url = Persistence.modelsDirectory.appendingPathComponent(model.fileName ?? "")
            try? Data(repeating: 0x61, count: 16).write(to: url)
        }
        library.downloads.refreshInstalled(catalog: library.catalog)
        let removed = catalog[0]
        let after = library.selectionAfterRemoving(
            removed, speechID: "whisper-small", languageID: removed.id)
        XCTAssertEqual(after.languageID, "llama-3.2-3b-instruct-q4")
    }

    /// Removing a NON-selected model keeps both selections untouched.
    @MainActor
    func testRemovingNonSelectedModelKeepsSelection() {
        let (library, models) = libraryWithInstalled([
            "whisper-small", "whisper-large-v3-turbo-q5",
        ])
        let after = library.selectionAfterRemoving(
            models["whisper-small"]!,
            speechID: "whisper-large-v3-turbo-q5",
            languageID: "phi-3.5-mini-instruct-q4")
        XCTAssertEqual(after.speechID, "whisper-large-v3-turbo-q5")
        XCTAssertEqual(after.languageID, "phi-3.5-mini-instruct-q4")
    }

    // MARK: Catalog download removal (store logic)

    /// Removing a catalog download deletes the file and marks the model not
    /// installed; the catalog row stays so the model can be downloaded again.
    @MainActor
    func testRemoveCatalogDownloadDeletesFileAndKeepsRow() {
        let (library, models) = libraryWithInstalled(["whisper-small"])
        let model = models["whisper-small"]!
        let url = Persistence.modelsDirectory.appendingPathComponent(model.fileName ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        library.removeCatalogDownload(model)

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "the downloaded file must be deleted")
        XCTAssertEqual(library.state(for: model), .notInstalled)
        XCTAssertNotNil(library.model(id: model.id),
                        "the catalog row must stay so the model can be downloaded again")
    }

    /// User models are removed whole through removeUserModel; the catalog
    /// path must not delete a user model's file or entry.
    @MainActor
    func testRemoveCatalogDownloadIgnoresUserModels() throws {
        let library = ModelLibrary()
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa14-fake-\(UUID().uuidString).gguf")
        var data = Data("GGUF".utf8)
        data.append(Data(repeating: 0, count: 64))
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let info = try library.addUserModel(from: source)
        let copied = Persistence.modelsDirectory.appendingPathComponent(info.fileName ?? "")

        library.removeCatalogDownload(info)

        XCTAssertNotNil(library.model(id: info.id), "catalog removal must not drop a user entry")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path),
                      "catalog removal must not delete a user model's file")
    }

    /// Built-in models have no file to remove; the catalog path is a no-op.
    @MainActor
    func testRemoveCatalogDownloadIgnoresBuiltInModels() {
        let library = ModelLibrary()
        guard let apple = library.model(id: "apple-foundation") else {
            return XCTFail("catalog must contain the Apple built-in")
        }
        library.removeCatalogDownload(apple)
        XCTAssertNotNil(library.model(id: apple.id))
        XCTAssertTrue(apple.isBuiltIn)
    }

    // MARK: View wiring pins

    private enum Source {
        static let models = read("Habla/Settings/ModelsSettingsView.swift")
        static let downloads = read("Habla/Models/ModelDownloadManager.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    func testCatalogRemoveAsksBeforeDeleting() {
        XCTAssertEqual(Source.count("Remove download", in: Source.models), 1,
                       "the catalog Installed menu keeps its Remove download item")
        XCTAssertEqual(Source.count("state.models.downloads.delete", in: Source.models), 0,
                       "the view must not delete a catalog file directly; removal goes through the library after confirmation")
        XCTAssertGreaterThanOrEqual(Source.count("removeCatalogDownload", in: Source.models), 1,
                                    "the confirmed catalog removal must call the library removal")
        // QA21: the user-row context menu and both pill menus now
        // share one modelActions definition, so the remove items
        // live there once each instead of twice. QA21Polish21Tests
        // pins that the row menu and both pills use that definition.
        XCTAssertGreaterThanOrEqual(Source.count("pendingRemove = model", in: Source.models), 3,
                                    "trash button and the shared row/pill menu items share pending-remove")
    }

    func testBundledModelsStayProtected() {
        XCTAssertEqual(Source.count("guard !isBundled(model)", in: Source.downloads), 1,
                       "bundled models ship with the app and must never be deletable")
    }
}
