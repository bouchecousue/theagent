import XCTest
import AppKit
@testable import TheAgent

final class TheAgentLaunchModeTests: XCTestCase {
    func testUnregisterHelperMaintenanceMode() {
        XCTAssertEqual(
            TheAgentLaunchMode.maintenanceAction(arguments: ["TheAgent", "--unregister-helper"]),
            .unregisterHelper
        )
    }

    func testVerifyHelperMaintenanceModeReadsInterface() {
        XCTAssertEqual(
            TheAgentLaunchMode.maintenanceAction(arguments: ["TheAgent", "--verify-helper", "en9"]),
            .verifyHelper(interfaceName: "en9")
        )
    }

    func testReregisterHelperMaintenanceMode() {
        XCTAssertEqual(
            TheAgentLaunchMode.maintenanceAction(arguments: ["TheAgent", "--reregister-helper"]),
            .reregisterHelper
        )
    }

    func testVerifyHelperMaintenanceModeRejectsMissingInterface() {
        XCTAssertNil(TheAgentLaunchMode.maintenanceAction(arguments: ["TheAgent", "--verify-helper"]))
        XCTAssertNil(TheAgentLaunchMode.maintenanceAction(arguments: ["TheAgent", "--verify-helper", "--background"]))
    }

    func testBackgroundWindowIsSuppressedWhileAppIsAccessory() {
        XCTAssertTrue(
            DashboardWindowSuppression.shouldSuppress(activationPolicy: .accessory)
        )
    }

    func testBackgroundWindowRemainsVisibleAfterUserOpensRegularApp() {
        XCTAssertFalse(
            DashboardWindowSuppression.shouldSuppress(activationPolicy: .regular)
        )
    }
}
