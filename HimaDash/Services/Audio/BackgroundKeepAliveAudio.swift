import Foundation
import AVFoundation

/// Keeps the iOS process alive in the background while projecting H.264/RTP to the
/// Himalayan 450 Tripper Dash with the iPhone screen locked.
/// Runs a zero-amplitude silent PCM loop strictly while projection or active nav is running.
@MainActor
final class BackgroundKeepAliveAudio: ObservableObject {
    @Published private(set) var isRunning: Bool = false

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var silentBuffer: AVAudioPCMBuffer?

    func start() {
        guard !isRunning else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers, .duckOthers]
            )
            try session.setActive(true, options: [])
        } catch {
            return
        }

        let newEngine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        newEngine.attach(node)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100) else {
            return
        }
        buffer.frameLength = 44100
        if let channelData = buffer.floatChannelData {
            memset(channelData[0], 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
        }

        newEngine.connect(node, to: newEngine.mainMixerNode, format: format)
        newEngine.mainMixerNode.outputVolume = 0.0

        do {
            try newEngine.start()
            node.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            node.play()
            engine = newEngine
            playerNode = node
            silentBuffer = buffer
            isRunning = true
        } catch {
            newEngine.stop()
        }
    }

    func stop() {
        guard isRunning else { return }
        playerNode?.stop()
        engine?.stop()
        playerNode = nil
        engine = nil
        silentBuffer = nil
        isRunning = false
    }
}
