import XCTest
@testable import Habla

/// QA round 3 pins: Utility must reject non-media files at load and must not
/// leave a previous run's Transform/AI text showing as current after a new
/// transcribe; imported user models must be removable from the Models page
/// (labeled control + confirm), and removal must never touch catalog/bundled
/// models. Pure helpers and store logic are exercised directly; view wiring
/// is pinned in the source (SwiftUI state cannot be read back in tests).
final class QA3UtilityModelsTests: XCTestCase {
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

    // MARK: Utility media-file validation

    func testMarkdownFileIsRejectedAtLoad() {
        let url = URL(fileURLWithPath: "/tmp/habla-history.md")
        let message = UtilityView.mediaRejectionMessage(for: url)
        XCTAssertNotNil(message, "a .md file must be rejected before transcription starts")
        XCTAssertTrue(message?.contains("habla-history.md") == true, "the error must name the file: \(message ?? "nil")")
    }

    func testTextImageAndPDFExtensionsAreRejected() {
        for name in ["notes.txt", "photo.png", "doc.pdf", "archive.zip"] {
            XCTAssertNotNil(UtilityView.mediaRejectionMessage(for: URL(fileURLWithPath: "/tmp/\(name)")), "\(name) must be rejected")
        }
    }

    func testAudioAndVideoExtensionsPass() {
        for name in ["memo.m4a", "clip.mp4", "voice.wav", "song.mp3", "movie.mov", "track.flac", "UPPER.MP3"] {
            XCTAssertNil(UtilityView.mediaRejectionMessage(for: URL(fileURLWithPath: "/tmp/\(name)")), "\(name) must be allowed")
        }
    }

    func testExtensionlessFilePassesToContentSniffing() {
        // MediaAudioDecoder sniffs the container from magic bytes, so a
        // mis-named or extension-less recording must still reach it; only a
        // known non-media type is rejected up front.
        XCTAssertNil(UtilityView.mediaRejectionMessage(for: URL(fileURLWithPath: "/tmp/Voice Memo 12")))
    }

    // MARK: User model removal (store logic)

    @MainActor
    func testRemoveUserModelDeletesEntryAndFile() throws {
        let library = ModelLibrary()
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa3-fake-\(UUID().uuidString).gguf")
        var data = Data("GGUF".utf8)
        data.append(Data(repeating: 0, count: 64))
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let info = try library.addUserModel(from: source)
        XCTAssertTrue(library.userModels.contains { $0.id == info.id }, "imported model must appear as a user model")
        let copied = Persistence.modelsDirectory.appendingPathComponent(info.fileName ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path), "imported file must be copied into the Models container")

        library.removeUserModel(info)
        XCTAssertFalse(library.userModels.contains { $0.id == info.id }, "removed model must leave the user list")
        XCTAssertNil(library.model(id: info.id), "removed model must leave the catalog")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copied.path), "removed model's file must be deleted")
    }

    @MainActor
    func testRemoveUserModelIgnoresCatalogAndBundledModels() {
        let library = ModelLibrary()
        guard let bundled = library.speechModels.first(where: { $0.fileName != nil }) else {
            return XCTFail("catalog must contain a downloadable speech model")
        }
        library.removeUserModel(bundled)
        XCTAssertNotNil(library.model(id: bundled.id), "removing a catalog/bundled model must be a no-op")
        XCTAssertTrue(library.speechModels.contains { $0.id == bundled.id })
    }

    // MARK: View wiring pins

    private enum Source {
        // QA4 hoisted the pipeline state from the view into UtilityStore.
        // The counts below span both files; the sites are the same.
        static let utility = read("Habla/UI/UtilityView.swift") + read("Habla/UI/UtilityStore.swift")
        static let models = read("Habla/Settings/ModelsSettingsView.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    func testUtilityTranscribeInvalidatesDownstreamOutputs() {
        // A new transcribe/load clears the Transform and AI cards so a
        // previous run's text never poses as the current file's result.
        XCTAssertEqual(Source.count("invalidateDownstreamOutputs", in: Source.utility), 2,
                       "helper must be defined once and called from transcribe()")
        // Counts include the @State initializers and the cards' Clear buttons;
        // the invalidate helper is the one site that clears all four together.
        XCTAssertEqual(Source.count("transformInput = \"\"", in: Source.utility), 2,
                       "declaration plus the invalidate helper")
        XCTAssertEqual(Source.count("actionInput = \"\"", in: Source.utility), 2,
                       "declaration plus the invalidate helper")
        XCTAssertEqual(Source.count("transformOutput = \"\"", in: Source.utility), 4,
                       "declaration, Clear button, runTransform, and the invalidate helper")
        XCTAssertEqual(Source.count("actionOutput = \"\"", in: Source.utility), 4,
                       "declaration, Clear button, runAction, and the invalidate helper")
    }

    func testUtilityPickerOnlyOffersAudioAndVideo() {
        XCTAssertEqual(Source.count("panel.allowedContentTypes = [.audio, .movie]", in: Source.utility), 1)
    }

    func testModelsPageRemoveNeedsConfirmAndHasContextMenu() {
        XCTAssertEqual(Source.count("Remove this model?", in: Source.models), 1,
                       "removal must go through the destructive confirmation dialog")
        XCTAssertEqual(Source.count(".contextMenu", in: Source.models), 1,
                       "the model row must offer a context menu (QA21: one row menu serves catalog, bundled, and user rows)")
        XCTAssertGreaterThanOrEqual(Source.count("pendingRemove", in: Source.models), 3,
                                    "remove button, context menu, and dialog all use the pending-remove state")
    }
}
