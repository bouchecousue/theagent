import Darwin
import XCTest
@testable import NetworkCheckKit

final class AppleICMPTracerouteProbeTests: XCTestCase {
    func testTimeExceededMatchesTheEmbeddedProbe() {
        let payload = Array("BCTRACE1-unique".utf8)
        let response = makeICMPError(
            type: 11,
            sequence: 3,
            payload: payload,
            target: [1, 1, 1, 1]
        )

        XCTAssertEqual(
            ICMPv4TracerouteCodec.response(
                response,
                sequence: 3,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            ),
            .timeExceeded
        )
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                response,
                sequence: 4,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            )
        )
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                response,
                sequence: 3,
                payload: payload,
                targetAddress: "9.9.9.9",
                identifier: 0x1234
            )
        )
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                response,
                sequence: 3,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0xabcd
            )
        )
    }

    func testCodecAcceptsIPv4WrappedErrorsAndRejectsEmbeddedCorruption() {
        let payload = Array("BCTRACE1-unique".utf8)
        let bare = makeICMPError(
            type: 3,
            sequence: 7,
            payload: payload,
            target: [1, 1, 1, 1]
        )
        var outerIP = [UInt8](repeating: 0, count: 20)
        outerIP[0] = 0x45
        outerIP[9] = UInt8(IPPROTO_ICMP)

        XCTAssertEqual(
            ICMPv4TracerouteCodec.response(
                outerIP + bare,
                sequence: 7,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            ),
            .destinationUnreachable
        )

        var corrupted = bare
        corrupted[8 + 9] = UInt8(IPPROTO_UDP)
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                corrupted,
                sequence: 7,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            )
        )
    }

    func testDarwinDatagramDeliveredTimeExceededDoesNotRequireOuterChecksum() {
        let payload = Array("BCTRACE1-darwin".utf8)
        let response = makeICMPError(
            type: 11,
            sequence: 2,
            payload: payload,
            target: [1, 1, 1, 1],
            includesVerifiableOuterChecksum: false
        )

        // A SOCK_DGRAM/IPPROTO_ICMP receive on Darwin can expose an ICMP error
        // for which this user-space checksum is not verifiable. The old codec
        // rejected this fixture before inspecting the embedded echo request.
        XCTAssertNotEqual(ICMPv4EchoCodec.checksum(response), 0)
        XCTAssertEqual(
            ICMPv4TracerouteCodec.response(
                response,
                sequence: 2,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            ),
            .timeExceeded
        )
    }

    func testErrorCodecRequiresSupportedCodeAndStrongEmbeddedProbeIdentity() {
        let payload = Array("BCTRACE1-unique".utf8)
        let invalidCode = makeICMPError(
            type: 11,
            code: 1,
            sequence: 3,
            payload: payload,
            target: [1, 1, 1, 1]
        )
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                invalidCode,
                sequence: 3,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            )
        )

        var wrongEchoType = makeICMPError(
            type: 11,
            sequence: 3,
            payload: payload,
            target: [1, 1, 1, 1]
        )
        wrongEchoType[8 + 20] = 0
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                wrongEchoType,
                sequence: 3,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            )
        )

        var fragmented = makeICMPError(
            type: 11,
            sequence: 3,
            payload: payload,
            target: [1, 1, 1, 1]
        )
        fragmented[8 + 7] = 1
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                fragmented,
                sequence: 3,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            )
        )

        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                Array(fragmented.prefix(8 + 20 + 7)),
                sequence: 3,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            )
        )
    }

    func testEchoReplyMarksTheDestinationReached() {
        let payload = Array("BCTRACE1-unique".utf8)
        var reply = ICMPv4EchoCodec.echoRequest(
            identifier: 0x1234,
            sequence: 5,
            payload: payload
        )
        reply[0] = 0
        reply[2] = 0
        reply[3] = 0
        write(ICMPv4EchoCodec.checksum(reply), to: &reply, offset: 2)

        XCTAssertEqual(
            ICMPv4TracerouteCodec.response(
                reply,
                sequence: 5,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0x1234
            ),
            .echoReply
        )
        XCTAssertNil(
            ICMPv4TracerouteCodec.response(
                reply,
                sequence: 5,
                payload: payload,
                targetAddress: "1.1.1.1",
                identifier: 0xabcd
            )
        )
    }

    func testCancellationStopsBlockingWorkerAndPreventsFurtherWork() async {
        let started = expectation(description: "blocking traceroute started")
        let probe = AppleICMPTracerouteProbe.cancellableBlocking { cancellation in
            started.fulfill()
            let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
            while !cancellation.isCancelled,
                  DispatchTime.now().uptimeNanoseconds < deadline {
                usleep(1_000)
            }
            let workAfterCancellation = cancellation.performUnlessCancelled { true }
            return ICMPTracerouteDiagnostic(
                execution: workAfterCancellation == nil ? .cancelled : .error
            )
        }

        let task = Task { await probe.run() }
        await fulfillment(of: [started], timeout: 1)
        task.cancel()
        let diagnostic = await task.value

        XCTAssertEqual(diagnostic.execution, .cancelled)
        XCTAssertLessThanOrEqual(
            AppleICMPTracerouteProbe.cancellationPollSliceMilliseconds,
            25
        )
    }

    func testDiagnosticKeepsSilentHopsWithoutCallingThemFailures() {
        let diagnostic = ICMPTracerouteDiagnostic(
            execution: .completed,
            hops: [
                ICMPTracerouteHop(
                    hop: 1,
                    address: "192.168.1.1",
                    latencyMilliseconds: 2.5,
                    response: .timeExceeded
                ),
                ICMPTracerouteHop(
                    hop: 2,
                    address: nil,
                    latencyMilliseconds: nil,
                    response: .timeout
                ),
                ICMPTracerouteHop(
                    hop: 3,
                    address: "1.1.1.1",
                    latencyMilliseconds: 12,
                    response: .destinationReached
                ),
            ]
        )

        XCTAssertEqual(diagnostic.execution, .completed)
        XCTAssertTrue(diagnostic.reachedDestination)
        XCTAssertEqual(diagnostic.responsiveHopCount, 2)
        XCTAssertEqual(diagnostic.hops.count, 3)
    }

    func testDiagnosticRejectsInconsistentExecutionAndUnorderedHops() {
        let reached = ICMPTracerouteHop(
            hop: 2,
            address: "1.1.1.1",
            latencyMilliseconds: 12,
            response: .destinationReached
        )
        XCTAssertEqual(
            ICMPTracerouteDiagnostic(execution: .partial, hops: [reached]).execution,
            .error
        )

        let unordered = ICMPTracerouteDiagnostic(
            execution: .partial,
            hops: [
                reached,
                ICMPTracerouteHop(
                    hop: 1,
                    address: "192.168.1.1",
                    latencyMilliseconds: 2,
                    response: .timeExceeded
                ),
            ]
        )
        XCTAssertEqual(unordered.execution, .error)
        XCTAssertTrue(unordered.hops.isEmpty)
    }

    private func makeICMPError(
        type: UInt8,
        code: UInt8 = 0,
        sequence: UInt16,
        payload: [UInt8],
        target: [UInt8],
        identifier: UInt16 = 0x1234,
        includesVerifiableOuterChecksum: Bool = true
    ) -> [UInt8] {
        var innerIP = [UInt8](repeating: 0, count: 20)
        innerIP[0] = 0x45
        write(UInt16(20 + 8 + payload.count), to: &innerIP, offset: 2)
        innerIP[8] = 1
        innerIP[9] = UInt8(IPPROTO_ICMP)
        innerIP.replaceSubrange(12..<16, with: [192, 0, 2, 10])
        innerIP.replaceSubrange(16..<20, with: target)
        write(ICMPv4EchoCodec.checksum(innerIP), to: &innerIP, offset: 10)
        let request = ICMPv4EchoCodec.echoRequest(
            identifier: identifier,
            sequence: sequence,
            payload: payload
        )

        var packet = [type, code, 0, 0, 0, 0, 0, 0]
            + innerIP
            + Array(request.prefix(8))
        if includesVerifiableOuterChecksum {
            write(ICMPv4EchoCodec.checksum(packet), to: &packet, offset: 2)
        }
        return packet
    }

    private func write(_ value: UInt16, to bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value >> 8)
        bytes[offset + 1] = UInt8(value & 0xff)
    }
}
