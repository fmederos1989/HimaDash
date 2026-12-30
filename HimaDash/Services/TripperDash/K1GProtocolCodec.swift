import Foundation
import Security

/// Wire-format K1G TLV entry: `(type:1)(sub:1)(len:2BE)(value)`.
struct K1GTLV: Equatable, Sendable {
    let type: UInt8
    let sub: UInt8
    let value: Data

    init(type: UInt8, sub: UInt8, value: Data = Data()) {
        self.type = type
        self.sub = sub
        self.value = value
    }
}

/// Result of feeding an incoming `07 xx` TLV into `K1GAuthState`.
enum K1GAuthAction: Equatable, Sendable {
    case none
    case sendKey(Data)
    case confirmed
    case rejected(retryCount: Int, shouldRetry: Bool)
}

/// Thread-safe RSA-1024 + AES-256 authentication state machine for the Royal Enfield Tripper Dash.
///
/// The dash replies to the initial burst with modulus (`07 00`) and exponent (`07 03`), possibly
/// across separate UDP packets. Once both halves are received, the phone generates a 32-byte AES
/// session key, encrypts `ssid_utf8 || aes_key_32B` with RSA-PKCS1v1.5, and sends `08 00` (`0x0095` bytes).
final class K1GAuthState: @unchecked Sendable {
    private let lock = NSLock()
    let ssid: String

    private var modulus: Data?
    private var exponent: Data?
    private var keySent = false
    private var confirmed = false
    private var retries = 0
    private var storedSessionKey: Data?

    static let maxRetries = 5

    init(ssid: String) {
        self.ssid = ssid
    }

    var isConfirmed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return confirmed
    }

    var keySeen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return keySent || modulus != nil || exponent != nil
    }

    var retryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return retries
    }

    var sessionKey: Data? {
        lock.lock()
        defer { lock.unlock() }
        return storedSessionKey
    }

    func ingest(_ tlv: K1GTLV) -> K1GAuthAction {
        guard tlv.type == 0x07 else { return .none }
        lock.lock()
        defer { lock.unlock() }

        switch tlv.sub {
        case 0x00:
            if modulus == nil && !tlv.value.isEmpty {
                modulus = tlv.value
            }
            return tryBuildKeyLocked()
        case 0x03:
            if exponent == nil && !tlv.value.isEmpty {
                exponent = tlv.value
            }
            return tryBuildKeyLocked()
        case 0x01:
            if tlv.value.first == 0x01 {
                confirmed = true
                return .confirmed
            } else {
                modulus = nil
                exponent = nil
                keySent = false
                storedSessionKey = nil
                retries += 1
                return .rejected(retryCount: retries, shouldRetry: retries <= Self.maxRetries)
            }
        default:
            return .none
        }
    }

    private func tryBuildKeyLocked() -> K1GAuthAction {
        guard !keySent, let mod = modulus, let exp = exponent else {
            return .none
        }
        let aesKey = K1GProtocolCodec.generateRandomSessionKey(length: 32)
        guard let ciphertext = K1GProtocolCodec.encryptSessionKey(
            ssid: ssid,
            modulus: mod,
            exponent: exp,
            aesKey: aesKey
        ),
              let packet = K1GProtocolCodec.authSendKey(ciphertext: ciphertext) else {
            // Drop corrupt halves so the dash can re-offer a valid public key.
            modulus = nil
            exponent = nil
            return .none
        }
        storedSessionKey = aesKey
        keySent = true
        return .sendKey(packet)
    }
}

/// Implementation of the Royal Enfield Himalayan 450 Tripper Dash (Visteon K1G) UDP control protocol.
///
/// Outbound (app -> dash, UDP broadcast/unicast port 2000):
/// `[outer_len:2BE][seg_count:2BE][00 00 00 00][02 01 00 05]["K1G "][seq:1][TLVs...]`
///
/// Inbound (dash -> app, UDP port 2002):
/// `[outer_len:2BE][seg_count:2BE][ignored:4][TLVs...]`
enum K1GProtocolCodec {
    /// Magic marker: "K1G " (0x4B 0x31 0x47 0x20)
    static let magic: [UInt8] = [0x4B, 0x31, 0x47, 0x20]

