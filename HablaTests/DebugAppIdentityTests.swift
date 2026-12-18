@testable import Habla
import XCTest

/// Debug must read as its own app next to Release: `Habla Debug`, orange icon.
final class DebugAppIdentityTests: XCTestCase {
    func testProjectKeepsDebugIdentity() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let pbx = try String(contentsOf: root.appendingPathComponent("Habla.xcodeproj/project.pbxproj"),
                             encoding: .utf8)
        XCTAssertTrue(pbx.contains("ASSETCATALOG_COMPILER_APPICON_NAME = AppIconDebug;"))
        XCTAssertTrue(pbx.contains("PRODUCT_NAME = \"Habla Debug\";"))
        XCTAssertTrue(pbx.contains("PRODUCT_MODULE_NAME = Habla;")) // `@testable import Habla` depends on it
    }

    func testBuildScriptSignsDebugWithTheStableCertificate() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("build.sh"), encoding: .utf8)
        XCTAssertTrue(script.contains("--debug-install"),
                      "an ad-hoc Debug install loses its TCC grants at every rebuild")
    }

    func testHostBundleIsTheDebugApp() {
        let info = Bundle.main.infoDictionary
        XCTAssertEqual(info?["CFBundleDisplayName"] as? String, "Habla Debug")
        XCTAssertEqual(info?["CFBundleIconFile"] as? String, "AppIconDebug")
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.whoansi.habla.debug")
        let mark = MenuBarIcon.image(phase: .idle, pulse: 0, spin: 0, style: .dot, colored: false)
        XCTAssertEqual(mark.accessibilityDescription, "Habla Debug")
    }
}
