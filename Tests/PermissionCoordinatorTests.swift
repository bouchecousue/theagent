@preconcurrency import CoreLocation
import XCTest
@testable import TheAgent

@MainActor
final class PermissionCoordinatorTests: XCTestCase {
    func testPreviouslyDeniedPermissionIsReadAgainAfterSystemSettingsChange() async {
        let manager = SilentLocationManager()
        manager.authorizationStatus = .denied
        let coordinator = PermissionCoordinator(locationManager: manager)
        manager.authorizationStatus = .authorizedAlways
        let result = await coordinator.requestLocationAccess()
        XCTAssertEqual(result, .authorizedAlways)
        XCTAssertEqual(coordinator.locationAuthorization, .authorizedAlways)
        XCTAssertEqual(manager.requestCount, 0)
    }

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

    func testDeniedAndRestrictedOfferSettingsWithoutAnotherRequest() async {
        for status in [CLAuthorizationStatus.denied, .restricted] {
            let manager = SilentLocationManager()
            manager.authorizationStatus = status
            let coordinator = PermissionCoordinator(locationManager: manager)
            _ = await coordinator.requestLocationAccess()
            XCTAssertEqual(coordinator.locationAction, .openSettings)
            XCTAssertNotNil(coordinator.locationGuidance)
            XCTAssertFalse(coordinator.isRequestingLocation)
            XCTAssertEqual(manager.requestCount, 0)
        }
    }

    func testLateAuthorizationAfterTimeoutRefreshesOnceAndClearsWarning() async {
        let manager = SilentLocationManager()
        let coordinator = PermissionCoordinator(locationManager: manager, locationRequestTimeout: .milliseconds(5))
        var changes = 0
        coordinator.onLocationAccessChanged = { changes += 1 }
        _ = await coordinator.requestLocationAccess()
        XCTAssertTrue(coordinator.locationRequestTimedOut)
        XCTAssertFalse(coordinator.isRequestingLocation)
        XCTAssertNotNil(coordinator.locationGuidance)
        manager.authorizationStatus = .authorizedAlways
        coordinator.refreshLocationAuthorization()
        coordinator.refreshLocationAuthorization()
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(coordinator.locationRequestTimedOut)
        XCTAssertNil(coordinator.locationGuidance)
        XCTAssertEqual(coordinator.locationAction, .refresh)
        manager.authorizationStatus = .denied
        coordinator.refreshLocationAuthorization()
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(coordinator.locationAction, .openSettings)
    }

    func testConcurrentRequestsOnlyPresentOnePromptAndRefreshCompletesIt() async {
        let manager = SilentLocationManager()
        let coordinator = PermissionCoordinator(locationManager: manager)
        let first = Task { await coordinator.requestLocationAccess() }
        while manager.requestCount == 0 { await Task.yield() }
        XCTAssertTrue(coordinator.isRequestingLocation)
        _ = await coordinator.requestLocationAccess()
        XCTAssertEqual(manager.requestCount, 1)
        manager.authorizationStatus = .authorizedAlways
        coordinator.refreshLocationAuthorization()
        let result = await first.value
        XCTAssertEqual(result, .authorizedAlways)
        XCTAssertFalse(coordinator.isRequestingLocation)
        XCTAssertNil(coordinator.locationGuidance)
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
