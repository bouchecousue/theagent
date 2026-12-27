import XCTest
@testable import TheAgent

final class NetworkIdentityTests: XCTestCase {
    func testOfflineOUIResolutionRejectsLocallyAdministeredAddresses() throws {
        let resolver = try IEEEOUIResolver(tsv: "24\t00000C\tCisco Systems, Inc\n")

        XCTAssertEqual(resolver.organization(for: "00:00:0c:12:34:56"), "Cisco Systems, Inc")
        XCTAssertNil(resolver.organization(for: "02:00:00:00:00:01"))
    }

    func testParsesLLDPNeighborWithoutInventingMissingFields() {
        let capture = """
        12:00:00.000000 00:00:0c:12:34:56 > 01:80:c2:00:00:0e, ethertype LLDP (0x88cc), length 178
            Chassis ID TLV (1), length 7
              Subtype MAC address (4): 00:00:0c:12:34:56
            Port ID TLV (2), length 8
              Subtype Interface Name (5): Gi1/0/24
            System Name TLV (5), length 7
              switch-a
            Management Address TLV (8), length 12
              IPv4 192.0.2.2
            System Description TLV (6), length 18
              Cisco access switch
        """

        let neighbor = TcpdumpDiscoveryParser.parse(capture).first

        XCTAssertEqual(neighbor?.discoveryProtocol, .lldp)
        XCTAssertEqual(neighbor?.sourceMAC, "00:00:0C:12:34:56")
        XCTAssertEqual(neighbor?.chassisID, "00:00:0C:12:34:56")
        XCTAssertEqual(neighbor?.portID, "Gi1/0/24")
        XCTAssertEqual(neighbor?.systemName, "switch-a")
        XCTAssertEqual(neighbor?.managementAddress, "192.0.2.2")
        XCTAssertEqual(neighbor?.platform, "Cisco access switch")
    }

    func testParsesCDPNeighborAsSingleAnnouncement() {
        let capture = """
        12:00:00.000000 00:00:0c:65:43:21 > 01:00:0c:cc:cc:cc, SNAP, length 180
            CDPv2, ttl: 180s
              Device-ID (0x01), length: 8 bytes: switch-b
              Port-ID (0x03), length: 8 bytes: Gi1/0/1
              Platform (0x06), length: 10 bytes: cisco C9300
        """

        let neighbors = TcpdumpDiscoveryParser.parse(capture)

        XCTAssertEqual(neighbors.count, 1)
        XCTAssertEqual(neighbors.first?.discoveryProtocol, .cdp)
        XCTAssertEqual(neighbors.first?.systemName, "switch-b")
        XCTAssertEqual(neighbors.first?.portID, "Gi1/0/1")
        XCTAssertEqual(neighbors.first?.platform, "cisco C9300")
    }
}
