import Foundation
import XCTest
@testable import NetworkCheckKit

final class RipeDatabaseEnrichmentTests: XCTestCase {
    func testLookupUsesTwoReadOnlySameOriginRequestsAndReturnsWhitelistedFields() async throws {
        let recorder = RipeDatabaseRequestRecorder()
        let client = RipeDatabaseClient(transport: ProbeHTTPTransport { request in
            await recorder.record(request)
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/ripe/aut-num/AS3215.json":
                return Self.jsonResponse(
                    """
                    {
                      "objects":{"object":[{
                        "type":"aut-num",
                        "source":{"id":"ripe"},
                        "primary-key":{"attribute":[{"name":"aut-num","value":"AS3215"}]},
                        "attributes":{"attribute":[
                          {"name":"aut-num","value":"AS3215"},
                          {"name":"as-name","value":"  Orange   S.A.  "},
                          {"name":"org","value":"ORG-FT2-RIPE"},
                          {"name":"country","value":"BE"},
                          {"name":"e-mail","value":"not-retained@example.invalid"},
                          {"name":"phone","value":"+00 000 000 000"}
                        ]}
                      }]}
                    }
                    """,
                    url: url
                )
            case "/ripe/organisation/ORG-FT2-RIPE.json":
                return Self.jsonResponse(
                    """
                    {
                      "objects":{"object":[{
                        "type":"organisation",
                        "source":{"id":"RIPE"},
                        "primary-key":{"attribute":[{"name":"organisation","value":"ORG-FT2-RIPE"}]},
                        "attributes":{"attribute":[
                          {"name":"organisation","value":"ORG-FT2-RIPE"},
                          {"name":"org-name","value":"Orange S.A."},
                          {"name":"country","value":"FR"},
                          {"name":"address","value":"not retained"}
                        ]}
                      }]}
                    }
                    """,
                    url: url
                )
            default:
                XCTFail("Unexpected RIPE Database request: \(url)")
                throw URLError(.badURL)
            }
        })

        let registration = try await client.registration(for: 3_215)

