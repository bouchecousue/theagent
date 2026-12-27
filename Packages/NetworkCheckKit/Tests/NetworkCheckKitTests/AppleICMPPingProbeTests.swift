import XCTest
@testable import NetworkCheckKit

final class AppleICMPPingProbeTests: XCTestCase {
    func testEchoRequestUsesNetworkByteOrderAndAValidChecksum() {
        let request = ICMPv4EchoCodec.echoRequest(
            identifier: 0x1234,
            sequence: 1,
            payload: Array("BCTECH".utf8)
        )

        XCTAssertEqual(
            request,
            [
                0x08, 0x00, 0x0b, 0xfa,
                0x12, 0x34, 0x00, 0x01,
                0x42, 0x43, 0x54, 0x45, 0x43, 0x48,
            ]
        )
        XCTAssertEqual(ICMPv4EchoCodec.checksum(request), 0)
    }

    func testReplyCodecAcceptsBareAndIPv4WrappedReplies() {
        let payload = Array("BCTECH01-unique".utf8)
        let reply = makeReply(sequence: 2, payload: payload)

        XCTAssertTrue(
            ICMPv4EchoCodec.isMatchingEchoReply(
                reply,
                sequence: 2,
                payload: payload
            )
        )

        var ipv4Header = [UInt8](repeating: 0, count: 20)
        ipv4Header[0] = 0x45
        ipv4Header[9] = UInt8(IPPROTO_ICMP)
        XCTAssertTrue(
            ICMPv4EchoCodec.isMatchingEchoReply(
                ipv4Header + reply,
                sequence: 2,
                payload: payload
            )
        )
    }

    func testReplyCodecRejectsWrongSequencePayloadChecksumAndTruncation() {
        let payload = Array("BCTECH01-unique".utf8)
        let reply = makeReply(sequence: 2, payload: payload)

        XCTAssertFalse(
            ICMPv4EchoCodec.isMatchingEchoReply(
                reply,
                sequence: 3,
                payload: payload
            )
        )
        XCTAssertFalse(
            ICMPv4EchoCodec.isMatchingEchoReply(
                reply,
                sequence: 2,
                payload: Array("BCTECH01-other!".utf8)
            )
        )
        var corrupted = reply
        corrupted[corrupted.count - 1] ^= 0xff
        XCTAssertFalse(
            ICMPv4EchoCodec.isMatchingEchoReply(
                corrupted,
                sequence: 2,
                payload: payload
            )
        )
        XCTAssertFalse(
            ICMPv4EchoCodec.isMatchingEchoReply(
                Array(reply.prefix(7)),
                sequence: 2,
                payload: payload
            )
        )
    }

    func testAggregationPreservesPartialLossAndLatencyStatistics() throws {
        let result = ICMPPingDiagnostic.aggregate(
            outcomes: [
                .reply(milliseconds: 12),
                .timeout,
                .reply(milliseconds: 20),
            ]
        )

        XCTAssertEqual(result.execution, .completed)
        XCTAssertEqual(result.target, "1.1.1.1")
        XCTAssertEqual(result.attempts, 3)
        XCTAssertEqual(result.replies, 2)
        XCTAssertEqual(
            try XCTUnwrap(result.lossPercentage),
            100 / 3,
            accuracy: 0.000_001
        )
        XCTAssertEqual(try XCTUnwrap(result.latency).minimumMilliseconds, 12)
        XCTAssertEqual(try XCTUnwrap(result.latency).medianMilliseconds, 16)
        XCTAssertEqual(try XCTUnwrap(result.latency).maximumMilliseconds, 20)
        XCTAssertEqual(try XCTUnwrap(result.latency).jitterMilliseconds, 8)
    }

    func testAggregationReportsTimeoutWithoutCallingItConnectivityFailure() {
        let result = ICMPPingDiagnostic.aggregate(
            outcomes: [.timeout, .timeout, .timeout]
        )

        XCTAssertEqual(result.execution, .timeout)
        XCTAssertEqual(result.attempts, 3)
        XCTAssertEqual(result.replies, 0)
        XCTAssertEqual(result.lossPercentage, 100)
        XCTAssertNil(result.latency)
    }

    func testInvalidCompletedMeasurementFailsClosed() {
        let result = ICMPPingDiagnostic(
            execution: .completed,
            attempts: 3,
            replies: 2,
            latencySamples: [10]
        )

        XCTAssertEqual(result.execution, .error)
        XCTAssertEqual(result.replies, 0)
        XCTAssertNil(result.latency)
    }

    func testLiveProbeBudgetsCannotBeExpandedByCallers() {
        XCTAssertEqual(AppleICMPPingProbe.target, "1.1.1.1")
        XCTAssertEqual(AppleICMPPingProbe.maximumAttempts, 3)
        XCTAssertEqual(AppleICMPPingProbe.timeoutPerAttemptMilliseconds, 600)
    }

    private func makeReply(sequence: UInt16, payload: [UInt8]) -> [UInt8] {
        var reply = ICMPv4EchoCodec.echoRequest(
            identifier: 0x1234,
            sequence: sequence,
            payload: payload
        )
        reply[0] = 0
        reply[2] = 0
        reply[3] = 0
        let checksum = ICMPv4EchoCodec.checksum(reply)
        reply[2] = UInt8(checksum >> 8)
        reply[3] = UInt8(checksum & 0xff)
        return reply
    }
}
