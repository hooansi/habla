import XCTest
@testable import Habla

/// QA20 L1: a staged finish plus a force kill heals completion
/// from the marker, but the old marker held no version stamp.
/// The healed launch then showed the What's New sheet to a user
/// who had just finished setup. The marker now carries the stamp
/// written at finish, and load merges blob and marker stamps.
/// A bare pre-fix marker (content "complete") heals to the
/// current version: one suppressed sheet, never a replayed one.
@MainActor
final class QA20PolishTests: XCTestCase {

    private func makeSuite(_ name: String) -> UserDefaults {
        let suite = "com.whoansi.habla.qa20-\(name)-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func tempMarkerURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("habla-qa20-\(UUID().uuidString).marker")
    }

    private func useMarker(_ marker: URL) {
        AppSettings.onboardingMarkerURLOverride = marker
        addTeardownBlock {
            AppSettings.onboardingMarkerURLOverride = nil
            try? FileManager.default.removeItem(at: marker)
        }
    }

    // Marker write and read: the stamp round-trips, and a bare
    // legacy marker reads present with no stamp.
    func testMarkerStampRoundTrip() {
        let marker = tempMarkerURL()
        useMarker(marker)
        AppSettings.writeOnboardingMarker(at: marker, lastSeenWhatsNewVersion: "1.5.4")
        XCTAssertTrue(AppSettings.onboardingMarkerPresent(at: marker))
        XCTAssertEqual(AppSettings.onboardingMarkerStamp(at: marker), "1.5.4")

        AppSettings.writeOnboardingMarker(at: marker, lastSeenWhatsNewVersion: nil)
        XCTAssertTrue(AppSettings.onboardingMarkerPresent(at: marker))
        XCTAssertNil(AppSettings.onboardingMarkerStamp(at: marker))
    }

    // The stamp merge table. A marker stamp at the current
    // version beats a stale blob stamp. A blob stamp wins over
    // an older marker stamp. A bare legacy marker with no blob
    // stamp heals to the current version. No records, no stamp.
    func testMergedWhatsNewStampTable() {
        let current = "1.5.4"
        let old = "1.5.3"
        XCTAssertEqual(
            AppSettings.mergedWhatsNewStamp(
                blobStamp: old, markerStamp: current, markerPresent: true, currentKey: current),
            current)
        XCTAssertEqual(
            AppSettings.mergedWhatsNewStamp(
                blobStamp: current, markerStamp: old, markerPresent: true, currentKey: current),
            current)
        XCTAssertEqual(
            AppSettings.mergedWhatsNewStamp(
                blobStamp: nil, markerStamp: old, markerPresent: true, currentKey: current),
            old)
        XCTAssertEqual(
            AppSettings.mergedWhatsNewStamp(
                blobStamp: old, markerStamp: nil, markerPresent: true, currentKey: current),
            old)
        XCTAssertEqual(
            AppSettings.mergedWhatsNewStamp(
                blobStamp: nil, markerStamp: nil, markerPresent: true, currentKey: current),
            current)
        XCTAssertEqual(
            AppSettings.mergedWhatsNewStamp(
                blobStamp: old, markerStamp: nil, markerPresent: false, currentKey: current),
            old)
        XCTAssertNil(
            AppSettings.mergedWhatsNewStamp(
                blobStamp: nil, markerStamp: nil, markerPresent: false, currentKey: current))
    }

    // Kill state after a stamped finish: the blob is lost and
    // the marker carries the current stamp. The healed load
    // lands on Home with no What's New sheet.
    func testStampedMarkerOnlyLoadSuppressesSheet() {
        let marker = tempMarkerURL()
        useMarker(marker)
        AppSettings.writeOnboardingMarker(
            at: marker, lastSeenWhatsNewVersion: Changelog.whatsNewKey)

        let reloaded = AppSettings(defaults: makeSuite("stampedmarker"))
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertEqual(reloaded.lastSeenWhatsNewVersion, Changelog.whatsNewKey)
    }

    // Pre-fix marker: bare "complete", no stamp, no blob. Load
    // heals the stamp to the current version, so the sheet
    // stays away. The heal reaches the blob on the next save.
    func testLegacyMarkerOnlyLoadHealsStamp() {
        let marker = tempMarkerURL()
        useMarker(marker)
        AppSettings.writeOnboardingMarker(at: marker, lastSeenWhatsNewVersion: nil)

        let reloaded = AppSettings(defaults: makeSuite("legacymarker"))
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertEqual(reloaded.lastSeenWhatsNewVersion, Changelog.whatsNewKey)
    }

    // An existing user on an older stamp with no marker still
    // gets the sheet for the current version.
    func testOlderBlobStampStillShowsSheet() {
        useMarker(tempMarkerURL())
        let defaults = makeSuite("olderblob")
        let settings = AppSettings(defaults: defaults)
        settings.lastSeenWhatsNewVersion = "0.0-old"
        settings.hasCompletedOnboarding = true
        try? FileManager.default.removeItem(
            at: AppSettings.onboardingCompletionMarkerURL)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertEqual(reloaded.lastSeenWhatsNewVersion, "0.0-old")
        XCTAssertNotEqual(reloaded.lastSeenWhatsNewVersion, Changelog.whatsNewKey)
    }

#if DEBUG
    // Staged finish plus kill, in finish order: the stamp lands
    // first, then completion writes the marker at once. The
    // blob never persists while staged. The healed load shows
    // Home and no sheet.
    func testStagedFinishMarkerCarriesStamp() {
        let marker = tempMarkerURL()
        useMarker(marker)
        let defaults = makeSuite("stagefinishstamp")
        let settings = AppSettings(defaults: defaults)
        defer { settings.stageMarketingLook(false) }
        settings.stageMarketingLook(true)
        XCTAssertTrue(AppSettings.writesSuspended)

        settings.lastSeenWhatsNewVersion = Changelog.whatsNewKey
        settings.hasCompletedOnboarding = true
        XCTAssertTrue(AppSettings.writesSuspended)
        XCTAssertEqual(
            AppSettings.onboardingMarkerStamp(at: marker), Changelog.whatsNewKey)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertEqual(reloaded.lastSeenWhatsNewVersion, Changelog.whatsNewKey)
    }

    // A genuine unstaged finish: the blob persists the stamp
    // and the marker carries it too. The next load is unchanged.
    func testUnstagedFinishPersistsStampInBlobAndMarker() {
        let marker = tempMarkerURL()
        useMarker(marker)
        let defaults = makeSuite("unstagedfinish")
        let settings = AppSettings(defaults: defaults)
        settings.lastSeenWhatsNewVersion = Changelog.whatsNewKey
        settings.hasCompletedOnboarding = true
        XCTAssertEqual(
            AppSettings.onboardingMarkerStamp(at: marker), Changelog.whatsNewKey)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertTrue(reloaded.hasCompletedOnboarding)
        XCTAssertEqual(reloaded.lastSeenWhatsNewVersion, Changelog.whatsNewKey)
    }
#endif
}
