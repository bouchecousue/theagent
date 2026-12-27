import XCTest
@testable import TheAgent

final class LocalHistoryStoreTests: XCTestCase {
    func testRetentionAndIncidentPreWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directory: directory)
        let now = Date()
        let old = makeSnapshot(date: now.addingTimeInterval(-LocalHistoryStore.retention - 1))
        let recent = makeSnapshot(date: now.addingTimeInterval(-60))

        _ = try await store.append(old)
        _ = try await store.append(recent)
        let archive = try await store.beginIncident(now: now)

        XCTAssertEqual(archive.snapshots.map(\.id), [recent.id])
        XCTAssertEqual(archive.incidents.first?.snapshotIDs, [recent.id])
        XCTAssertTrue(archive.incidents.first?.isActive == true)
    }

    func testExportIsLocalAndDocumentsCoverageLimits() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directory: directory)
        _ = try await store.append(makeSnapshot(date: Date()))

        let data = try await store.exportData()
        let text = String(decoding: data, as: UTF8.self)

        let version = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(payload?["product"] as? String, "TheAgent \(version)")
        XCTAssertTrue(text.contains("LLDP") && text.contains("CDP"))
        XCTAssertTrue(text.contains("1.1.1.1"))
    }

    func testOlderMeasurementsAreDownsampledWhileIncidentMeasurementsRemain() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directory: directory)
        let now = Date()
        let first = makeSnapshot(date: now.addingTimeInterval(-3 * 24 * 60 * 60))
        let second = makeSnapshot(date: first.capturedAt.addingTimeInterval(10))

        _ = try await store.append(first)
        _ = try await store.beginIncident(now: second.capturedAt, preWindow: 60)
        _ = try await store.append(second)
        _ = try await store.finishIncident(now: second.capturedAt, assessment: nil)
        let archive = try await store.append(makeSnapshot(date: now))

        XCTAssertTrue(archive.snapshots.contains(where: { $0.id == first.id }))
        XCTAssertTrue(archive.snapshots.contains(where: { $0.id == second.id }))
    }

    func testIncidentExportContainsOnlyItsMeasurements() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directory: directory)
        let now = Date()
        let excluded = makeSnapshot(date: now.addingTimeInterval(-600))
        _ = try await store.append(excluded)
        let started = try await store.beginIncident(now: now, preWindow: 60)
        let incidentID = try XCTUnwrap(started.incidents.first?.id)
        let included = makeSnapshot(date: now)
        _ = try await store.append(included)

        let data = try await store.exportData(incidentID: incidentID)
        let text = String(decoding: data, as: UTF8.self)

        let version = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(payload?["product"] as? String, "TheAgent \(version)")
        XCTAssertTrue(text.contains(included.id.uuidString))
        XCTAssertFalse(text.contains(excluded.id.uuidString))
        XCTAssertFalse(text.contains("probeEndpoints"))
    }

    private func makeSnapshot(date: Date) -> NetworkSnapshot {
        NetworkSnapshot(
            capturedAt: date,
            pathStatus: "satisfied",
            interface: InterfaceObservation(name: "en0", kind: "Wi‑Fi", ipv4Addresses: [], ipv6Addresses: [], receivedBytes: nil, transmittedBytes: nil, vpnDetected: false),
            wifi: nil,
            gatewayAddress: nil,
            gateway: .unavailable("test"),
            dns: .measured(10),
            internet: .measured(20),
            proxyEnabled: false,
            constrained: false,
            expensive: false,
            thermalState: "nominal"
        )
    }
}
