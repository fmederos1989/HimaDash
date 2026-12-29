import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

/// Hardware-accelerated H.264 Baseline encoder using Apple VideoToolbox for ultra-low power & latency.
final class H264HardwareEncoder {
    typealias EncodedCallback = (_ nalUnits: [Data], _ isKeyframe: Bool, _ sps: Data?, _ pps: Data?) -> Void

    private var session: VTCompressionSession?
    private let width: Int32
    private let height: Int32
    private let fps: Int
    private let bitrateKbps: Int
    private let onEncoded: EncodedCallback
    private var frameCounter: Int64 = 0

    init(width: Int, height: Int, fps: Int, bitrateKbps: Int, onEncoded: @escaping EncodedCallback) {
        self.width = Int32(max(160, width))
        self.height = Int32(max(160, height))
        self.fps = max(1, min(30, fps))
        self.bitrateKbps = max(200, min(4000, bitrateKbps))
        self.onEncoded = onEncoded
    }

    deinit {
        stop()
    }

    @discardableResult
    func start() -> Bool {
        stop()
        var newSession: VTCompressionSession?
        let refCon = Unmanaged.passUnretained(self).toOpaque()

        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ] as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: Self.outputCallback,
            refcon: refCon,
            compressionSessionOut: &newSession
        )

        guard status == noErr, let s = newSession else {
            return false
        }

        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 1))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps * 2))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrateKbps * 1000))
        let bytesPerSec = Int((Double(bitrateKbps) * 1000.0 / 8.0) * 1.4)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: [bytesPerSec, 1] as CFArray)

        let prep = VTCompressionSessionPrepareToEncodeFrames(s)
        guard prep == noErr else {
            VTCompressionSessionInvalidate(s)
            return false
        }

        session = s
        frameCounter = 0
        return true
    }

    func encode(pixelBuffer: CVPixelBuffer, forceKeyframe: Bool = false) {
        guard let session else { return }
        let pts = CMTime(value: frameCounter, timescale: CMTimeScale(fps))
        frameCounter += 1

        var frameProps: [CFString: Any]?
        if forceKeyframe || frameCounter == 1 {
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue as Any]
        }

        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: frameProps as CFDictionary?,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )

        // Automatically recover VideoToolbox session after iOS lock/unlock transitions
        if status == kVTInvalidSessionErr || status == kVTVideoEncoderMalfunctionErr {
            if start(), let recovered = self.session {
                let retryProps: [CFString: Any] = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue as Any]
                VTCompressionSessionEncodeFrame(
                    recovered,
                    imageBuffer: pixelBuffer,
                    presentationTimeStamp: CMTime(value: 0, timescale: CMTimeScale(fps)),
                    duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                    frameProperties: retryProps as CFDictionary,
                    sourceFrameRefcon: nil,
                    infoFlagsOut: nil
                )
            }
        }
    }

    func stop() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
            self.session = nil
        }
    }

    private static let outputCallback: VTCompressionOutputCallback = { refCon, _, status, _, sampleBuffer in
        guard status == noErr,
              let refCon,
              let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        let encoder = Unmanaged<H264HardwareEncoder>.fromOpaque(refCon).takeUnretainedValue()
        encoder.handleEncodedSample(sampleBuffer)
    }

    private func handleEncodedSample(_ sampleBuffer: CMSampleBuffer) {
        var isKeyframe = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyframe = !notSync
        }

        var spsData: Data?
        var ppsData: Data?
        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            spsData = extractParameterSet(from: formatDesc, index: 0)
            ppsData = extractParameterSet(from: formatDesc, index: 1)
        }

        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var lengthAtOffset: Int = 0
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, let ptr = dataPointer else { return }

        var nals: [Data] = []
        var offset = 0
        let avccHeaderLen = 4
        while offset + avccHeaderLen <= totalLength {
            var bigEndianLen: UInt32 = 0
            memcpy(&bigEndianLen, ptr.advanced(by: offset), avccHeaderLen)
            let nalLen = Int(CFSwapInt32BigToHost(bigEndianLen))
            offset += avccHeaderLen
            guard nalLen > 0, offset + nalLen <= totalLength else { break }

            let nalBytes = Data(bytes: ptr.advanced(by: offset), count: nalLen)
            nals.append(nalBytes)
            offset += nalLen
        }

        if !nals.isEmpty {
            onEncoded(nals, isKeyframe, spsData, ppsData)
        }
    }

    private func extractParameterSet(from formatDesc: CMFormatDescription, index: Int) -> Data? {
        var ptr: UnsafePointer<UInt8>?
        var size: Int = 0
        var count: Int = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: index,
            parameterSetPointerOut: &ptr,
            parameterSetSizeOut: &size,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: nil
        )
        guard status == noErr, let ptr, size > 0 else { return nil }
        return Data(bytes: ptr, count: size)
    }
}
