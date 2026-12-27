import Foundation
import XCTest
@testable import NetworkCheckKit

final class TeamCymruASNResolverTests: XCTestCase {
    func testBuildsCanonicalIPv4AndIPv6DNSNames() {
        XCTAssertEqual(
            TeamCymruASNResolver.queryName(for: "216.90.108.31"),
            "31.108.90.216.origin.asn.cymru.com"
        )
        XCTAssertEqual(
            TeamCymruASNResolver.queryName(for: "2001:4860:b002::68"),
            "8.6.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.2.0.0.b.0.6.8.4.1.0.0.2.origin6.asn.cymru.com"
        )
        XCTAssertNil(TeamCymruASNResolver.queryName(for: "not-an-ip"))
        XCTAssertEqual(
            TeamCymruASNResolver.detailsQueryName(for: 15_169),
            "AS15169.asn.cymru.com"
        )
        XCTAssertNil(TeamCymruASNResolver.detailsQueryName(for: 0))
    }

    func testParsesOneBoundOriginAndRejectsAmbiguityOrUntrustedBindings() {
        XCTAssertEqual(
            TeamCymruASNResolver.parse(
                records: ["3333 | 193.0.0.0/21 | NL | ripencc | 1993-09-01"],
                containing: "193.0.0.1"
            ),
            ASNOriginRecord(
                asn: 3_333,
                routedPrefix: "193.0.0.0/21",
                registry: "ripencc"
            )
        )
        XCTAssertNil(TeamCymruASNResolver.parse(
            records: ["3333 64500 | 193.0.0.0/21 | NL | ripencc | 1993-09-01"],
            containing: "193.0.0.1"
        ))
        XCTAssertNil(TeamCymruASNResolver.parse(
            records: [
                "3333 | 193.0.0.0/21 | NL | ripencc | 1993-09-01",
                "64500 | 193.0.0.0/21 | NL | ripencc | 1993-09-01",
            ],
            containing: "193.0.0.1"
        ))
        XCTAssertNil(TeamCymruASNResolver.parse(
            records: ["3333 | 193.0.8.0/21 | NL | ripencc | 1993-09-01"],
            containing: "193.0.0.1"
        ))
        XCTAssertNil(TeamCymruASNResolver.parse(
            records: ["3333 | 193.0.0.1/21 | NL | ripencc | 1993-09-01"],
            containing: "193.0.0.1"
        ))
        XCTAssertNil(TeamCymruASNResolver.parse(
            records: ["3333 | 193.0.0.0/21 | NL | unknown | 1993-09-01"],
            containing: "193.0.0.1"
        ))
    }

    func testChoosesMostSpecificPrefixWhenOriginHasCompatibleRecords() {
        let records = [
            "200780 | 45.85.134.0/23 | FR | ripencc | 2019-06-05",
            "200780 | 45.85.132.0/22 | FR | ripencc | 2019-06-05",
        ]

        XCTAssertEqual(
            TeamCymruASNResolver.parse(
                records: records,
                containing: "45.85.134.131"
            ),
            ASNOriginRecord(
                asn: 200_780,
                routedPrefix: "45.85.134.0/23",
                registry: "ripencc"
            )
        )
        XCTAssertEqual(
            TeamCymruASNResolver.parse(
                records: Array(records.reversed()),
                containing: "45.85.134.131"
            ),
            ASNOriginRecord(
                asn: 200_780,
                routedPrefix: "45.85.134.0/23",
                registry: "ripencc"
            )
        )
    }

