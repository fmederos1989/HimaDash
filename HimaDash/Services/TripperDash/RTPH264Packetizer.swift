import Foundation

/// RFC 6184 H.264 RTP Packetizer (Payload Type 96, 90 kHz clock).
/// Supports Single NAL Unit packets and FU-A fragmentation, automatically prepending SPS/PPS before IDR keyframes.
final class RTPH264Packetizer {
    let payloadType: UInt8
    let ssrc: UInt32
    let maxPayloadSize: Int

    private(set) var sequenceNumber: UInt16
    private(set) var rtpTimestamp: UInt32 = 0

    init(
        payloadType: UInt8 = 96,
        ssrc: UInt32 = UInt32.random(in: 1...UInt32.max),
        initialSequence: UInt16 = UInt16.random(in: 0...UInt16.max),
        maxPayloadSize: Int = 1180
    ) {
        self.payloadType = payloadType
        self.ssrc = ssrc
        self.sequenceNumber = initialSequence
        self.maxPayloadSize = max(256, maxPayloadSize)
    }

    /// Packetizes a full access unit (array of raw H.264 NAL units WITHOUT start codes).
    func packetize(
        nalUnits: [Data],
        isKeyframe: Bool,
        sps: Data?,
        pps: Data?,
        timestampIncrement90kHz: UInt32
    ) -> [Data] {
        var streamNALs: [Data] = []
        if isKeyframe {
            if let sps, !sps.isEmpty { streamNALs.append(sps) }
            if let pps, !pps.isEmpty { streamNALs.append(pps) }
        }
        streamNALs.append(contentsOf: nalUnits.filter { !$0.isEmpty })
        guard !streamNALs.isEmpty else { return [] }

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
        let nri = nalHeader & 0x60
        let nalType = nalHeader & 0x1F
        let fuIndicator = nri | 28 // FU-A type = 28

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
