import Foundation
import AVFoundation
import AudioToolbox
import UIKit

@MainActor
final class VoiceAlertService: ObservableObject {
    @Published var isVoiceEnabled: Bool = true
    @Published var isChimeEnabled: Bool = true
    @Published var isHapticsEnabled: Bool = true

    private let synthesizer = AVSpeechSynthesizer()
    private var lastSpokenAt: Date = .distantPast
    private var lastSpokenMessage: String = ""
    private var preferredVoice: AVSpeechSynthesisVoice?

    init() {
        preferredVoice = Self.selectSpanishVoice()
    }

    private static func selectSpanishVoice() -> AVSpeechSynthesisVoice? {
        for tag in ["es-UY", "es-AR", "es-419", "es-MX", "es-ES"] {
            if let voice = AVSpeechSynthesisVoice(language: tag) {
                return voice
            }
        }
        return AVSpeechSynthesisVoice.speechVoices().first(where: { $0.language.hasPrefix("es") })
    }

    private func activateAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playback,
            mode: .voicePrompt,
            options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
        )
        try? session.setActive(true, options: [])
    }

    func playRadarChime(urgent: Bool) {
        if isHapticsEnabled {
            let gen = UINotificationFeedbackGenerator()
            gen.notificationOccurred(urgent ? .error : .warning)
        }
        guard isChimeEnabled else { return }
        // 1057 = Tink subtle high chime, 1005 = urgent double alert tone
        AudioServicesPlaySystemSound(urgent ? 1005 : 1057)
    }

    func speak(_ text: String, force: Bool = false, minCooldown: TimeInterval = 4.0) {
        guard isVoiceEnabled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let now = Date()
        if !force {
            if trimmed == lastSpokenMessage && now.timeIntervalSince(lastSpokenAt) < max(12.0, minCooldown) {
                return
            }
            if now.timeIntervalSince(lastSpokenAt) < minCooldown && synthesizer.isSpeaking {
                return
            }
        }

        lastSpokenAt = now
        lastSpokenMessage = trimmed

        activateAudioSessionIfNeeded()
        if force && synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = preferredVoice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        synthesizer.speak(utterance)
    }

    func announceRadarAlert(_ alert: ActiveRadarAlert) {
        let urgent = alert.severity == .overspeed || alert.severity == .imminent
        playRadarChime(urgent: urgent)

        let distText = GeoMath.formatDistance(alert.distanceMeters)
            .replacingOccurrences(of: " m", with: " metros")
            .replacingOccurrences(of: " km", with: " kilómetros")

        let limitClause: String
        if let limit = alert.speedLimitKmh {
            limitClause = ". Máxima \(limit)"
        } else {
            limitClause = ""
        }

        if alert.isOverspeeding {
            speak("Atención, exceso de velocidad. \(alert.kind.spokenLabel) a \(distText)\(limitClause)", force: true)
        } else if alert.severity == .imminent {
            speak("\(alert.kind.spokenLabel) en \(distText)\(limitClause)", force: false, minCooldown: 6.0)
        } else {
            speak("Precaución, \(alert.kind.spokenLabel) a \(distText)\(limitClause)", force: false, minCooldown: 8.0)
        }
    }

    func testAlert() {
        playRadarChime(urgent: false)
        speak("Atención, radar fijo a 500 metros. Máxima 80.", force: true)
    }
}
