@preconcurrency import CoreLocation
import XCTest
@testable import TheAgent

@MainActor
final class PermissionCoordinatorTests: XCTestCase {
    func testLocationRequestDoesNotWaitForeverWhenMacOSNeverAnswers() async {
        let manager = SilentLocationManager()
        let coordinator = PermissionCoordinator(
            locationManager: manager,
            locationRequestTimeout: .milliseconds(25)
        )
        let finished = expectation(description: "The location request returns")
        var result: CLAuthorizationStatus?
        let task = Task { @MainActor in
            result = await coordinator.requestLocationAccess()
            finished.fulfill()
        }

        await fulfillment(of: [finished], timeout: 0.15)
        task.cancel()
        XCTAssertEqual(result, .notDetermined)
        XCTAssertEqual(manager.requestCount, 1)
    }

    func testCancellingLocationRequestResumesItsContinuation() async {
        let manager = SilentLocationManager()
        let coordinator = PermissionCoordinator(
            locationManager: manager,
            locationRequestTimeout: .seconds(30)
        )
        let finished = expectation(description: "The cancelled request returns")
        let task = Task { @MainActor in
            _ = await coordinator.requestLocationAccess()
            finished.fulfill()
        }
        while manager.requestCount == 0 { await Task.yield() }

        task.cancel()

        await fulfillment(of: [finished], timeout: 0.15)
    }
}

@MainActor
private final class SilentLocationManager: LocationAuthorizationManaging {
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    weak var delegate: CLLocationManagerDelegate?
    private(set) var requestCount = 0

    func requestWhenInUseAuthorization() {
        requestCount += 1
    }
}
