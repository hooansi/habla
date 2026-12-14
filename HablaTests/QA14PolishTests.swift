import XCTest
@testable import Habla

/// QA14 polish pins.
///
/// L1: the sidebar History badge counts every row, cancelled
/// included. Its label says so (QA13), and the rail item must
/// carry that same text as its pointer tooltip. The count
/// comes from all history records, not a delivered subset.
/// L2: popover Recent rows mark cancelled records like
/// History does. A blank cancelled row must not read as a
/// delivered dictation with no words.
/// L3: an imported user model lists once on the AI Models
/// page. The catalog keeps it for every picker (selection
/// by design); the Library sections on this page skip it,
/// and "Your own models" stays its one selectable listing
/// with the labeled Remove control from QA3 (#94).
@MainActor
final class QA14PolishTests: XCTestCase {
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

    // MARK: L1 History badge scope and tooltip

    func testHistoryBadgeCountsEveryRecord() {
        XCTAssertEqual(Source.count("case .history: count = state.history.records.count",
                                    in: Source.contentView), 1,
                       "the badge count must cover cancelled rows too")
    }

    func testHistoryRailItemCarriesBadgeHelpText() {
        XCTAssertEqual(Source.count("item.help(Self.railAccessibilityLabel(for: dest, count: count))",
                                    in: Source.contentView), 1,
                       "the History rail item must show its badge label as a tooltip")
    }

    // MARK: L2 popover cancelled marker

    /// The marker follows the record outcome alone: a spoken
    /// cancelled row with words is marked, and a delivered
    /// row never is.
    func testPopoverRecentMarkerFollowsCancelledOutcome() {
        XCTAssertTrue(MenuBarView.showsCancelledMarker(outcome: "cancelled"))
        XCTAssertFalse(MenuBarView.showsCancelledMarker(outcome: "pasted"))
        XCTAssertFalse(MenuBarView.showsCancelledMarker(outcome: "copied to clipboard"))
        XCTAssertFalse(MenuBarView.showsCancelledMarker(outcome: nil))
        XCTAssertFalse(MenuBarView.showsCancelledMarker(outcome: ""))
    }

    func testPopoverRecentRowUsesCancelledMarker() {
        XCTAssertEqual(Source.count("Self.showsCancelledMarker(outcome: record.outcome)",
                                    in: Source.menuBarView), 1,
                       "the Recent row must derive its marker from the record outcome")
        XCTAssertEqual(Source.count("String(localized: \"Cancelled\")",
                                    in: Source.menuBarView), 1,
                       "the Recent row must name the cancelled record")
    }

    // MARK: L3 imported model lists once on the AI Models page

    func testLibraryListsSkipUserModelsButCatalogKeepsThem() throws {
        let library = ModelLibrary()
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa14-fake-\(UUID().uuidString).gguf")
        var data = Data("GGUF".utf8)
        data.append(Data(repeating: 0, count: 64))
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let info = try library.addUserModel(from: source)

        // The catalog keeps the import: pickers and selection
        // paths read speechModels/languageModels everywhere.
        XCTAssertTrue(library.languageModels.contains { $0.id == info.id },
                      "an imported cleanup model must stay selectable from the catalog")
        XCTAssertTrue(library.userModels.contains { $0.id == info.id },
                      "the import must stay in Your own models")

        // The page Library sections skip it, so it lists once.
        XCTAssertFalse(library.libraryLanguageModels.contains { $0.id == info.id },
                       "the Cleanup Model Library must not repeat a user model")
        XCTAssertFalse(library.librarySpeechModels.contains { $0.id == info.id },
                       "the Dictation Model Library must not repeat a user model")

        // Downloadable catalog models still fill the libraries.
        guard let catalogPick = library.languageModels.first(where: {
            !library.isUserModel($0) && !library.downloads.isBundled($0)
        }) else {
            return XCTFail("catalog must contain a non-bundled cleanup model")
        }
        XCTAssertTrue(library.libraryLanguageModels.contains { $0.id == catalogPick.id },
                      "catalog cleanup models must stay in the Cleanup Model Library")
    }

    func testModelsPageKeepsSingleUserListingWithRemove() {
        XCTAssertEqual(Source.count("state.models.librarySpeechModels", in: Source.modelsView), 1,
                       "the Dictation Model Library must use the deduped list")
        XCTAssertEqual(Source.count("state.models.libraryLanguageModels", in: Source.modelsView), 1,
                       "the Cleanup Model Library must use the deduped list")
        XCTAssertEqual(Source.count("ForEach(state.models.userModels)", in: Source.modelsView), 1,
                       "Your own models stays the one user listing")
        XCTAssertEqual(Source.count(".help(\"Remove this model and its file\")", in: Source.modelsView), 1,
                       "the labeled Remove control from QA3 must stay")
    }

    // MARK: Source pins

    private enum Source {
        static let contentView = read("Habla/UI/ContentView.swift")
        static let menuBarView = read("Habla/UI/MenuBarView.swift")
        static let modelsView = read("Habla/Settings/ModelsSettingsView.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }
}