    func testParsesOnlyOneStrictlyBoundASNDescription() {
        XCTAssertEqual(
            TeamCymruASNResolver.parseDescription(
                records: ["15169 | US | arin | 2000-03-30 | GOOGLE - Google LLC, US"],
                expectedASN: 15_169,
                expectedRegistry: "arin"
            ),
            "GOOGLE - Google LLC, US"
        )
        XCTAssertNil(TeamCymruASNResolver.parseDescription(
            records: ["15170 | US | arin | 2000-03-30 | WRONG ASN"],
            expectedASN: 15_169,
            expectedRegistry: "arin"
        ))
        XCTAssertNil(TeamCymruASNResolver.parseDescription(
            records: ["15169 | US | ripencc | 2000-03-30 | WRONG REGISTRY"],
            expectedASN: 15_169,
            expectedRegistry: "arin"
        ))
        XCTAssertNil(TeamCymruASNResolver.parseDescription(
            records: [
                "15169 | US | arin | 2000-03-30 | FIRST",
                "15169 | US | arin | 2000-03-30 | SECOND",
            ],
            expectedASN: 15_169,
            expectedRegistry: "arin"
        ))
        XCTAssertNil(TeamCymruASNResolver.parseDescription(
            records: ["15169 | US | arin | 2000-03-30 | \(String(repeating: "A", count: 257))"],
            expectedASN: 15_169,
            expectedRegistry: "arin"
        ))
    }

    func testLiveStrategyUsesTeamCymruThenRipeDatabase() async throws {
        let dnsRecorder = TeamCymruQueryRecorder()
        let resolver = TeamCymruASNResolver { queryName in
            await dnsRecorder.record(queryName)
            if queryName == "AS64500.asn.cymru.com" {
                return ["64500 | FR | ripencc | 2020-01-01 | CYMRU-IPV4"]
            }
            if queryName == "AS64501.asn.cymru.com" {
                return ["64501 | FR | ripencc | 2020-01-01 | CYMRU-IPV6"]
            }
            if queryName.contains("origin6") {
                return ["64501 | 2001:db8::/32 | FR | ripencc | 2020-01-01"]
            }
            return ["64500 | 198.51.100.0/24 | FR | ripencc | 2020-01-01"]
        }
        let httpRecorder = TeamCymruHTTPRequestRecorder()
        let trace = Self.traceTransport()
        let transport = ProbeHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            await httpRecorder.record(request)
            if url.host == "rest.db.ripe.net" {
                let key = url.lastPathComponent.replacingOccurrences(of: ".json", with: "")
                let asName = key == "AS64501" ? "IPV6-OPERATOR" : "IPV4-OPERATOR"
                return Self.jsonResponse(
                    """
                    {
                      "objects":{"object":[{
                        "type":"aut-num",
                        "source":{"id":"ripe"},
                        "primary-key":{"attribute":[{"name":"aut-num","value":"\(key)"}]},
                        "attributes":{"attribute":[
                          {"name":"aut-num","value":"\(key)"},
                          {"name":"as-name","value":"\(asName)"},
                          {"name":"country","value":"FR"}
                        ]}
                      }]}
                    }
                    """,
                    url: url
                )
            }
            return try await trace.data(for: request)
        }
        let engine = DiagnosticEngine(
            configuration: Self.configuration,
            transport: transport,
            pathProvider: .fixed(Self.path),
            webSocketProbe: .fixed(WebSocketDiagnostic(execution: .completed, roundTripMilliseconds: 4)),
            dnsProbe: .fixed(ApplicationDNSDiagnostic(execution: .completed, hostname: "diagnostic.example", resolvedAddresses: ["198.51.100.42"], durationMilliseconds: 2)),
            captivePortalProbe: .fixed(CaptivePortalDiagnostic(execution: .completed, status: .notDetected, httpStatusCode: 204, durationMilliseconds: 3)),
            asnEnrichmentStrategy: .teamCymruRipeDatabase,
            teamCymruASNResolver: resolver
        )

        let report = await engine.run()

