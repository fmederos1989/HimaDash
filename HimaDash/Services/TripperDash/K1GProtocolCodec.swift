import Foundation
import Security

/// Clean-room implementation of the community-documented K1G/UDP TLV control protocol
/// used by the Royal Enfield Himalayan 450 Tripper Dash (port 2002).
enum K1GMessageType: UInt8, Sendable {
    case handshakeInit = 0x01
    case handshakeAck = 0x02
    case keepAlive = 0x03
    case projectionStart = 0x10
    case projectionStop = 0x11
    case routeCardUpdate = 0x20
    case radarBanner = 0x21
    case joystickEvent = 0x30
}

enum K1GTLVTag: UInt16, Sendable {
    case sessionKey = 0x0001
    case protocolVersion = 0x0002
    case resolutionWidth = 0x0010
    case resolutionHeight = 0x0011
    case targetFPS = 0x0012
    case maneuverCode = 0x0020
    case distanceMeters = 0x0021
    case remainingSeconds = 0x0022
    case streetNameUTF8 = 0x0023
    case speedLimitKmh = 0x0024
    case radarKindCode = 0x0030
    case radarDistanceMeters = 0x0031
    case isOverspeed = 0x0032
    case joystickCode = 0x0040
    case timestampMillis = 0x0050
}

struct K1GTLVField: Equatable, Sendable {
    let type: UInt16
    let value: Data

    init(type: K1GTLVTag, value: Data) {
        self.type = type.rawValue
        self.value = value
    }

    init(type: UInt16, value: Data) {
        self.type = type
        self.value = value
    }
}

struct K1GPacket: Equatable, Sendable {
    let messageType: K1GMessageType
    let sequence: UInt16
    let fields: [K1GTLVField]
}

enum K1GProtocolCodec {
    /// Magic header: "K1G\x01"
    static let magic: [UInt8] = [0x4B, 0x31, 0x47, 0x01]

    static func encodePacket(type: K1GMessageType, sequence: UInt16, fields: [K1GTLVField]) -> Data {
        var payload = Data()
        for field in fields {
            appendUInt16BE(field.type, to: &payload)
            appendUInt16BE(UInt16(min(Int(UInt16.max), field.value.count)), to: &payload)
            payload.append(field.value.prefix(Int(UInt16.max)))
        }

        var packet = Data()
        packet.reserveCapacity(9 + payload.count)
        packet.append(contentsOf: magic)
        packet.append(type.rawValue)
        appendUInt16BE(sequence, to: &packet)
        appendUInt16BE(UInt16(min(Int(UInt16.max), payload.count)), to: &packet)
        packet.append(payload)
        return packet
    }

    static func decodePacket(_ data: Data) -> K1GPacket? {
        let bytes = [UInt8](data)
        guard bytes.count >= 9 else { return nil }
        guard bytes[0] == magic[0], bytes[1] == magic[1], bytes[2] == magic[2], bytes[3] == magic[3] else {
            return nil
        }
        guard let msgType = K1GMessageType(rawValue: bytes[4]) else { return nil }
        let seq = readUInt16BE(bytes, at: 5)
        let payloadLen = Int(readUInt16BE(bytes, at: 7))
        guard bytes.count >= 9 + payloadLen else { return nil }

        var fields: [K1GTLVField] = []
        var offset = 9
        let end = 9 + payloadLen
        while offset + 4 <= end {
            let t = readUInt16BE(bytes, at: offset)
            let len = Int(readUInt16BE(bytes, at: offset + 2))
            offset += 4
            guard offset + len <= end else { return nil }
            let val = Data(bytes[offset..<(offset + len)])
            fields.append(K1GTLVField(type: t, value: val))
            offset += len
        }
        return K1GPacket(messageType: msgType, sequence: seq, fields: fields)
    }

    // MARK: - Packet Builders

    static func buildHandshakeInit(sequence: UInt16, sessionKey: Data, rsaPublicKeyPEM: String?) -> (packet: Data, usedRSA: Bool) {
        var keyPayload = sessionKey
        var usedRSA = false
        if let pem = rsaPublicKeyPEM, !pem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let encrypted = encryptSessionKey(sessionKey, withPEMPublicKey: pem) {
            keyPayload = encrypted
            usedRSA = true
        }
        let pkt = encodePacket(type: .handshakeInit, sequence: sequence, fields: [
            K1GTLVField(type: .protocolVersion, value: Data([0x01, 0x00])),
            K1GTLVField(type: .sessionKey, value: keyPayload)
        ])
        return (pkt, usedRSA)
    }

    static func buildProjectionStart(sequence: UInt16, width: Int, height: Int, fps: Int) -> Data {
        var w = Data(); appendUInt16BE(UInt16(width), to: &w)
        var h = Data(); appendUInt16BE(UInt16(height), to: &h)
        let f = Data([UInt8(max(1, min(30, fps)))])
        return encodePacket(type: .projectionStart, sequence: sequence, fields: [
            K1GTLVField(type: .resolutionWidth, value: w),
            K1GTLVField(type: .resolutionHeight, value: h),
            K1GTLVField(type: .targetFPS, value: f)
        ])
    }