        XCTAssertEqual(registration?.asName, "Orange S.A.")
        XCTAssertEqual(registration?.organizationName, "Orange S.A.")
        XCTAssertEqual(registration?.countryCode, "FR")
        XCTAssertEqual(registration?.registry, "RIPE Database")
        let requests = await recorder.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(
            requests.map { $0.url?.absoluteString },
            [
                "https://rest.db.ripe.net/ripe/aut-num/AS3215.json",
                "https://rest.db.ripe.net/ripe/organisation/ORG-FT2-RIPE.json",
            ]
        )
        XCTAssertTrue(requests.allSatisfy { request in
            request.httpMethod == "GET"
                && request.httpBody == nil
                && request.url?.query == nil
                && request.value(forHTTPHeaderField: "Authorization") == nil
                && request.value(forHTTPHeaderField: "Accept") == "application/json"
        })
    }

    func testLookupStopsAfterAutNumWhenNoValidatedOrganizationExists() async throws {
        let recorder = RipeDatabaseRequestRecorder()
        let client = RipeDatabaseClient(transport: ProbeHTTPTransport { request in
            await recorder.record(request)
            let url = try XCTUnwrap(request.url)
            return Self.jsonResponse(
                """
                {
                  "objects":{"object":[{
                    "type":"aut-num",
                    "source":{"id":"ripe"},
                    "primary-key":{"attribute":[{"name":"aut-num","value":"AS64500"}]},
                    "attributes":{"attribute":[
                      {"name":"aut-num","value":"AS64500"},
                      {"name":"as-name","value":"EXAMPLE-NET"},
                      {"name":"org","value":"https://attacker.invalid"},
                      {"name":"country","value":"fr"}
                    ]}
                  }]}
                }
                """,
                url: url
            )
        })

        let registration = try await client.registration(for: 64_500)

        XCTAssertEqual(registration?.asName, "EXAMPLE-NET")
        XCTAssertNil(registration?.organizationName)
        XCTAssertNil(registration?.countryCode)
        let requestCount = await recorder.requests.count
        XCTAssertEqual(requestCount, 1)
    }

    func testLookupRejectsMismatchedASNWithoutFollowingItsOrganizationReference() async throws {
        let recorder = RipeDatabaseRequestRecorder()
        let client = RipeDatabaseClient(transport: ProbeHTTPTransport { request in
            await recorder.record(request)
            let url = try XCTUnwrap(request.url)
            return Self.jsonResponse(
                """
                {
                  "objects":{"object":[{
                    "type":"aut-num",
                    "source":{"id":"ripe"},
                    "primary-key":{"attribute":[{"name":"aut-num","value":"AS64501"}]},
                    "attributes":{"attribute":[
                      {"name":"aut-num","value":"AS64501"},
                      {"name":"as-name","value":"WRONG-ASN"},
                      {"name":"org","value":"ORG-ATTACKER-RIPE"}
                    ]}
                  }]}
                }
                """,
                url: url
            )
        })

        do {
            _ = try await client.registration(for: 64_500)
            XCTFail("The ASN binding must be rejected")
        } catch {
            XCTAssertEqual(error as? RipeDatabaseLookupError, .invalidBinding)
        }
        let requestCount = await recorder.requests.count
        XCTAssertEqual(requestCount, 1)
    }

    func testLookupRejectsOversizedAndMultiObjectResponses() async throws {
        let oversizedClient = RipeDatabaseClient(transport: ProbeHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            return (
                Data(repeating: 0x20, count: 262_145),
                Self.response(url: url, status: 200, contentType: "application/json")
            )
        })
        do {
            _ = try await oversizedClient.registration(for: 64_500)
            XCTFail("An oversized response must be rejected before decoding")
        } catch {
            XCTAssertEqual(error as? RipeDatabaseLookupError, .responseTooLarge)
        }

        let duplicateObject = """
        {
          "objects":{"object":[
            {
              "type":"aut-num",
              "source":{"id":"ripe"},
              "primary-key":{"attribute":[{"name":"aut-num","value":"AS64500"}]},
              "attributes":{"attribute":[{"name":"aut-num","value":"AS64500"}]}
            },
            {
              "type":"aut-num",
              "source":{"id":"ripe"},
              "primary-key":{"attribute":[{"name":"aut-num","value":"AS64500"}]},
              "attributes":{"attribute":[{"name":"aut-num","value":"AS64500"}]}
            }
          ]}
        }
        """
        let multiObjectClient = RipeDatabaseClient(transport: ProbeHTTPTransport { request in
            Self.jsonResponse(duplicateObject, url: try XCTUnwrap(request.url))
        })
        do {
            _ = try await multiObjectClient.registration(for: 64_500)
            XCTFail("A lookup response must contain exactly one bound object")
        } catch {
            XCTAssertEqual(error as? RipeDatabaseLookupError, .invalidBinding)
        }
    }

    func testCancellationDuringOrganizationLookupIsPropagated() async throws {
        let gate = RipeOrganizationCancellationGate()
        let client = RipeDatabaseClient(transport: ProbeHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            if url.path.contains("/organisation/") {
                await gate.signalStarted()
                try await Task.sleep(for: .seconds(60))
                throw URLError(.timedOut)
            }
            return Self.jsonResponse(
                """
                {
                  "objects":{"object":[{
                    "type":"aut-num",
                    "source":{"id":"ripe"},
                    "primary-key":{"attribute":[{"name":"aut-num","value":"AS64500"}]},
                    "attributes":{"attribute":[
                      {"name":"aut-num","value":"AS64500"},
                      {"name":"as-name","value":"EXAMPLE-NET"},
                      {"name":"org","value":"ORG-EXAMPLE-RIPE"}
                    ]}
                  }]}
                }
                """,
                url: url
            )
        })

        let task = Task {
            try await client.registration(for: 64_500)
        }
        await gate.waitUntilStarted()
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Cancelling the diagnostic must cancel RIPE Database enrichment")
        } catch {
            XCTAssertTrue(error is CancellationError)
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

private actor RipeDatabaseRequestRecorder {
    private(set) var requests: [URLRequest] = []

    func record(_ request: URLRequest) {
        requests.append(request)
    }
}

private actor RipeOrganizationCancellationGate {
    private var started = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signalStarted() {
        started = true
        let waiters = waiters
        self.waiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}
