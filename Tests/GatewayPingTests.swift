import XCTest
@testable import TheAgent

final class GatewayPingTests: XCTestCase {
    func testIsolatedSpikeDoesNotDominateLatencyOrJitter() {
        let value = observation("""
        64 bytes from localhost: icmp_seq=0 ttl=64 time=107.000 ms
        64 bytes from localhost: icmp_seq=1 ttl=64 time=10.000 ms
        64 bytes from localhost: icmp_seq=2 ttl=64 time=11.000 ms
        3 packets transmitted, 3 packets received, 0.0% packet loss
        round-trip min/avg/max/stddev = 10.000/42.667/107.000/45.493 ms
        """)
        XCTAssertEqual(value.state, .measured)
        XCTAssertEqual(value.latencyMilliseconds, 11)
        XCTAssertEqual(value.ping, PingStatistics(sent: 3, received: 3, jitterMilliseconds: 1))
    }

    func testPartialLossIgnoresDuplicateAndOutOfRangeSequences() throws {
        let value = observation("""
        64 bytes from localhost: icmp_seq=2 ttl=64 time=12.000 ms
        64 bytes from localhost: icmp_seq=2 ttl=64 time=70.000 ms (DUP!)
        64 bytes from localhost: icmp_seq=0 ttl=64 time=4.000 ms
        64 bytes from localhost: icmp_seq=0 ttl=64 time=87.000 ms
        64 bytes from localhost: icmp_seq=3 ttl=64 time=99.000 ms
        3 packets transmitted, 2 packets received, +1 duplicates, 33.3% packet loss
        """)
        XCTAssertEqual(value.state, .measured)
        XCTAssertEqual(value.latencyMilliseconds, 8)
        let ping = try XCTUnwrap(value.ping)
        XCTAssertEqual(ping.lossFraction, 1.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(ping.jitterMilliseconds, 4)
    }

    func testSingleReplyHasNoJitter() {
        let value = observation("""
        Request timeout for icmp_seq 0
        64 bytes from localhost: icmp_seq=1 ttl=64 time=0.075 ms
        3 packets transmitted, 1 packets received, 66.7% packet loss
        """)
        XCTAssertEqual(value.state, .measured)
        XCTAssertEqual(value.latencyMilliseconds, 0.075)
        XCTAssertEqual(value.ping, PingStatistics(sent: 3, received: 1, jitterMilliseconds: nil))
    }

    func testNoReplyIsRecordedAsTotalICMPLoss() {
        let value = observation("3 packets transmitted, 0 packets received, 100.0% packet loss", status: 2)
        XCTAssertEqual(value.state, .failed)
        XCTAssertNil(value.latencyMilliseconds)
        XCTAssertEqual(value.ping?.lossFraction, 1)
        XCTAssertNil(value.ping?.jitterMilliseconds)
    }

    func testLocalErrorsAndTimeoutAreNotPacketLoss() {
        let error = observation("""
        ping: sendto: No route to host
        3 packets transmitted, 0 packets received, 100.0% packet loss
        """, status: 2)
        let timeout = GatewayPing.observation(from: ProcessResult(status: -1, output: "", timedOut: true))
        let incomplete = observation("2 packets transmitted, 0 packets received, 100.0% packet loss", status: 2)
        for value in [error, timeout, incomplete, observation("", status: -1)] {
            XCTAssertEqual(value.state, .unavailable)
            XCTAssertNil(value.ping)
        }
        XCTAssertNotEqual(error.detail, timeout.detail)
    }

    func testLateRepliesWithoutTimingsDoNotInventLatencyOrLoss() {
        let value = observation("""
        3 packets transmitted, 3 packets received, 0.0% packet loss, 3 packets out of wait time
        round-trip min/avg/max/stddev = 1010.000/1040.000/1070.000/24.495 ms
        """)
        XCTAssertEqual(value.state, .unavailable)
        XCTAssertNil(value.latencyMilliseconds)
        XCTAssertEqual(value.ping?.lossFraction, 0)
        XCTAssertNil(value.ping?.jitterMilliseconds)
    }

    private func observation(_ output: String, status: Int32 = 0) -> ProbeObservation {
        GatewayPing.observation(from: ProcessResult(status: status, output: output))
    }
}
