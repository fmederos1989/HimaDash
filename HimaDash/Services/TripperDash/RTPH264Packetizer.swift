import Foundation

/// RFC 6184 H.264 RTP Packetizer (Payload Type 96, 90 kHz clock) tuned for the
/// Royal Enfield Himalayan 450 Tripper Dash embedded software decoder:
/// - Normalizes Baseline SPS header constraint/level bytes to `67 42 00 29...`
/// - Bundles `SPS + 00 00 00 01 + PPS + 00 00 00 01 + IDR` into ONE compound payload
/// - Drops SEI (6) and AUD (9) NALs and withholds IDR keyframes if SPS/PPS are missing
/// - Uses Single-NAL or FU-A (type 28) fragmentation ONLY (never STAP-A type 24)
final class RTPH264Packetizer {
    let payloadType: UInt8
    let ssrc: UInt32
    let maxPayloadSize: Int

    private(set) var sequenceNumber: UInt16
    private(set) var rtpTimestamp: UInt32 = 0
    private(set) var cachedSPS: Data?
    private(set) var cachedPPS: Data?

    private static let annexBStartCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

    init(
        payloadType: UInt8 = 96,
        ssrc: UInt32 = UInt32.random(in: 1...UInt32.max),
        initialSequence: UInt16 = UInt16.random(in: 0...UInt16.max),
        maxPayloadSize: Int = 1380
    ) {
        self.payloadType = payloadType
        self.ssrc = ssrc
        self.sequenceNumber = initialSequence
        self.maxPayloadSize = max(256, maxPayloadSize)
    }

    /// Rewrites Baseline SPS of level <= 4.1 to match the Tripper Dash whitelist (`67 42 00 29...`).
    /// Does not touch slice-header parsing and leaves Main/High profiles or higher levels intact.
    static func normalizeSPSForDash(_ sps: Data) -> Data {
        var bytes = [UInt8](sps)
        guard bytes.count >= 4,
              (bytes[0] & 0x1F) == 7,
              bytes[1] == 0x42,
              bytes[3] <= 0x29 else {
            return sps
        }
        bytes[2] = 0x00
        bytes[3] = 0x29
        return Data(bytes)
    }

    /// Bundles SPS, PPS, and IDR into a single Annex-B compound payload, matching the stock phone app's
    /// wire format expected by the Tripper Dash FU-A reassembler.
    static func bundleSPSPPSIDR(sps: Data, pps: Data, idr: Data) -> Data {
        var out = Data()
        out.reserveCapacity(sps.count + 4 + pps.count + 4 + idr.count)
        out.append(sps)
        out.append(contentsOf: annexBStartCode)
        out.append(pps)
        out.append(contentsOf: annexBStartCode)
        out.append(idr)
        return out
    }