    static let maneuverNone: UInt8 = 0xFF
    static let maneuverArrivalPin: UInt8 = 0x3C
    static let nextManeuverNone: UInt8 = 0xFF

    /// 12-byte fixed header between `seg_count` and the rolling sequence byte.
    static let fixedHeader: [UInt8] = [
        0x00, 0x00, 0x00, 0x00,
        0x02, 0x01, 0x00, 0x05,
        0x4B, 0x31, 0x47, 0x20
    ]

    private static let initialStatusTemplateHex =
        "0044000A00000000020100054B31472000" +
        "06080001FF060300015506040001A2060F0001AA0601000101" +
        "054C000113052D00020000051B0001190521000132054D000132"

    private static let heartbeatTemplateHex =
        "0049000B00000000020100054B31472000" +
        "06080001050610000139060300015506040001A2060F0001AA0601000101" +
        "054C000113052D00020000051B0001190521000132054D000132"

    private static let routeCardPrefixHex = "007E001000000000020100054B31472000"
    private static let routeCardSuffixHex =
        "050200013C" +
        "05030001FF" +
        "0506000130" +
        "0507000130" +
        "0508000430333033" +
        "0554000130" +
        "05090002004F" +
        "0546000110" +
        "050A000155" +
        "050C000104" +
        "050B0006303031303030" +
        "0555000120" +
        "06050001AA" +
        "060D0001AA"

    // MARK: - Core Framing

    static func buildPacket(tlvs: [K1GTLV], sequence: UInt8 = 0) -> Data {
        var packet = Data()
        packet.reserveCapacity(17 + tlvs.reduce(0) { $0 + 4 + $1.value.count })
        // outer_len placeholder
        packet.append(0x00)
        packet.append(0x00)
        // seg_count = 1 (fixed header segment) + N TLVs
        let segCount = UInt16(min(Int(UInt16.max), 1 + tlvs.count))
        appendUInt16BE(segCount, to: &packet)
        packet.append(contentsOf: fixedHeader)
        packet.append(sequence)

        for tlv in tlvs {
            let len = min(Int(UInt16.max), tlv.value.count)
            packet.append(tlv.type)
            packet.append(tlv.sub)
            appendUInt16BE(UInt16(len), to: &packet)
            packet.append(tlv.value.prefix(len))
        }

        writeUInt16BE(UInt16(min(Int(UInt16.max), packet.count)), into: &packet, at: 0)
        return packet
    }

    static func patchSequence(_ packet: Data, sequence: UInt8) -> Data {
        var bytes = [UInt8](packet)
        guard bytes.count >= 2 else { return packet }
        if let idx = findMagic(in: bytes), idx + 4 < bytes.count {
            bytes[idx + 4] = sequence
        }
        let total = UInt16(min(Int(UInt16.max), bytes.count))
        bytes[0] = UInt8((total >> 8) & 0xFF)
        bytes[1] = UInt8(total & 0xFF)
        return Data(bytes)
    }

    static func parseIncomingTLVs(_ data: Data) -> [K1GTLV] {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return [] }
        let segCount = Int(readUInt16BE(bytes, at: 2))
        var tlvs: [K1GTLV] = []
        var offset = 8
        var count = 0

