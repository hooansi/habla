import XCTest
@testable import Habla

/// QA5 polish: the launch-at-login toggle must apply through one synchronous
/// decision (error + true service state together), so a refused registration
/// can never leave the toggle lying or the failure invisible.
final class QA5LaunchAtLoginTests: XCTestCase {
    private var savedRegister: (() throws -> Void)!
    private var savedUnregister: (() throws -> Void)!
    private var savedStatus: (() -> Bool)!

    override func setUp() {
        savedRegister = LaunchAtLogin.registerAction
        savedUnregister = LaunchAtLogin.unregisterAction
        savedStatus = LaunchAtLogin.statusEnabledAction
    }

    override func tearDown() {
        LaunchAtLogin.registerAction = savedRegister
        LaunchAtLogin.unregisterAction = savedUnregister
        LaunchAtLogin.statusEnabledAction = savedStatus
    }

    func testApplyReportsRefusalAndTrueState() {
        LaunchAtLogin.statusEnabledAction = { false }
        LaunchAtLogin.registerAction = { throw NSError(domain: "test", code: 1) }
        let result = LaunchAtLogin.apply(true)
        XCTAssertEqual(result.applied, false)
        XCTAssertNotNil(result.error)
    }

    func testApplyReportsSuccess() {
        LaunchAtLogin.statusEnabledAction = { true }
        LaunchAtLogin.registerAction = {}
        let result = LaunchAtLogin.apply(true)
        XCTAssertEqual(result.applied, true)
        XCTAssertNil(result.error)
    }

    func testApplyOffWhenServiceOff() {
        LaunchAtLogin.statusEnabledAction = { false }
        let result = LaunchAtLogin.apply(false)
        XCTAssertEqual(result.applied, false)
        XCTAssertNil(result.error)
    }
}

/// QA5 polish: after an external TCC reset the cached AVFoundation status
/// still reads authorized. The live audio probe result must win over the
/// cached status when resolving what Recheck shows.
final class QA5RecheckLivenessTests: XCTestCase {
    func testProbeDenialOverridesCachedGrant() {
        XCTAssertFalse(PermissionsManager.microphoneGranted(statusGranted: true, probeGranted: false))
        XCTAssertTrue(PermissionsManager.microphoneDenied(statusDenied: false, probeGranted: false))
    }

    func testProbeGrantOverridesCachedDenial() {
        XCTAssertTrue(PermissionsManager.microphoneGranted(statusGranted: false, probeGranted: true))
        XCTAssertFalse(PermissionsManager.microphoneDenied(statusDenied: true, probeGranted: true))
    }

    func testNoProbeKeepsCachedStatus() {
        XCTAssertTrue(PermissionsManager.microphoneGranted(statusGranted: true, probeGranted: nil))
        XCTAssertFalse(PermissionsManager.microphoneGranted(statusGranted: false, probeGranted: nil))
        XCTAssertTrue(PermissionsManager.microphoneDenied(statusDenied: true, probeGranted: nil))
        XCTAssertFalse(PermissionsManager.microphoneDenied(statusDenied: false, probeGranted: nil))
    }
}

/// QA5 polish: the system-audio tap must not be created for the first time
/// while a dictation panel is up (the TCC prompt lands over recording).
/// Cold builds wait for a calm moment; once primed, engage is free.
final class QA5MufflePrimingTests: XCTestCase {
    func testDeferColdTapDuringDictation() {
        XCTAssertFalse(SystemMuffle.shouldCreateTapNow(chainExists: false, hasPrimedChain: false, dictationActive: true))
    }

    func testCalmMomentMayPrime() {
        XCTAssertTrue(SystemMuffle.shouldCreateTapNow(chainExists: false, hasPrimedChain: false, dictationActive: false))
    }

    func testPrimedChainMayEngageMidDictation() {
        XCTAssertTrue(SystemMuffle.shouldCreateTapNow(chainExists: false, hasPrimedChain: true, dictationActive: true))
        XCTAssertTrue(SystemMuffle.shouldCreateTapNow(chainExists: true, hasPrimedChain: false, dictationActive: true))
    }
}

/// QA5 polish: Finder as the insert target has no editable surface. The
/// delivery fallback must say notEditable so the text is copied with visible
/// feedback instead of a Cmd+V into the void reported as "Inserted".
final class QA5FinderInsertTests: XCTestCase {
    func testFinderIsNotEditable() {
        XCTAssertEqual(InsertionContext.classifyFrontmostFallback(bundleIdentifier: "com.apple.finder", hasOnScreenWindow: true), .notEditable)
        XCTAssertEqual(InsertionContext.classifyFrontmostFallback(bundleIdentifier: "com.apple.finder", hasOnScreenWindow: nil), .notEditable)
    }

    func testOtherAppsKeepWindowFallback() {
        XCTAssertEqual(InsertionContext.classifyFrontmostFallback(bundleIdentifier: "com.apple.TextEdit", hasOnScreenWindow: true), .unknown)
        XCTAssertEqual(InsertionContext.classifyFrontmostFallback(bundleIdentifier: "com.apple.TextEdit", hasOnScreenWindow: false), .notEditable)
        XCTAssertEqual(InsertionContext.classifyFrontmostFallback(bundleIdentifier: nil, hasOnScreenWindow: true), .unknown)
    }
}

/// QA5 polish: the popover RECENT preview must ellipsize at a word boundary,
/// never mid-word ("...start ta...").
final class QA5PreviewTruncationTests: XCTestCase {
    func testShortTextUnchanged() {
        XCTAssertEqual(MenuBarView.previewText("Short dictated note.", maxCharacters: 88), "Short dictated note.")
    }

    func testLongTextEndsAtWordBoundary() {
        let text = "Hey team, the quarterly numbers are ready before Friday and the summary deck is attached for your review this afternoon. Thanks a lot."
        let out = MenuBarView.previewText(text, maxCharacters: 88)
        XCTAssertTrue(out.hasSuffix("…"), "expected ellipsis tail, got: \(out)")
        let stem = String(out.dropLast())
        XCTAssertTrue(text.hasPrefix(stem), "stem must be a prefix of the source: \(out)")
        XCTAssertTrue(stem.hasSuffix(" ") == false, "stem must end on a whole word: \(out)")
        let next = text.dropFirst(stem.count).first
        XCTAssertEqual(next, " ", "cut must land on a space, got next=\(String(describing: next)) in: \(out)")
    }

    func testSingleLongWordHardCutWithEllipsis() {
        let text = String(repeating: "a", count: 200)
        let out = MenuBarView.previewText(text, maxCharacters: 88)
        XCTAssertEqual(out.count, 89)
        XCTAssertTrue(out.hasSuffix("…"))
    }

    func testEmptyStateCopyCleanEllipsis() {
        let copy = "No dictations yet. Press ^ + ⌥ + Space and start talking."
        let out = MenuBarView.previewText(copy, maxCharacters: 52)
        XCTAssertEqual(out, "No dictations yet. Press ^ + ⌥ + Space and start…")
    }
}