    /// Packetizes a full access unit (array of raw H.264 NAL units WITHOUT start codes).
    func packetize(
        nalUnits: [Data],
        isKeyframe: Bool,
        sps: Data?,
        pps: Data?,
        timestampIncrement90kHz: UInt32
    ) -> [Data] {
        if let sps, !sps.isEmpty {
            cachedSPS = Self.normalizeSPSForDash(sps)
        }
        if let pps, !pps.isEmpty {
            cachedPPS = pps
        }

        var filteredNALs: [Data] = []
        var sawIDR = false
        for nal in nalUnits where !nal.isEmpty {
            let nalType = nal[nal.startIndex] & 0x1F
            switch nalType {
            case 6, 9:
                // Drop SEI and AUD
                continue
            case 7:
                cachedSPS = Self.normalizeSPSForDash(nal)
                continue
            case 8:
                cachedPPS = nal
                continue
            case 5:
                sawIDR = true
                filteredNALs.append(nal)
            default:
                filteredNALs.append(nal)
            }
        }

        guard !filteredNALs.isEmpty else { return [] }

        var streamNALs: [Data] = []
        if isKeyframe || sawIDR {
            guard let spsBytes = cachedSPS, let ppsBytes = cachedPPS else {
                // Withhold IDR until SPS/PPS parameter sets are available.
                return []
            }
            var bundled = false
            for nal in filteredNALs {
                let nalType = nal[nal.startIndex] & 0x1F
                if !bundled && nalType == 5 {
                    streamNALs.append(Self.bundleSPSPPSIDR(sps: spsBytes, pps: ppsBytes, idr: nal))
                    bundled = true
                } else {
                    streamNALs.append(nal)
                }
            }
            // Fallback if caller flagged isKeyframe without an explicit type-5 NAL header
            if !bundled, let first = streamNALs.first {
                streamNALs[0] = Self.bundleSPSPPSIDR(sps: spsBytes, pps: ppsBytes, idr: first)
            }
        } else {
            streamNALs = filteredNALs
        }

        var packets: [Data] = []
        let ts = rtpTimestamp

        for (nalIdx, nal) in streamNALs.enumerated() {
            let isLastNAL = (nalIdx == streamNALs.count - 1)
            if nal.count <= maxPayloadSize {
                packets.append(buildRTPPacket(marker: isLastNAL, timestamp: ts, payload: nal))
            } else {
                packets.append(contentsOf: fragmentFU_A(nal: nal, timestamp: ts, markLastPacket: isLastNAL))
            }
        }

        rtpTimestamp = rtpTimestamp &+ timestampIncrement90kHz
        return packets
    }

    private func fragmentFU_A(nal: Data, timestamp: UInt32, markLastPacket: Bool) -> [Data] {
        let bytes = [UInt8](nal)
        guard bytes.count >= 2 else { return [] }

        let nalHeader = bytes[0]
        let fNri = nalHeader & 0xE0
        let nalType = nalHeader & 0x1F
        let fuIndicator = fNri | 28 // FU-A type = 28

        let body = Array(bytes.dropFirst())
        let chunkCapacity = maxPayloadSize - 2
        var packets: [Data] = []
        var offset = 0

        while offset < body.count {
            let remaining = body.count - offset
            let len = min(chunkCapacity, remaining)
            let isStart = (offset == 0)
            let isEnd = (offset + len >= body.count)

            var fuHeader = nalType
            if isStart { fuHeader |= 0x80 }
            if isEnd { fuHeader |= 0x40 }

            var payload = Data()
            payload.reserveCapacity(2 + len)
            payload.append(fuIndicator)
            payload.append(fuHeader)
            payload.append(contentsOf: body[offset..<(offset + len)])

            packets.append(buildRTPPacket(marker: isEnd && markLastPacket, timestamp: timestamp, payload: payload))
            offset += len
        }

        return packets
    }

    private func buildRTPPacket(marker: Bool, timestamp: UInt32, payload: Data) -> Data {
        var packet = Data()
        packet.reserveCapacity(12 + payload.count)

        // Byte 0: V=2 (10), P=0, X=0, CC=0 -> 0x80
        packet.append(0x80)
        // Byte 1: M bit | PT (7 bits)
        packet.append((marker ? 0x80 : 0x00) | (payloadType & 0x7F))
        // Sequence number (BE)
        packet.append(UInt8((sequenceNumber >> 8) & 0xFF))
        packet.append(UInt8(sequenceNumber & 0xFF))
        sequenceNumber = sequenceNumber &+ 1
        // Timestamp (BE)
        packet.append(UInt8((timestamp >> 24) & 0xFF))
        packet.append(UInt8((timestamp >> 16) & 0xFF))
        packet.append(UInt8((timestamp >> 8) & 0xFF))
        packet.append(UInt8(timestamp & 0xFF))
        // SSRC (BE)
        packet.append(UInt8((ssrc >> 24) & 0xFF))
        packet.append(UInt8((ssrc >> 16) & 0xFF))
        packet.append(UInt8((ssrc >> 8) & 0xFF))
        packet.append(UInt8(ssrc & 0xFF))
        // Payload
        packet.append(payload)
        return packet
    }
}
