import XCTest
@testable import HimaDash

final class TripperProtocolTests: XCTestCase {
    func testK1GTLVEncodeDecodeRoundTrip() {
        let packet = K1GProtocolCodec.buildRouteCardUpdate(
            sequence: 42,
            maneuver: .turnRight,
            distanceMeters: 350,
            remainingSeconds: 1200,
            streetName: "Av. del Libertador",
            speedLimitKmh: 60
        )
        let decoded = K1GProtocolCodec.decodePacket(packet)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.messageType, .routeCardUpdate)
        XCTAssertEqual(decoded?.sequence, 42)
        XCTAssertEqual(decoded?.fields.count, 5)

        let streetField = decoded?.fields.first(where: { $0.type == K1GTLVTag.streetNameUTF8.rawValue })
        XCTAssertEqual(String(data: streetField?.value ?? Data(), encoding: .utf8), "Av. del Libertador")
    }

    func testK1GJoystickDecodeFramedAndRaw() {
        let framed = K1GProtocolCodec.encodePacket(
            type: .joystickEvent,
            sequence: 7,
            fields: [K1GTLVField(type: .joystickCode, value: Data([0x04]))]
        )
        XCTAssertEqual(K1GProtocolCodec.parseJoystickEvent(from: framed), .right)
        XCTAssertEqual(K1GProtocolCodec.parseJoystickEvent(from: Data([0x05])), .click)
        XCTAssertNil(K1GProtocolCodec.parseJoystickEvent(from: Data([0x99])))
    }

    func testRTPSingleNALAndKeyframeSPSPPS() {
        let packetizer = RTPH264Packetizer(payloadType: 96, ssrc: 0x12345678, initialSequence: 100, maxPayloadSize: 1000)
        let sps = Data([0x67, 0x42, 0x00, 0x1E])
        let pps = Data([0x68, 0xCE, 0x38, 0x80])
        let idr = Data([0x65] + [UInt8](repeating: 0xAA, count: 120))

        let packets = packetizer.packetize(nalUnits: [idr], isKeyframe: true, sps: sps, pps: pps, timestampIncrement90kHz: 15000)
        XCTAssertEqual(packets.count, 3) // SPS + PPS + IDR
        // Last packet must have Marker bit set (byte 1 = 0x80 | 96)
        XCTAssertEqual(packets[0][1] & 0x80, 0)
        XCTAssertEqual(packets[1][1] & 0x80, 0)
        XCTAssertEqual(packets[2][1] & 0x80, 0x80)
        XCTAssertEqual(packets[2][1] & 0x7F, 96)
        // Sequence incremented monotonically
        XCTAssertEqual(packetizer.sequenceNumber, 103)
        XCTAssertEqual(packetizer.rtpTimestamp, 15000)
    }

    func testRTPFU_AFragmentationForLargeNAL() {
        let packetizer = RTPH264Packetizer(payloadType: 96, ssrc: 1, initialSequence: 0, maxPayloadSize: 300)
        let bigNAL = Data([0x65] + [UInt8](repeating: 0x55, count: 800))
        let packets = packetizer.packetize(nalUnits: [bigNAL], isKeyframe: false, sps: nil, pps: nil, timestampIncrement90kHz: 9000)

        XCTAssertGreaterThanOrEqual(packets.count, 3)
        // First FU-A packet must have Start bit (0x80) and FU-A type (28)
        XCTAssertEqual(packets.first![12] & 0x1F, 28)
        XCTAssertEqual(packets.first![13] & 0x80, 0x80)
        // Last FU-A packet must have End bit (0x40) and RTP Marker bit
        XCTAssertEqual(packets.last![13] & 0x40, 0x40)
        XCTAssertEqual(packets.last![1] & 0x80, 0x80)
    }
}
