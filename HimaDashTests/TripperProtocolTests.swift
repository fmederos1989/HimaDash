import XCTest
import Security
@testable import HimaDash

final class TripperProtocolTests: XCTestCase {
    func testGoldenCommandPacketsAndPatchSequence() {
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.authRequest(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 08 04 00 01 01")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.navContext(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 05 2E 00 01 1E")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.emptyLists(), maxBytes: 64),
                       "00 2A 00 06 00 00 00 00 02 01 00 05 4B 31 47 20 00 05 2F 00 01 00 05 30 00 01 00 05 31 00 01 00 05 32 00 01 00 05 33 00 01 00")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.navStart(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 06 80 00 01 0B")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.projectionFrame(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 05 56 00 01 55")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.projectionOn(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 06 05 00 01 55")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.projectionStop(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 05 56 00 01 AA")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.projectionOff(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 06 05 00 01 AA")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.frameDecodedIdrAck(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 06 11 00 01 55")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.frameDecodedPAck(), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 06 12 00 01 55")
        XCTAssertEqual(K1GProtocolCodec.hexPreview(K1GProtocolCodec.buttonAck(code: 0x14), maxBytes: 32),
                       "00 16 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 06 80 00 01 14")

        let patched = K1GProtocolCodec.patchSequence(K1GProtocolCodec.authRequest(), sequence: 0x2A)
        XCTAssertEqual(patched[16], 0x2A)
        XCTAssertEqual(Int(patched[0]) << 8 | Int(patched[1]), patched.count)
    }

    func testParseIncomingTLVsAndTruncationSafety() {
        // 8-byte incoming header: outer_len=0x0012 (18), seg_count=2, ignored=0
        let valid = K1GProtocolCodec.hexData("0012000200000000" + "0900000114" + "0906000155")
        let tlvs = K1GProtocolCodec.parseIncomingTLVs(valid)
        XCTAssertEqual(tlvs.count, 2)
        XCTAssertEqual(tlvs[0], K1GTLV(type: 0x09, sub: 0x00, value: Data([0x14])))
        XCTAssertEqual(tlvs[1], K1GTLV(type: 0x09, sub: 0x06, value: Data([0x55])))

        // Truncated second TLV must be safely omitted
        let truncated = K1GProtocolCodec.hexData("0012000200000000" + "0900000114" + "07000080AABB")
        let partial = K1GProtocolCodec.parseIncomingTLVs(truncated)
        XCTAssertEqual(partial.count, 1)
        XCTAssertEqual(partial[0], K1GTLV(type: 0x09, sub: 0x00, value: Data([0x14])))

        // Short packet (< 8 bytes) returns empty
        XCTAssertTrue(K1GProtocolCodec.parseIncomingTLVs(Data([0x00, 0x04, 0x00])).isEmpty)
    }

    func testDynamicRSA1024AuthStateRoundTripAndRetry() throws {
        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 1024,
            kSecAttrIsPermanent as String: false
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyAttrs as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let pubDER = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            XCTFail("Failed to generate ephemeral RSA-1024 keypair: \(String(describing: error?.takeRetainedValue()))")
            return
        }

        let parsed = try parseRSAPublicKeyDER(pubDER)
        XCTAssertEqual(parsed.modulus.count, 128)

        let ssid = "RE_731W_240923"
        let auth = K1GAuthState(ssid: ssid)

        // Feed exponent first, then modulus
        XCTAssertEqual(auth.ingest(K1GTLV(type: 0x07, sub: 0x03, value: parsed.exponent)), .none)
        let action = auth.ingest(K1GTLV(type: 0x07, sub: 0x00, value: parsed.modulus))

        guard case .sendKey(let keyPacket) = action else {
            XCTFail("Expected .sendKey action once both RSA halves were ingested")
            return
        }

        // Exact 149-byte (0x0095) q3c.d packet
        XCTAssertEqual(keyPacket.count, 149)
        XCTAssertEqual(K1GProtocolCodec.hexPreview(keyPacket, maxBytes: 21),
                       "00 95 00 02 00 00 00 00 02 01 00 05 4B 31 47 20 00 08 00 00 80")

        let ciphertext = Data(keyPacket.suffix(128))
        guard let decrypted = SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, ciphertext as CFData, &error) as Data?,
              let sessionKey = auth.sessionKey else {
            XCTFail("Failed to decrypt session key: \(String(describing: error?.takeRetainedValue()))")
            return
        }

        var expected = Data(ssid.utf8)
        expected.append(sessionKey)
        XCTAssertEqual(sessionKey.count, 32)
        XCTAssertEqual(decrypted, expected)

        // Confirmation
        XCTAssertEqual(auth.ingest(K1GTLV(type: 0x07, sub: 0x01, value: Data([0x01]))), .confirmed)
        XCTAssertTrue(auth.isConfirmed)

        // Rejection resets & retries up to 5 times
        let retryAuth = K1GAuthState(ssid: ssid)
        for i in 1...6 {
            let res = retryAuth.ingest(K1GTLV(type: 0x07, sub: 0x01, value: Data([0x00])))
            XCTAssertEqual(res, .rejected(retryCount: i, shouldRetry: i <= 5))
            XCTAssertNil(retryAuth.sessionKey)
        }
    }

    func testRouteCardActiveNavHeartbeatAndInitialBurst() {
        let burst = K1GProtocolCodec.initialBurst(
            hostname: "HimaDash",
            batteryPercent: 75,
            isCharging: true,
            gpsOn: true
        )
        XCTAssertEqual(burst.count, 9)
        XCTAssertEqual(burst[0], K1GProtocolCodec.authRequest())
        XCTAssertEqual(burst[7], K1GProtocolCodec.versionQuery())
        XCTAssertEqual(burst[8].count, 0x44)
        XCTAssertNotNil(burst[8].range(of: Data([0x06, 0x04, 0x00, 0x01, 175]))) // 75 + 100
        XCTAssertNotNil(burst[8].range(of: Data([0x06, 0x0F, 0x00, 0x01, 0x55]))) // charging

        let card = K1GProtocolCodec.buildRouteCard(
            title: "Punta del Este",
            projectionOn: true,
            maneuverCode: K1GProtocolCodec.maneuverNone,
            distanceToTurnMeters: 350,
            totalDistanceMeters: 2300,
            remainingSeconds: 1800
        )
        XCTAssertEqual(Int(card[0]) << 8 | Int(card[1]), card.count)
        XCTAssertEqual(Int(card[2]) << 8 | Int(card[3]), 0x10)
        XCTAssertNotNil(card.range(of: Data([0x06, 0x05, 0x00, 0x01, 0x55]))) // projection ON
        XCTAssertNotNil(card.range(of: Data([0x05, 0x02, 0x00, 0x01, 0xFF]))) // hide native bubble
        XCTAssertNotNil(card.range(of: Data([0x05, 0x03, 0x00, 0x01, 0xFF]))) // no ghost roundabout
        XCTAssertNil(card.range(of: Data([0x05, 0x05, 0x00, 0x02])))          // no fake secondary distance

        let active = K1GProtocolCodec.buildActiveNavPacket(
            maneuverCode: K1GProtocolCodec.maneuverNone,
            distanceToTurnMeters: 500,
            totalDistanceMeters: 2300,
            roadName: "",
            projectionOn: true
        )
        XCTAssertEqual(Int(active[0]) << 8 | Int(active[1]), active.count)
        XCTAssertNotNil(active.range(of: Data([0x05, 0x02, 0x00, 0x01, 0xFF]))) // hide native bubble
        XCTAssertNotNil(active.range(of: Data([0x05, 0x03, 0x00, 0x01, 0xFF]))) // no next maneuver
        XCTAssertNotNil(active.range(of: Data([0x05, 0x04, 0x00, 0x02, 0x01, 0xF4]))) // 500 m
        XCTAssertNotNil(active.range(of: Data([0x05, 0x06, 0x00, 0x01, 0x30]))) // meters
        XCTAssertNotNil(active.range(of: Data([0x05, 0x09, 0x00, 0x02, 0x00, 0x17]))) // 23 = 2.3 km
        XCTAssertNotNil(active.range(of: Data([0x05, 0x46, 0x00, 0x01, 0x10]))) // km tenths

        let hb = K1GProtocolCodec.buildStatusHeartbeat(
            temperatureC: 22,
            batteryPercent: 80,
            isCharging: false,
            gpsOn: true,
            headingDegrees: 270
        )
        XCTAssertEqual(hb.count, 0x49)
        XCTAssertNotNil(hb.range(of: Data([0x06, 0x10, 0x00, 0x01, 62]))) // 22 + 40
        XCTAssertNotNil(hb.range(of: Data([0x06, 0x04, 0x00, 0x01, 180]))) // 80 + 100
        XCTAssertNotNil(hb.range(of: Data([0x05, 0x2D, 0x00, 0x02, 0x01, 0x0E]))) // 270 deg
    }

    func testMapDashButtonBytes() {
        XCTAssertEqual(K1GProtocolCodec.mapDashButtonByte(0x14), .left)
        XCTAssertEqual(K1GProtocolCodec.mapDashButtonByte(0x13), .right)
        XCTAssertEqual(K1GProtocolCodec.mapDashButtonByte(0x15), .down)
        XCTAssertEqual(K1GProtocolCodec.mapDashButtonByte(0x12), .up)
        XCTAssertEqual(K1GProtocolCodec.mapDashButtonByte(0x18), .click)
        XCTAssertNil(K1GProtocolCodec.mapDashButtonByte(0x99))
    }

    func testNormalizeSPSForDash() {
        let spsL30 = Data([0x67, 0x42, 0xC0, 0x1E, 0x8D, 0x8D])
        XCTAssertEqual(RTPH264Packetizer.normalizeSPSForDash(spsL30),
                       Data([0x67, 0x42, 0x00, 0x29, 0x8D, 0x8D]))

        let spsL31 = Data([0x67, 0x42, 0xE0, 0x1F, 0xAA])
        XCTAssertEqual(RTPH264Packetizer.normalizeSPSForDash(spsL31),
                       Data([0x67, 0x42, 0x00, 0x29, 0xAA]))

        let highProfile = Data([0x67, 0x64, 0x00, 0x29, 0xAC])
        XCTAssertEqual(RTPH264Packetizer.normalizeSPSForDash(highProfile), highProfile)
    }

    func testRTPKeyframeBundlingAndWithholdWithoutParameterSets() {
        let packetizer = RTPH264Packetizer(payloadType: 96, ssrc: 0x12345678, initialSequence: 100, maxPayloadSize: 300)
        let sps = Data([0x67, 0x42, 0xC0, 0x1E, 0x01, 0x02])
        let pps = Data([0x68, 0xCA, 0x43, 0xC8])
        let sei = Data([0x06, 0x05, 0xAA, 0xBB])
        let aud = Data([0x09, 0xF0])
        let idr = Data([0x65] + [UInt8](repeating: 0xAA, count: 700))

        // Without SPS/PPS cached, IDR must be withheld
        XCTAssertTrue(packetizer.packetize(nalUnits: [sei, aud, idr], isKeyframe: true, sps: nil, pps: nil, timestampIncrement90kHz: 22500).isEmpty)

        // With SPS/PPS provided, SPS (normalized) + 00000001 + PPS + 00000001 + IDR are bundled into ONE FU-A chain
        let packets = packetizer.packetize(nalUnits: [sei, aud, idr], isKeyframe: true, sps: sps, pps: pps, timestampIncrement90kHz: 22500)
        XCTAssertGreaterThanOrEqual(packets.count, 3)

        // First FU-A packet: header byte of bundled SPS is 0x67 -> FU indicator = 0x7C, FU header = 0x87 (S=1, type=7)
        XCTAssertEqual(packets[0][12], 0x7C)
        XCTAssertEqual(packets[0][13], 0x87)
        XCTAssertEqual(packets[0][1] & 0x80, 0x00)
        // Reassembled payload starts with normalized 42 00 29 (after 0x67)
        XCTAssertEqual(Array(packets[0][14..<17]), [0x42, 0x00, 0x29])

        // Last FU-A packet: FU header = 0x47 (E=1, type=7), Marker bit = 1
        XCTAssertEqual(packets.last![12], 0x7C)
        XCTAssertEqual(packets.last![13], 0x47)
        XCTAssertEqual(packets.last![1] & 0x80, 0x80)
        XCTAssertEqual(packets.last![1] & 0x7F, 96)

        // Verify reassembled compound payload contains Annex-B separators with PPS and IDR
        var reassembled = Data([0x67])
        for pkt in packets {
            reassembled.append(pkt.dropFirst(14))
        }
        let expected = RTPH264Packetizer.bundleSPSPPSIDR(
            sps: Data([0x67, 0x42, 0x00, 0x29, 0x01, 0x02]),
            pps: pps,
            idr: idr
        )
        XCTAssertEqual(reassembled, expected)
        XCTAssertEqual(packetizer.rtpTimestamp, 22500)
    }

    func testRTPNonIDRFrameSingleAndFragmented() {
        let packetizer = RTPH264Packetizer(payloadType: 96, ssrc: 1, initialSequence: 10, maxPayloadSize: 300)
        let smallP = Data([0x41] + [UInt8](repeating: 0x11, count: 120))
        let single = packetizer.packetize(nalUnits: [smallP], isKeyframe: false, sps: nil, pps: nil, timestampIncrement90kHz: 15000)
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(single[0][1] & 0x80, 0x80)
        XCTAssertEqual(Data(single[0].dropFirst(12)), smallP)

        let bigP = Data([0x41] + [UInt8](repeating: 0x22, count: 700))
        let frag = packetizer.packetize(nalUnits: [bigP], isKeyframe: false, sps: nil, pps: nil, timestampIncrement90kHz: 15000)
        XCTAssertGreaterThanOrEqual(frag.count, 3)
        XCTAssertEqual(frag.first![12], 0x5C) // (0x41 & 0xE0) | 28
        XCTAssertEqual(frag.first![13], 0x81) // S=1, type=1
        XCTAssertEqual(frag.last![13], 0x41)  // E=1, type=1
        XCTAssertEqual(frag.last![1] & 0x80, 0x80)
    }

    func testKeepScreenAwakeDefaultAndDecoding() throws {
        XCTAssertTrue(TripperDashConfig().keepScreenAwake)

        let decodedEmpty = try JSONDecoder().decode(TripperDashConfig.self, from: Data("{}".utf8))
        XCTAssertTrue(decodedEmpty.keepScreenAwake)

        let decodedFalse = try JSONDecoder().decode(
            TripperDashConfig.self,
            from: Data(#"{"keepScreenAwake":false}"#.utf8)
        )
        XCTAssertFalse(decodedFalse.keepScreenAwake)
    }

    func testJoystickConfigDefaultAndVoiceFormatting() throws {
        XCTAssertFalse(TripperDashConfig().hideNativeManeuverBubble)

        let decodedEmpty = try JSONDecoder().decode(TripperDashConfig.self, from: Data("{}".utf8))
        XCTAssertFalse(decodedEmpty.hideNativeManeuverBubble)

        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Av. Italia... a 1.5 kilómetros   a 60 km/h"),
            "Avenida Italia, a 1 coma 5 kilómetros a 60 kilómetros por hora"
        )
        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Bv. Artigas y Blvr. España — Gral. Rivera Dr. Soca"),
            "Bulevar Artigas y Bulevar España — General Rivera Doctor Soca"
        )
        XCTAssertEqual(VoiceAlertService.formatSpokenDistance(35), "50 metros")
        XCTAssertEqual(VoiceAlertService.formatSpokenDistance(78), "80 metros")
        XCTAssertEqual(VoiceAlertService.formatSpokenDistance(480), "500 metros")
        XCTAssertEqual(VoiceAlertService.formatSpokenDistance(1000), "1 kilómetro")
        XCTAssertEqual(VoiceAlertService.formatSpokenDistance(1500), "1 coma 5 kilómetros")
        XCTAssertEqual(VoiceAlertService.formatSpokenDistance(2000), "2 kilómetros")
    }

    // MARK: - Minimal ASN.1 DER Parser Helper for Test Keypair

    private func parseRSAPublicKeyDER(_ der: Data) throws -> (modulus: Data, exponent: Data) {
        let bytes = [UInt8](der)
        var offset = 0

        func readLen() throws -> Int {
            guard offset < bytes.count else { throw NSError(domain: "DER", code: 1) }
            let first = Int(bytes[offset]); offset += 1
            if (first & 0x80) == 0 { return first }
            let count = first & 0x7F
            guard offset + count <= bytes.count else { throw NSError(domain: "DER", code: 2) }
            var len = 0
            for _ in 0..<count {
                len = (len << 8) | Int(bytes[offset]); offset += 1
            }
            return len
        }

        func readInteger() throws -> Data {
            guard offset < bytes.count, bytes[offset] == 0x02 else { throw NSError(domain: "DER", code: 3) }
            offset += 1
            let len = try readLen()
            guard offset + len <= bytes.count else { throw NSError(domain: "DER", code: 4) }
            var slice = Array(bytes[offset..<(offset + len)])
            offset += len
            while slice.count > 1 && slice[0] == 0x00 {
                slice.removeFirst()
            }
            return Data(slice)
        }

        guard offset < bytes.count, bytes[offset] == 0x30 else { throw NSError(domain: "DER", code: 0) }
        offset += 1
        _ = try readLen()
        let mod = try readInteger()
        let exp = try readInteger()
        return (mod, exp)
    }
}