        while count < segCount && offset + 4 <= bytes.count {
            let type = bytes[offset]
            let sub = bytes[offset + 1]
            let len = Int(readUInt16BE(bytes, at: offset + 2))
            offset += 4
            guard offset + len <= bytes.count else { break }
            let val = Data(bytes[offset..<(offset + len)])
            tlvs.append(K1GTLV(type: type, sub: sub, value: val))
            offset += len
            count += 1
        }
        return tlvs
    }

    // MARK: - Fixed Command Builders

    static func authRequest() -> Data {
        hexData("0016000200000000020100054B314720000804000101")
    }

    static func authSendKey(ciphertext: Data) -> Data? {
        guard ciphertext.count == 128 else { return nil }
        return buildPacket(tlvs: [K1GTLV(type: 0x08, sub: 0x00, value: ciphertext)])
    }

    static func hostnameAnnounce(_ hostname: String) -> Data {
        var nameBytes = latin1Bytes(hostname.isEmpty ? "HimaDash" : hostname, maxLength: 200)
        nameBytes.append(0x00)
        return buildPacket(tlvs: [K1GTLV(type: 0x06, sub: 0x0B, value: nameBytes)], sequence: 0x01)
    }

    static func timeSync(date: Date = Date()) -> Data {
        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let h = UInt8(clamping: comps.hour ?? 0)
        let m = UInt8(clamping: comps.minute ?? 0)
        let s = UInt8(clamping: comps.second ?? 0)
        return buildPacket(tlvs: [K1GTLV(type: 0x06, sub: 0x06, value: Data([h, m, s]))])
    }

    static func versionQuery() -> Data {
        buildPacket(tlvs: [K1GTLV(type: 0x0A, sub: 0x02, value: Data([0xAA, 0x55, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))])
    }

    static func initialBurst(
        hostname: String,
        batteryPercent: Int,
        isCharging: Bool,
        gpsOn: Bool,
        date: Date = Date()
    ) -> [Data] {
        var status = [UInt8](hexData(initialStatusTemplateHex))
        patchTLVByte(&status, type: 0x06, sub: 0x03, value: gpsOn ? 0x55 : 0xAA, fromEnd: false)
        let clampedBat = max(0, min(100, batteryPercent))
        patchTLVByte(&status, type: 0x06, sub: 0x04, value: UInt8(clampedBat + 100), fromEnd: false)
        patchTLVByte(&status, type: 0x06, sub: 0x0F, value: isCharging ? 0x55 : 0xAA, fromEnd: false)

        return [
            authRequest(),
            hostnameAnnounce(hostname),
            timeSync(date: date),
            buildPacket(tlvs: [K1GTLV(type: 0x05, sub: 0x57, value: Data([0x55]))]),
            projectionStop(),
            projectionOff(),
            buildPacket(tlvs: [K1GTLV(type: 0x05, sub: 0x17, value: Data([0xAA]))]),
            versionQuery(),
            Data(status)
        ]
    }

    static func navContext() -> Data {
        hexData("0016000200000000020100054B31472000052E00011E")
    }

    static func emptyLists() -> Data {
        hexData("002A000600000000020100054B31472000052F0001000530000100053100010005320001000533000100")
    }

    static func projectionFrame() -> Data {
        hexData("0016000200000000020100054B314720000556000155")
    }

    static func projectionOn() -> Data {
        hexData("0016000200000000020100054B314720000605000155")
    }

    static func projectionStop() -> Data {
        hexData("0016000200000000020100054B3147200005560001AA")
    }

    static func projectionOff() -> Data {
        hexData("0016000200000000020100054B3147200006050001AA")
    }

    static func navPlaceholder() -> Data {
        buildPacket(tlvs: [K1GTLV(type: 0x06, sub: 0x0A, value: Data([0x00, 0x00]))])
    }

    static func navStart() -> Data {
        hexData("0016000200000000020100054B31472000068000010B")
    }

    static func zoomIcons() -> Data {
        buildPacket(tlvs: [K1GTLV(type: 0x06, sub: 0x0C, value: Data([0x30]))])
    }

    static func frameDecodedIdrAck() -> Data {
        hexData("0016000200000000020100054B314720000611000155")
    }

    static func frameDecodedPAck() -> Data {
        hexData("0016000200000000020100054B314720000612000155")
    }

    static func buttonAck(code: UInt8) -> Data {
        buildPacket(tlvs: [K1GTLV(type: 0x06, sub: 0x80, value: Data([code]))])
    }

    static func exitSequence() -> [Data] {
        let sessionBoundary = buildPacket(tlvs: [K1GTLV(type: 0x05, sub: 0x17, value: Data([0xAA]))])
        return [
            projectionStop(),
            projectionOff(),
            buttonAck(code: 0x12),
            projectionOff(),
            projectionOff(),
            sessionBoundary,
            sessionBoundary
        ]
    }

    // MARK: - Dynamic Route, Nav & Status Builders

    static func buildRouteCard(
        title: String,
        projectionOn: Bool,
        maneuverCode: UInt8 = 0x3C,
        nextManeuverCode: UInt8 = K1GProtocolCodec.nextManeuverNone,
        distanceToTurnMeters: Double = 0,
        totalDistanceMeters: Double = 0,
        remainingSeconds: TimeInterval = 0,
        now: Date = Date()
    ) -> Data {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var titleBytes = latin1Bytes(cleanTitle.isEmpty ? "HimaDash" : cleanTitle, maxLength: 19)
        titleBytes.append(0x00)

        var packet = [UInt8](hexData(routeCardPrefixHex))
        packet.append(0x05)
        packet.append(0x01)
        let tLen = UInt16(titleBytes.count)
        packet.append(UInt8((tLen >> 8) & 0xFF))
        packet.append(UInt8(tLen & 0xFF))
        packet.append(contentsOf: titleBytes)
        packet.append(contentsOf: hexData(routeCardSuffixHex))

        let primary = encodeDistance(meters: distanceToTurnMeters)
        let total = encodeDistance(meters: totalDistanceMeters)

        // Patch suffix fields searching from the end so title bytes can never collide with TLV tags.
        patchTLVByte(&packet, type: 0x05, sub: 0x02, value: maneuverCode, fromEnd: true)
        patchTLVByte(&packet, type: 0x05, sub: 0x03, value: nextManeuverCode, fromEnd: true)
        patchTLVByte(&packet, type: 0x05, sub: 0x06, value: primary.unit, fromEnd: true)
        patchTLVUInt16BE(&packet, type: 0x05, sub: 0x09, value: total.value, fromEnd: true)
        patchTLVByte(&packet, type: 0x05, sub: 0x46, value: total.unit, fromEnd: true)
        patchTLVByte(&packet, type: 0x05, sub: 0x0A, value: 0x55, fromEnd: true) // decimal point '.'
        patchTLVByte(&packet, type: 0x05, sub: 0x0C, value: proximityLevel(meters: distanceToTurnMeters), fromEnd: true)
        patchTLVByte(&packet, type: 0x06, sub: 0x05, value: projectionOn ? 0x55 : 0xAA, fromEnd: true)
        patchTLVByte(&packet, type: 0x06, sub: 0x0D, value: 0xAA, fromEnd: true)

        let etaDate = remainingSeconds > 0 ? now.addingTimeInterval(remainingSeconds) : now
        let etaComps = Calendar.current.dateComponents([.hour, .minute], from: etaDate)
        let etaASCII = String(format: "%02d%02d", etaComps.hour ?? 0, etaComps.minute ?? 0)
        patchTLVBytes(&packet, type: 0x05, sub: 0x08, expectedLen: 4, value: [UInt8](etaASCII.utf8), fromEnd: true)

        let remSec = max(0, Int(remainingSeconds.rounded()))
        let days = min(99, remSec / 86_400)
        let hours = (remSec % 86_400) / 3_600
        let mins = (remSec % 3_600) / 60
        let remASCII = String(format: "%02d%02d%02d", hours, mins, days)
        let remUnit: UInt8 = days > 0 ? 0x30 : (hours > 0 ? 0x10 : 0x20)
        patchTLVBytes(&packet, type: 0x05, sub: 0x0B, expectedLen: 6, value: [UInt8](remASCII.utf8), fromEnd: true)
        patchTLVByte(&packet, type: 0x05, sub: 0x55, value: remUnit, fromEnd: true)

        let outer = UInt16(min(Int(UInt16.max), packet.count))
        packet[0] = UInt8((outer >> 8) & 0xFF)
        packet[1] = UInt8(outer & 0xFF)
        return Data(packet)
    }

    static func buildActiveNavPacket(
        maneuverCode: UInt8,
        nextManeuverCode: UInt8 = K1GProtocolCodec.nextManeuverNone,
        distanceToTurnMeters: Double,
        totalDistanceMeters: Double,
        roadName: String = "",
        projectionOn: Bool = true
    ) -> Data {
        var tlvs: [K1GTLV] = []
        let cleanRoad = roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanRoad.isEmpty {
            var street = latin1Bytes(cleanRoad, maxLength: 19)
            street.append(0x00)
            tlvs.append(K1GTLV(type: 0x05, sub: 0x01, value: street))
        }

        let primary = encodeDistance(meters: distanceToTurnMeters)
        var primaryBytes = Data()
        appendUInt16BE(primary.value, to: &primaryBytes)

        tlvs.append(K1GTLV(type: 0x05, sub: 0x02, value: Data([maneuverCode])))
        tlvs.append(K1GTLV(type: 0x05, sub: 0x03, value: Data([nextManeuverCode])))
        tlvs.append(K1GTLV(type: 0x05, sub: 0x04, value: primaryBytes))
        tlvs.append(K1GTLV(type: 0x05, sub: 0x06, value: Data([primary.unit])))

        if totalDistanceMeters > 0 {
            let total = encodeDistance(meters: totalDistanceMeters)
            var totalBytes = Data()
            appendUInt16BE(total.value, to: &totalBytes)
            tlvs.append(K1GTLV(type: 0x05, sub: 0x09, value: totalBytes))
            tlvs.append(K1GTLV(type: 0x05, sub: 0x46, value: Data([total.unit])))
        }

        tlvs.append(K1GTLV(type: 0x05, sub: 0x0A, value: Data([0x55])))
        tlvs.append(K1GTLV(type: 0x05, sub: 0x0C, value: Data([proximityLevel(meters: distanceToTurnMeters)])))
        tlvs.append(K1GTLV(type: 0x06, sub: 0x05, value: Data([projectionOn ? 0x55 : 0xAA])))
        tlvs.append(K1GTLV(type: 0x06, sub: 0x0D, value: Data([0xAA])))
        return buildPacket(tlvs: tlvs)
    }

    static func buildStatusHeartbeat(
        temperatureC: Int?,
        batteryPercent: Int,
        isCharging: Bool,
        gpsOn: Bool,
        headingDegrees: Double
    ) -> Data {
        var bytes = [UInt8](hexData(heartbeatTemplateHex))
        // 06 08 is the weather icon (0x05 = sun/active, 0xFF = no data)
        patchTLVByte(&bytes, type: 0x06, sub: 0x08, value: temperatureC != nil ? 0x05 : 0xFF, fromEnd: false)
        // 06 10 is ambient temperature encoded as (celsius + 40)
        let tempEncoded = max(0, min(255, (temperatureC ?? 20) + 40))
        patchTLVByte(&bytes, type: 0x06, sub: 0x10, value: UInt8(tempEncoded), fromEnd: false)
        patchTLVByte(&bytes, type: 0x06, sub: 0x03, value: gpsOn ? 0x55 : 0xAA, fromEnd: false)
        let clampedBat = max(0, min(100, batteryPercent))
        patchTLVByte(&bytes, type: 0x06, sub: 0x04, value: UInt8(clampedBat + 100), fromEnd: false)
        patchTLVByte(&bytes, type: 0x06, sub: 0x0F, value: isCharging ? 0x55 : 0xAA, fromEnd: false)
        let normalizedHeading = ((Int(headingDegrees.rounded()) % 360) + 360) % 360
        patchTLVUInt16BE(&bytes, type: 0x05, sub: 0x2D, value: UInt16(normalizedHeading), fromEnd: false)
        return Data(bytes)
    }

    // MARK: - Dynamic RSA-1024 Handshake Helpers

    static func generateRandomSessionKey(length: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return Data(bytes)
    }

    /// Builds PKCS#1 ASN.1 DER `RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }`.
    static func buildRSAPublicKeyDER(modulus: Data, exponent: Data) -> Data {
        let modTLV = encodeDERInteger(modulus)
        let expTLV = encodeDERInteger(exponent)
        var body = Data()
        body.reserveCapacity(modTLV.count + expTLV.count)
        body.append(modTLV)
        body.append(expTLV)

        var seq = Data([0x30])
        seq.append(encodeDERLength(body.count))
        seq.append(body)
        return seq
    }

    static func encryptSessionKey(ssid: String, modulus: Data, exponent: Data, aesKey: Data) -> Data? {
        guard !modulus.isEmpty, !exponent.isEmpty, !aesKey.isEmpty else { return nil }
        let der = buildRSAPublicKeyDER(modulus: modulus, exponent: exponent)
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        guard let secKey = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil) else {
            return nil
        }
        let algorithm: SecKeyAlgorithm = .rsaEncryptionPKCS1
        guard SecKeyIsAlgorithmSupported(secKey, .encrypt, algorithm) else {
            return nil
        }
        var payload = Data(ssid.utf8)
        payload.append(aesKey)
        return SecKeyCreateEncryptedData(secKey, algorithm, payload as CFData, nil) as Data?
    }

    private static func encodeDERInteger(_ raw: Data) -> Data {
        var bytes = Array(raw)
        while bytes.count > 1 && bytes[0] == 0x00 {
            bytes.removeFirst()
        }
        if bytes.isEmpty {
            bytes = [0x00]
        } else if (bytes[0] & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        var out = Data([0x02])
        out.append(encodeDERLength(bytes.count))
        out.append(contentsOf: bytes)
        return out
    }

    private static func encodeDERLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var temp = length
        var lenBytes: [UInt8] = []
        while temp > 0 {
            lenBytes.insert(UInt8(temp & 0xFF), at: 0)
            temp >>= 8
        }
        var out = Data([0x80 | UInt8(lenBytes.count)])
        out.append(contentsOf: lenBytes)
        return out
    }

    // MARK: - Buttons & Formatting Helpers

    static func mapDashButtonByte(_ byte: UInt8) -> DashJoystickEvent? {
        switch byte {
        case 0x14: return .left
        case 0x13: return .right
        case 0x15: return .down
        case 0x12: return .up
        case 0x18: return .click
        default: return nil
        }
    }

    static func isZoomButtonCode(_ byte: UInt8) -> Bool {
        byte == 0x13 || byte == 0x14 || byte == 0x15
    }

    static func proximityLevel(meters: Double) -> UInt8 {
        if meters <= 20 { return 4 }
        if meters <= 40 { return 3 }
        if meters <= 60 { return 2 }
        if meters <= 80 { return 1 }
        if meters <= 100 { return 0 }
        if meters <= 500 { return 6 }
        return 5
    }

    static func latin1Bytes(_ text: String, maxLength: Int) -> Data {
        let normalized = text.precomposedStringWithCanonicalMapping
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(maxLength, normalized.count))
        for scalar in normalized.unicodeScalars {
            if bytes.count >= maxLength { break }
            let mapped: UInt8
            switch scalar.value {
            case 0x20...0x7E, 0xA0...0xFF:
                mapped = UInt8(scalar.value)
            case 0x2018, 0x2019, 0x201A, 0x2032:
                mapped = UInt8(ascii: "'")
            case 0x201C, 0x201D, 0x201E, 0x2033:
                mapped = UInt8(ascii: "\"")
            case 0x2010...0x2015, 0x2212:
                mapped = UInt8(ascii: "-")
            case 0x09, 0x0A, 0x0D:
                mapped = UInt8(ascii: " ")
            default:
                mapped = UInt8(ascii: "?")
            }
            bytes.append(mapped)
        }
        return Data(bytes)
    }

    static func hexData(_ hex: String) -> Data {
        let clean = hex.filter { !$0.isWhitespace }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2, limitedBy: clean.endIndex) ?? clean.endIndex
            if next == clean.endIndex && clean.distance(from: idx, to: next) < 2 { break }
            if let b = UInt8(clean[idx..<next], radix: 16) {
                bytes.append(b)
            }
            idx = next
        }
        return Data(bytes)
    }

    static func hexPreview(_ data: Data, maxBytes: Int = 24) -> String {
        data.prefix(maxBytes).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // MARK: - Private Helpers

    private static func encodeDistance(meters: Double) -> (value: UInt16, unit: UInt8) {
        let clamped = max(0, meters)
        if clamped >= 1000 {
            let tenthsKm = min(65_535, Int((clamped / 100.0).rounded()))
            return (UInt16(tenthsKm), 0x10) // tenths of km
        } else {
            let m = min(65_535, Int(clamped.rounded()))
            return (UInt16(m), 0x30) // plain meters
        }
    }

    private static func findMagic(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= magic.count else { return nil }
        for i in 0...(bytes.count - magic.count) {
            if bytes[i] == magic[0],
               bytes[i + 1] == magic[1],
               bytes[i + 2] == magic[2],
               bytes[i + 3] == magic[3] {
                return i
            }
        }
        return nil
    }

    private static func findTLVMarker(in bytes: [UInt8], marker: [UInt8], fromEnd: Bool) -> Int? {
        guard bytes.count >= marker.count else { return nil }
        let range = 0...(bytes.count - marker.count)
        let indices: AnySequence<Int> = fromEnd ? AnySequence(range.reversed()) : AnySequence(range)
        for i in indices {
            if bytes[i] == marker[0],
               bytes[i + 1] == marker[1],
               bytes[i + 2] == marker[2],
               bytes[i + 3] == marker[3] {
                return i
            }
        }
        return nil
    }

    private static func patchTLVByte(_ bytes: inout [UInt8], type: UInt8, sub: UInt8, value: UInt8, fromEnd: Bool) {
        let marker: [UInt8] = [type, sub, 0x00, 0x01]
        if let idx = findTLVMarker(in: bytes, marker: marker, fromEnd: fromEnd), idx + 4 < bytes.count {
            bytes[idx + 4] = value
        }
    }

    private static func patchTLVUInt16BE(_ bytes: inout [UInt8], type: UInt8, sub: UInt8, value: UInt16, fromEnd: Bool) {
        let marker: [UInt8] = [type, sub, 0x00, 0x02]
        if let idx = findTLVMarker(in: bytes, marker: marker, fromEnd: fromEnd), idx + 5 < bytes.count {
            bytes[idx + 4] = UInt8((value >> 8) & 0xFF)
            bytes[idx + 5] = UInt8(value & 0xFF)
        }
    }

    private static func patchTLVBytes(
        _ bytes: inout [UInt8],
        type: UInt8,
        sub: UInt8,
        expectedLen: Int,
        value: [UInt8],
        fromEnd: Bool
    ) {
        let marker: [UInt8] = [type, sub, UInt8((expectedLen >> 8) & 0xFF), UInt8(expectedLen & 0xFF)]
        guard value.count == expectedLen,
              let idx = findTLVMarker(in: bytes, marker: marker, fromEnd: fromEnd),
              idx + 4 + expectedLen <= bytes.count else {
            return
        }
        for i in 0..<expectedLen {
            bytes[idx + 4 + i] = value[i]
        }
    }

    private static func appendUInt16BE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func writeUInt16BE(_ value: UInt16, into data: inout Data, at offset: Int) {
        guard offset + 1 < data.count else { return }
        data[offset] = UInt8((value >> 8) & 0xFF)
        data[offset + 1] = UInt8(value & 0xFF)
    }

    private static func readUInt16BE(_ bytes: [UInt8], at index: Int) -> UInt16 {
        (UInt16(bytes[index]) << 8) | UInt16(bytes[index + 1])
    }
}
