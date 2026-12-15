import XCTest
@testable import Habla

/// QA15 polish pins.
/// L3: a History record names the resolved delivery target, not the
/// frontmost app captured at record start (Habla frontmost at toggle
/// recorded "Habla" for a delivery into TextEdit).
/// L4: the debug aiaction hook logs each result once: one observer,
/// one log line per outcome branch.
/// L1/L2: settings flush to disk only on rare exit paths (onboarding
/// finish, app termination), never in the per-setting save path.
final class QA15PolishTests: XCTestCase {

    // MARK: L3 record identity derivation

    /// The resolved target wins over the frontmost snapshot, for both
    /// the name and the bundle id.
    func testRecordIdentityPrefersResolvedTarget() {
        let identity = DictationController.recordAppIdentity(
            targetName: "TextEdit", targetBundleID: "com.apple.TextEdit",
            fallbackName: "Habla", fallbackBundleID: "com.whoansi.habla.debug")
        XCTAssertEqual(identity.appName, "TextEdit")
        XCTAssertEqual(identity.bundleID, "com.apple.TextEdit")
    }

    /// A target with only a bundle id still wins over the snapshot.
    func testRecordIdentityTargetBundleOnlyWins() {
        let identity = DictationController.recordAppIdentity(
            targetName: nil, targetBundleID: "com.apple.TextEdit",
            fallbackName: "Habla", fallbackBundleID: "com.whoansi.habla.debug")
        XCTAssertNil(identity.appName)
        XCTAssertEqual(identity.bundleID, "com.apple.TextEdit")
    }

    /// No target: the record keeps the frontmost snapshot from record
    /// start (clipboard-only sessions that never had a destination).
    func testRecordIdentityFallsBackToFrontmostSnapshot() {
        let identity = DictationController.recordAppIdentity(
            targetName: nil, targetBundleID: nil,
            fallbackName: "Finder", fallbackBundleID: "com.apple.finder")
        XCTAssertEqual(identity.appName, "Finder")
        XCTAssertEqual(identity.bundleID, "com.apple.finder")
    }

    /// No target and no snapshot: both stay nil, as older records do.
    func testRecordIdentityEmptyStaysEmpty() {
        let identity = DictationController.recordAppIdentity(
            targetName: nil, targetBundleID: nil,
            fallbackName: nil, fallbackBundleID: nil)
        XCTAssertNil(identity.appName)
        XCTAssertNil(identity.bundleID)
    }

    // MARK: Source pins

    private enum Source {
        static let controller = read("Habla/Dictation/DictationController.swift")
        static let appDelegate = read("Habla/App/AppDelegate.swift")
        static let appSettings = read("Habla/Support/AppSettings.swift")
        static let welcome = read("Habla/UI/WelcomeView.swift")

        private static func read(_ path: String) -> String {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
            return (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        static func count(_ needle: String, in source: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
    }

    /// No History record may take the stale frontmost snapshot name
    /// directly; every site goes through the target derivation.
    func testNoRecordSiteUsesFrontmostSnapshotName() {
        XCTAssertEqual(Source.count("appName: context.appName", in: Source.controller), 0,
                       "records must resolve the delivery target via recordAppIdentity")
    }

    /// The aiaction debug hook has one observer and logs once per
    /// outcome (deterministic, edited, and five failure branches).
    func testAiactionHookLogsOncePerOutcome() {
        XCTAssertEqual(Source.count("\"yap.debug.aiaction\"", in: Source.appDelegate), 1,
                       "one aiaction observer may log results")
        XCTAssertEqual(Source.count("aiaction-test:", in: Source.appDelegate), 7,
                       "one result line per outcome branch, no duplicate log site")
    }

    /// The one synchronize call lives in flushToDisk, after save(),
    /// guarded by the marketing writes suspension.
    func testSettingsFlushIsExitPathOnly() {
        XCTAssertEqual(Source.count("func flushToDisk()", in: Source.appSettings), 1)
        XCTAssertEqual(Source.count("defaults.synchronize()", in: Source.appSettings), 1,
                       "save() must stay cache-only; the disk flush is exit-path only")
        guard let flushStart = Source.appSettings.range(of: "func flushToDisk()"),
              let syncAt = Source.appSettings.range(of: "defaults.synchronize()") else {
            XCTFail("flushToDisk must synchronize")
            return
        }
        XCTAssertLessThan(flushStart.lowerBound, syncAt.lowerBound,
                          "synchronize belongs inside flushToDisk, not save()")
        let flushBody = Source.appSettings[flushStart.lowerBound...]
        XCTAssertTrue(flushBody.contains("writesSuspended"),
                      "flush must stay a no-op while marketing writes are suspended")
    }

    /// Onboarding finish and app termination flush; those are the
    /// only flush call sites.
    func testFlushCallSitesAreFinishAndTerminate() {
        XCTAssertEqual(Source.count("flushToDisk()", in: Source.welcome), 1,
                       "onboarding finish flushes once")
        XCTAssertEqual(Source.count("state.settings.flushToDisk()", in: Source.appDelegate), 1,
                       "applicationWillTerminate flushes once")
    }
}
