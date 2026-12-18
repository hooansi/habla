@testable import Habla
import XCTest

/// Guards repo facts that docs state in prose.
///
/// Each check reads the file that owns the fact. A doc can then point at
/// the owner file and drop its own copy of the value. Keep a check here
/// only for a fact with no better test. Model pins stay in
/// `ModelCatalogTests`. The signed install path stays in
/// `BuildIdentityTests`.
final class RepoContractTests: XCTestCase {
    private var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private func text(_ relativePath: String) -> String {
        let url = root.appendingPathComponent(relativePath)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func testDebugAndReleaseBundleIDsStaySplit() {
        // The Debug app needs its own container and TCC grants.
        // One shared ID makes a host test build fight the installed app.
        let project = text("Habla.xcodeproj/project.pbxproj")
        XCTAssertFalse(project.isEmpty, "project.pbxproj must sit in Habla.xcodeproj")
        XCTAssertTrue(project.contains("com.whoansi.habla.debug"),
                      "the Debug configuration must keep the .debug bundle ID")
        XCTAssertTrue(project.contains("com.whoansi.habla;"),
                      "the Release configuration must keep the plain bundle ID")
    }

    func testWhisperCoreMLFallbackDefineStays() {
        // No fallback define: a model with no encoder folder does not load.
        let manifest = text("Vendor/whisper.cpp/Package.swift")
        XCTAssertFalse(manifest.isEmpty, "Package.swift must sit in Vendor/whisper.cpp")
        XCTAssertTrue(manifest.contains("WHISPER_USE_COREML"),
                      "the whisper target must keep the Core ML encoder on")
        XCTAssertTrue(manifest.contains("WHISPER_COREML_ALLOW_FALLBACK"),
                      "the whisper target must keep the no-encoder fallback on")
    }

    func testSaveAudioDefaultsOff() {
        // Fork rule: a fresh install stores text history only, no audio files.
        let settings = text("Habla/Support/AppSettings.swift")
        XCTAssertFalse(settings.isEmpty, "AppSettings.swift must sit in Habla/Support")
        XCTAssertTrue(settings.contains("saveAudio = loaded?.saveAudio ?? false"),
                      "a fresh install must default saveAudio to false")
    }

    func testScreenshotAndModelGuardsStayWired() {
        // The no-screenshot rule and the staged-model hashes live in
        // scripts now. The docs keep a pointer only.
        let gitignore = text(".gitignore")
        XCTAssertTrue(gitignore.contains("/*.png"),
                      ".gitignore must block root screenshots")
        XCTAssertTrue(gitignore.contains("muffle-probe.csv"),
                      ".gitignore must block local probe evidence")
        let shots = text("Scripts/check-no-screenshots.sh")
        XCTAssertFalse(shots.isEmpty, "Scripts/check-no-screenshots.sh must exist")
        XCTAssertTrue(shots.contains("git ls-files"),
                      "the screenshot check must read the tracked file list")
        let models = text("Scripts/check-staged-models.sh")
        XCTAssertFalse(models.isEmpty, "Scripts/check-staged-models.sh must exist")
        XCTAssertTrue(models.contains("394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
                      "the staged speech model hash must stay pinned in the check script")
        XCTAssertTrue(models.contains("e4165e3a71af97f1b4820da61079826d8752a2088e313af0c7d346796c38eff5"),
                      "the staged language model hash must stay pinned in the check script")
    }

    func testDynamicForkVersionIsStamped() {
        let stamp = text("Scripts/stamp-version.sh")
        XCTAssertFalse(stamp.isEmpty, "Scripts/stamp-version.sh must exist")
        let pbx = text("Habla.xcodeproj/project.pbxproj")
        XCTAssertTrue(pbx.contains("Stamp fork version"),
                      "Habla target must run Stamp fork version build phase")
        XCTAssertTrue(pbx.contains("INFOPLIST_PREPROCESS = YES;"),
                      "Habla target must preprocess Info.plist with BuildVersion.h")
        let plist = text("Habla/Info.plist")
        XCTAssertTrue(plist.contains("HablaForkVersion"),
                      "Info.plist must carry the preprocessed HablaForkVersion key")
        XCTAssertNotEqual(Changelog.whatsNewKey, "1.5.4",
                          "runtime version must come from git/CHANGELOG, not upstream MARKETING_VERSION")
    }
}
