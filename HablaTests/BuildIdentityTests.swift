import XCTest

/// Guards the build identity contract in `build.sh`.
///
/// TCC grants bind to the designated requirement. The certificate-signed
/// product has a stable requirement, so grants persist across reinstalls.
/// A plain `xcodebuild` product is ad-hoc: its requirement holds the code
/// hash, the hash changes each build, and macOS drops the Microphone and
/// system audio grants. These checks keep `build.sh` on the signed path
/// and keep the install step a clean, verified replace.
final class BuildIdentityTests: XCTestCase {
    private var buildScript: String {
        let testFile = URL(filePath: #filePath)
        let root = testFile.deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appendingPathComponent("build.sh")
        return (try? String(contentsOf: script, encoding: .utf8)) ?? ""
    }

    func testBuildScriptReSignsWithStableCertificateAndVerifies() {
        let script = buildScript
        XCTAssertFalse(script.isEmpty, "build.sh must sit at the repo root")
        XCTAssertTrue(script.contains("AF507C74BF2B2E80EEE0D9116722D721F210DEB1"),
                      "build.sh must pin the Apple Development certificate hash")
        XCTAssertTrue(script.contains("codesign --force --deep --options runtime --sign \"$SIGN_IDENTITY\""),
                      "build.sh must re-sign the whole app with the certificate")
        XCTAssertTrue(script.contains("codesign --verify --deep --strict"),
                      "build.sh must verify the signed app")
    }

    func testInstallModeReplacesCleanlyAndVerifiesInstalledCopy() {
        let script = buildScript
        XCTAssertTrue(script.contains("--install"),
                      "build.sh must offer --install as the only install path")
        XCTAssertTrue(script.contains("rm -rf \"$INSTALL_APP\""),
                      "install must remove the old app first; a merge copy can corrupt the sealed bundle")
        XCTAssertTrue(script.contains("ditto \"$APP\" \"$INSTALL_APP\""),
                      "install must copy the verified product as a whole")
        XCTAssertTrue(script.contains("TeamIdentifier=$EXPECTED_TEAM"),
                      "install must check the team of the installed copy")
        XCTAssertTrue(script.contains("WNKA29C7J3"),
                      "the expected team must stay WNKA29C7J3")
        XCTAssertFalse(script.contains("cp -R \"$APP\" /Applications"),
                       "install must not merge-copy over the old app")
    }
}
