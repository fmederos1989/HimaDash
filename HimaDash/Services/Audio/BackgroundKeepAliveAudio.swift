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
    /// True while the caller wants the keep-alive running, even if iOS temporarily stopped
    /// the engine (phone call, Siri, route change). Used to auto-restart.
    private var wantsRunning = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            Task { @MainActor in
                guard let self else { return }
                if type == .ended { self.restartIfNeeded() } else { self.markEngineStopped() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.markEngineStopped()
                self?.restartIfNeeded()
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restartIfNeeded() }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restartIfNeeded() }
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Tears down the dead engine without clearing `wantsRunning`.
    private func markEngineStopped() {
        playerNode?.stop()
        engine?.stop()
        playerNode = nil
        engine = nil
        silentBuffer = nil
        isRunning = false
    }

    /// Restarts the silent loop if it should be running but iOS stopped the engine.
    private func restartIfNeeded() {
        guard wantsRunning else { return }
        if let engine, engine.isRunning, playerNode?.isPlaying == true { return }
        markEngineStopped()
        startEngine()
    }

    func start() {
        wantsRunning = true
        if isRunning, engine?.isRunning == true { return }
        markEngineStopped()
        startEngine()
    }

    private func startEngine() {

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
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
        wantsRunning = false
        markEngineStopped()
    }
}
