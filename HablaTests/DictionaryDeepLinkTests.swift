import XCTest
@testable import Habla

final class DictionaryDeepLinkTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Persistence.overrideDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        if let dir = Persistence.overrideDirectory { try? FileManager.default.removeItem(at: dir) }
        Persistence.overrideDirectory = nil
        super.tearDown()
    }

    private func add(_ string: String, to store: VocabularyStore) -> DictionaryDeepLink.Result {
        DictionaryDeepLink.handle(URL(string: string)!, vocabulary: store)
    }

    func testAddPersistsAndApplies() {
        let store = VocabularyStore()
        XCTAssertEqual(add("habla://dictionary/add?from=habla&to=Habla", to: store), .added(heard: "habla", written: "Habla"))
        XCTAssertEqual(VocabularyStore().apply(to: "open habla now"), "open Habla now")
    }

    func testPercentEncodedMultiWordPhrase() {
        let store = VocabularyStore()
        XCTAssertEqual(add("habla://dictionary/add?from=chat%20gpt&to=ChatGPT", to: store),
                       .added(heard: "chat gpt", written: "ChatGPT"))
    }

    func testDuplicateIsRejectedNotStacked() {
        let store = VocabularyStore()
        _ = add("habla://dictionary/add?from=habla&to=Habla", to: store)
        XCTAssertEqual(add("habla://dictionary/add?from=Habla&to=HABLA", to: store), .duplicate(heard: "Habla"))
        XCTAssertEqual(store.dictionaries[0].replacements.filter { $0.from.lowercased() == "habla" }.map(\.to), ["Habla"])
    }

    func testBadPairsAreInvalidAndForeignURLsIgnored() {
        let store = VocabularyStore()
        for bad in ["habla://dictionary/add?to=Habla", "habla://dictionary/add?from=habla",
                    "habla://dictionary/add?from=%20&to=Habla", "habla://dictionary/add?from=habla&to=habla"] {
            XCTAssertEqual(add(bad, to: store), .invalid, bad)
        }
        for foreign in ["https://example.com/?from=a&to=b", "habla://settings?from=a&to=b",
                        "habla://dictionary/remove?from=a&to=b"] {
            XCTAssertEqual(add(foreign, to: store), .ignored, foreign)
        }
    }
}
