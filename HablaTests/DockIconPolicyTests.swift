import XCTest
@testable import Habla

final class DockIconPolicyTests: XCTestCase {

    /// The Dock tile shows only while a main window is open and the Dock icon
    /// setting is on. Close the last main window and the tile leaves. Turn the
    /// setting off and the tile stays away even with a window open.
    @MainActor
    func testDockIconFollowsMainWindow() {
        XCTAssertEqual(AppDelegate.dockPolicy(showDockIcon: true, hasOpenMainWindow: true), .regular)
        XCTAssertEqual(AppDelegate.dockPolicy(showDockIcon: true, hasOpenMainWindow: false), .accessory)
        XCTAssertEqual(AppDelegate.dockPolicy(showDockIcon: false, hasOpenMainWindow: true), .accessory)
        XCTAssertEqual(AppDelegate.dockPolicy(showDockIcon: false, hasOpenMainWindow: false), .accessory)
    }
}