        XCTAssertEqual(report.ipv4.context?.asn, 64_500)
        XCTAssertEqual(report.ipv4.context?.routedPrefix, "198.51.100.0/24")
        XCTAssertEqual(report.ipv4.context?.organization, "IPV4-OPERATOR")
        XCTAssertEqual(report.ipv4.context?.asnSource, "Team Cymru DNS")
        XCTAssertEqual(report.ipv4.context?.organizationSource, "RIPE Database")
        XCTAssertEqual(report.ipv4.context?.routingRegistry, "ripencc")
        XCTAssertNil(report.ipv4.context?.registration?.countryCode)
        XCTAssertEqual(report.ipv6.context?.asn, 64_501)
        XCTAssertEqual(report.ipv6.context?.organization, "IPV6-OPERATOR")
        let queries = await dnsRecorder.queries
        XCTAssertEqual(queries.count, 4)
        XCTAssertEqual(Set(queries).count, 4)
        let requests = await httpRecorder.requests
        XCTAssertEqual(requests.filter { $0.url?.host == "rest.db.ripe.net" }.count, 2)
    }

    func testNonRipeRegistryIsNotSentToRipeDatabase() async throws {
        let resolver = TeamCymruASNResolver { queryName in
            if queryName == "AS15169.asn.cymru.com" {
                return ["15169 | US | arin | 2000-03-30 | GOOGLE - Google LLC, US"]
            }
            if queryName.contains("origin6") {
                return ["15169 | 2001:db8::/32 | US | arin | 2005-03-14"]
            }
            return ["15169 | 198.51.100.0/24 | US | arin | 2023-12-28"]
        }
        let trace = Self.traceTransport()
        let transport = ProbeHTTPTransport { request in
            if request.url?.host == "rest.db.ripe.net" {
                XCTFail("A non-RIPE registry result must not trigger RIPE Database")
                throw URLError(.unsupportedURL)
            }
            return try await trace.data(for: request)
        }
        let engine = DiagnosticEngine(
            configuration: Self.configuration,
            transport: transport,
            pathProvider: .fixed(Self.path),
            webSocketProbe: .fixed(WebSocketDiagnostic(execution: .completed, roundTripMilliseconds: 4)),
            dnsProbe: .fixed(ApplicationDNSDiagnostic(execution: .completed, hostname: "diagnostic.example", resolvedAddresses: ["198.51.100.42"], durationMilliseconds: 2)),
            captivePortalProbe: .fixed(CaptivePortalDiagnostic(execution: .completed, status: .notDetected, httpStatusCode: 204, durationMilliseconds: 3)),
            asnEnrichmentStrategy: .teamCymruRipeDatabase,
            teamCymruASNResolver: resolver
        )

        let report = await engine.run()

        XCTAssertEqual(report.ipv4.status, .success)
        XCTAssertEqual(report.ipv4.context?.asn, 15_169)
        XCTAssertEqual(report.ipv4.context?.routedPrefix, "198.51.100.0/24")
        XCTAssertEqual(report.ipv4.context?.routingRegistry, "arin")
        XCTAssertEqual(report.ipv4.context?.organization, "GOOGLE - Google LLC, US")
        XCTAssertEqual(report.ipv4.context?.organizationSource, "Team Cymru DNS")
        XCTAssertNil(report.ipv4.context?.registration)
        XCTAssertEqual(report.ipv6.status, .success)
        XCTAssertEqual(report.ipv6.context?.asn, 15_169)
        XCTAssertEqual(report.ipv6.context?.routedPrefix, "2001:db8::/32")
        XCTAssertEqual(report.ipv6.context?.routingRegistry, "arin")
        XCTAssertEqual(report.ipv6.context?.organization, "GOOGLE - Google LLC, US")
        XCTAssertNil(report.ipv6.context?.registration)
    }

    func testRipeDatabaseFailureKeepsTeamCymruOriginAndDescription() async throws {
        let resolver = TeamCymruASNResolver { queryName in
            if queryName == "AS64500.asn.cymru.com" {
                return ["64500 | FR | ripencc | 2020-01-01 | FALLBACK OPERATOR"]
            }
            if queryName.contains("origin6") {
                return ["64500 | 2001:db8::/32 | FR | ripencc | 2020-01-01"]
            }
            return ["64500 | 198.51.100.0/24 | FR | ripencc | 2020-01-01"]
        }
        let trace = Self.traceTransport()
        let transport = ProbeHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "rest.db.ripe.net" {
                return (
                    Data("not found".utf8),
                    Self.response(url: url, status: 404, contentType: "text/plain")
                )
            }
            return try await trace.data(for: request)
        }
        let engine = DiagnosticEngine(
            configuration: Self.configuration,
            transport: transport,
            pathProvider: .fixed(Self.path),
            webSocketProbe: .fixed(WebSocketDiagnostic(execution: .completed, roundTripMilliseconds: 4)),
            dnsProbe: .fixed(ApplicationDNSDiagnostic(execution: .completed, hostname: "diagnostic.example", resolvedAddresses: ["198.51.100.42"], durationMilliseconds: 2)),
            captivePortalProbe: .fixed(CaptivePortalDiagnostic(execution: .completed, status: .notDetected, httpStatusCode: 204, durationMilliseconds: 3)),
            asnEnrichmentStrategy: .teamCymruRipeDatabase,
            teamCymruASNResolver: resolver
        )

        let report = await engine.run()

        XCTAssertEqual(report.ipv4.context?.asn, 64_500)
        XCTAssertEqual(report.ipv4.context?.routedPrefix, "198.51.100.0/24")
        XCTAssertEqual(report.ipv4.context?.routingRegistry, "ripencc")
        XCTAssertEqual(report.ipv4.context?.organization, "FALLBACK OPERATOR")
        XCTAssertEqual(report.ipv4.context?.organizationSource, "Team Cymru DNS")
        XCTAssertNil(report.ipv4.context?.registration)
        XCTAssertEqual(report.ipv6.context?.asn, 64_500)
        XCTAssertEqual(report.ipv6.context?.routedPrefix, "2001:db8::/32")
        XCTAssertEqual(report.ipv6.context?.organization, "FALLBACK OPERATOR")
        XCTAssertNil(report.ipv6.context?.registration)
    }

    private static let configuration = DiagnosticConfiguration(
        environment: "test",
        publicBaseURL: URL(string: "https://diagnostic.example")!,
        ipv4TraceURL: URL(string: "https://1.1.1.1/cdn-cgi/trace")!,
        ipv6TraceURL: URL(string: "https://[2606:4700:4700::1111]/cdn-cgi/trace")!,
        captiveProbeURL: URL(string: "http://connectivity.diagnostic.example/probe")!,
        sampleCount: 1
    )

    private static let path = NetworkPathSnapshot(
        status: .satisfied,
        interface: .wifi,
        interfaceNames: ["en0"],
        supportsIPv4: true,
        supportsIPv6: true,
        supportsDNS: true,
        isExpensive: false,
        isConstrained: false
    )

    private static func traceTransport() -> ProbeHTTPTransport {
        ProbeHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            let isIPv6 = url.host?.contains(":") == true
            let body = """
            h=\(isIPv6 ? "[2606:4700:4700::1111]" : "1.1.1.1")
            ip=\(isIPv6 ? "2001:db8::42" : "198.51.100.42")
            colo=CDG
            http=http/2
            tls=TLSv1.3
            """
            return (
                Data(body.utf8),
                response(url: url, status: 200, contentType: "text/plain")
            )
        }
    }

    private static func jsonResponse(
        _ body: String,
        url: URL
    ) -> (Data, HTTPURLResponse) {
        (
            Data(body.utf8),
            response(url: url, status: 200, contentType: "application/json")
        )
    }

    private static func response(
        url: URL,
        status: Int,
        contentType: String
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/2",
            headerFields: ["content-type": "\(contentType); charset=utf-8"]
        )!
    }
}

private actor TeamCymruQueryRecorder {
    private(set) var queries: [String] = []

    func record(_ query: String) {
        queries.append(query)
    }
}

private actor TeamCymruHTTPRequestRecorder {
    private(set) var requests: [URLRequest] = []

    func record(_ request: URLRequest) {
        requests.append(request)
    }
}