    static func buildProjectionStop(sequence: UInt16) -> Data {
        encodePacket(type: .projectionStop, sequence: sequence, fields: [])
    }

    static func buildKeepAlive(sequence: UInt16) -> Data {
        let millis = UInt64(Date().timeIntervalSince1970 * 1000.0)
        var ts = Data()
        appendUInt64BE(millis, to: &ts)
        return encodePacket(type: .keepAlive, sequence: sequence, fields: [
            K1GTLVField(type: .timestampMillis, value: ts)
        ])
    }

    static func buildRouteCardUpdate(
        sequence: UInt16,
        maneuver: ManeuverType,
        distanceMeters: Double,
        remainingSeconds: TimeInterval,
        streetName: String,
        speedLimitKmh: Int?
    ) -> Data {
        var distData = Data()
        appendUInt32BE(UInt32(max(0, min(9_999_999, distanceMeters))), to: &distData)
        var etaData = Data()
        appendUInt32BE(UInt32(max(0, min(999_999, remainingSeconds))), to: &etaData)
        let nameData = Data(streetName.prefix(64).utf8)

        var fields: [K1GTLVField] = [
            K1GTLVField(type: .maneuverCode, value: Data([maneuver.k1gCode])),
            K1GTLVField(type: .distanceMeters, value: distData),
            K1GTLVField(type: .remainingSeconds, value: etaData),
            K1GTLVField(type: .streetNameUTF8, value: nameData)
        ]
        if let limit = speedLimitKmh {
            fields.append(K1GTLVField(type: .speedLimitKmh, value: Data([UInt8(max(0, min(255, limit)))])))
        }
        return encodePacket(type: .routeCardUpdate, sequence: sequence, fields: fields)
    }

    static func buildRadarBanner(sequence: UInt16, alert: ActiveRadarAlert) -> Data {
        var distData = Data()
        appendUInt32BE(UInt32(max(0, min(99_999, alert.distanceMeters))), to: &distData)
        let kindByte: UInt8 = alert.kind == .policeControl ? 0x02 : (alert.kind == .hazard ? 0x03 : 0x01)
        var fields: [K1GTLVField] = [
            K1GTLVField(type: .radarKindCode, value: Data([kindByte])),
            K1GTLVField(type: .radarDistanceMeters, value: distData),
            K1GTLVField(type: .isOverspeed, value: Data([alert.isOverspeeding ? 1 : 0]))
        ]
        if let limit = alert.speedLimitKmh {
            fields.append(K1GTLVField(type: .speedLimitKmh, value: Data([UInt8(max(0, min(255, limit)))])))
        }
        return encodePacket(type: .radarBanner, sequence: sequence, fields: fields)
    }

    /// Parses incoming handlebar joystick event from either a framed K1G TLV packet or a single raw byte fallback.
    static func parseJoystickEvent(from data: Data) -> DashJoystickEvent? {
        if let packet = decodePacket(data), packet.messageType == .joystickEvent,
           let field = packet.fields.first(where: { $0.type == K1GTLVTag.joystickCode.rawValue }),
           let code = field.value.first {
            return mapJoystickByte(code)
        }
        // Raw single/short byte fallback
        if data.count == 1, let code = data.first {
            return mapJoystickByte(code)
        }
        return nil
    }

    static func mapJoystickByte(_ byte: UInt8) -> DashJoystickEvent? {
        switch byte {
        case 0x01: return .up
        case 0x02: return .down
        case 0x03: return .left
        case 0x04: return .right
        case 0x05: return .click
        case 0x06: return .longRight
        default: return nil
        }
    }

    // MARK: - Optional RSA Session-Key Encryption

    static func generateRandomSessionKey(length: Int = 16) -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return Data(bytes)
    }

    static func encryptSessionKey(_ key: Data, withPEMPublicKey pem: String) -> Data? {
        let stripped = pem
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined()
        guard let derData = Data(base64Encoded: stripped) else { return nil }

        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        guard let secKey = SecKeyCreateWithData(derData as CFData, attrs as CFDictionary, nil) else {
            return nil
        }
        let algorithm: SecKeyAlgorithm = .rsaEncryptionPKCS1
        guard SecKeyIsAlgorithmSupported(secKey, .encrypt, algorithm) else { return nil }
        return SecKeyCreateEncryptedData(secKey, algorithm, key as CFData, nil) as Data?
    }

    static func hexPreview(_ data: Data, maxBytes: Int = 24) -> String {
        data.prefix(maxBytes).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // MARK: - Big-Endian Helpers

    private static func appendUInt16BE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendUInt64BE(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> shift) & 0xFF))
        }
    }

    private static func readUInt16BE(_ bytes: [UInt8], at index: Int) -> UInt16 {
        (UInt16(bytes[index]) << 8) | UInt16(bytes[index + 1])
    }
}
