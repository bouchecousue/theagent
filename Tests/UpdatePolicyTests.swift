import Foundation
import XCTest
@testable import TheAgent

final class UpdatePolicyTests: XCTestCase {
    private let feed = "https://github.com/bouchecousue/theagent/releases/latest/download/appcast.xml"
    private let releasePath = "/bouchecousue/theagent/releases/download/v1.2.3/TheAgent-1.2.3.zip"

    func testProductionRequiresANewerNumericBuild() throws {
        let archive = try XCTUnwrap(URL(string: "https://github.com" + releasePath))
        XCTAssertTrue(UpdatePolicy.allows(archive: archive, build: "10", current: 9, feed: feed))
        for build in ["9", "8", "-1", "", "1.2.3", "next", "10b", String(Int.max) + "0"] {
            XCTAssertFalse(UpdatePolicy.allows(archive: archive, build: build, current: 9, feed: feed), build)
        }
    }

    func testProductionRequiresAReleaseZIPFromTheProject() throws {
        XCTAssertFalse(UpdatePolicy.allows(archive: nil, build: "10", current: 9, feed: feed))
        for address in [
            "http://github.com" + releasePath,
            "https://example.org" + releasePath,
            "https://github.com:8443" + releasePath,
            "https://user:pass@github.com" + releasePath,
            "https://github.com/other/project/releases/download/v1.2.3/TheAgent.zip",
            "https://github.com/bouchecousue/theagent/archive/refs/heads/main.zip",
            "https://github.com" + releasePath + ".pkg",
            "https://github.com" + releasePath + "?download=1",
            "https://github.com" + releasePath + "#fragment"
        ] {
            let archive = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(UpdatePolicy.allows(archive: archive, build: "10", current: 9, feed: feed), address)
        }
    }

    func testOnlyAnExplicitValidTestPortChangesTheFeed() {
        let flag = "--signed-update-test-port"
        for arguments in [[], [flag], [flag, "0"], [flag, "1023"], [flag, "65536"], [flag, "invalid"],
                          ["-SUFeedURL", "https://example.org/appcast.xml"]] {
            XCTAssertEqual(UpdatePolicy.feed(production: feed, arguments: arguments), feed)
        }
        for port in ["1024", "65535"] {
            let url = UpdatePolicy.feed(production: feed, arguments: ["TheAgent", flag, port])
            XCTAssertEqual(url, "http://127.0.0.1:\(port)/appcast.xml")
        }
    }

    func testRehearsalEnforcesSameOriginAndStillRequiresANewerZIP() throws {
        let local = UpdatePolicy.feed(production: feed, arguments: ["--signed-update-test-port", "8080"])
        let archive = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/TheAgent.zip"))
        XCTAssertTrue(UpdatePolicy.allows(archive: archive, build: "10", current: 9, feed: local))
        XCTAssertFalse(UpdatePolicy.allows(archive: archive, build: "10", current: 9, feed: feed))
        XCTAssertFalse(UpdatePolicy.allows(archive: archive, build: "9", current: 9, feed: local))
        for address in [
            "https://127.0.0.1:8080/TheAgent.zip",
            "http://127.0.0.1:8081/TheAgent.zip",
            "http://localhost:8080/TheAgent.zip",
            "http://127.0.0.1:8080/TheAgent.pkg",
            "https://github.com" + releasePath
        ] {
            let other = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(UpdatePolicy.allows(archive: other, build: "10", current: 9, feed: local), address)
        }
    }

    func testUnmanagedPolicyReadsAnIsolatedDisablePreference() throws {
        XCTAssertEqual(UpdatePolicy.disabledKey, "DisableAppUpdates")
        let forced = CFPreferencesAppValueIsForced("DisableAppUpdates" as CFString, "fr.bouchecousue.theagent" as CFString)
        try XCTSkipIf(forced, "This Mac has a managed update policy.")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "UpdatePolicyTests.\(UUID().uuidString)"))
        for disabled in [false, true, false] {
            defaults.setVolatileDomain(["DisableAppUpdates": disabled], forName: UserDefaults.argumentDomain)
            XCTAssertEqual(UpdatePolicy.disabled(in: defaults), disabled)
        }
    }

    func testHostRequiresSignedUpdatesWithBackgroundChecksOffByDefault() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(info["SUFeedURL"] as? String, feed)
        let key = try XCTUnwrap(info["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32)
        XCTAssertEqual(info["SUScheduledCheckInterval"] as? Int, 86_400)
        XCTAssertEqual(info["SUSignedFeedFailureExpirationInterval"] as? Int, 0)
        for flag in ["SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction",
                     "SUAllowsAutomaticUpdates"] {
            XCTAssertEqual(info[flag] as? Bool, true, flag)
        }
        for flag in ["SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUEnableSystemProfiling",
                     "SUAllowsKeyRotationBeforeExtraction", "SUAllowsPackageUpdates"] {
            XCTAssertEqual(info[flag] as? Bool, false, flag)
        }
    }
}
