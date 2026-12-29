import Foundation
import AVFoundation
import AudioToolbox
import UIKit

enum VoiceStyle: String, CaseIterable, Identifiable {
    case sultry
    case natural
    case sport

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sultry: return "Femenina Sensual / Cálida"
        case .natural: return "Femenina Natural"
        case .sport: return "Directa / Deportiva"
        }
    }

    var rateMultiplier: Float {
        switch self {
        case .sultry: return 0.90
        case .natural: return 0.96
        case .sport: return 1.04
        }
    }

    var pitchMultiplier: Float {
        switch self {
        case .sultry: return 0.92
        case .natural: return 0.98
        case .sport: return 1.02
        }
    }
}

@MainActor
final class VoiceAlertService: ObservableObject {
    private static let styleStorageKey = "himadash.voice.style"
    private static let identifierStorageKey = "himadash.voice.identifier"

    private static let excludedMaleNames: Set<String> = [
        "diego", "jorge", "juan", "carlos", "eddy", "reed", "rocko",
        "grandpa", "sandy", "marcos", "alvaro", "álvaro", "mateo",
        "tomas", "tomás", "pablo"
    ]

    private static let preferredFemaleNames: [String] = [
        "paulina", "sofia", "sofía", "valentina", "isabela", "elena",
        "camila", "lucia", "lucía", "jimena", "monica", "mónica",
        "marisol", "soledad", "angelica", "angélica", "francisca"
    ]

    private static let preferredLocales: [String] = [
        "es-UY", "es-AR", "es-MX", "es-419", "es-CO", "es-CL", "es-ES"
    ]

    @Published var isVoiceEnabled: Bool = true
    @Published var isChimeEnabled: Bool = true
    @Published var isHapticsEnabled: Bool = true
    @Published var voiceStyle: VoiceStyle {
        didSet { UserDefaults.standard.set(voiceStyle.rawValue, forKey: Self.styleStorageKey) }
    }
    @Published var selectedVoiceIdentifier: String {
        didSet { UserDefaults.standard.set(selectedVoiceIdentifier, forKey: Self.identifierStorageKey) }
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var lastSpokenAt: Date = .distantPast
    private var lastSpokenMessage: String = ""

    init() {
        let savedStyleRaw = UserDefaults.standard.string(forKey: Self.styleStorageKey) ?? ""
        self.voiceStyle = VoiceStyle(rawValue: savedStyleRaw) ?? .sultry
        self.selectedVoiceIdentifier = UserDefaults.standard.string(forKey: Self.identifierStorageKey) ?? ""
    }

    func availableFemaleSpanishVoices() -> [AVSpeechSynthesisVoice] {
        let spanish = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("es") }
        let nonMale = spanish.filter { voice in
            let lower = voice.name.lowercased()
            return !Self.excludedMaleNames.contains(where: { lower.contains($0) })
        }
        let femalePreferred = nonMale.filter { $0.gender == .female }
        let pool = femalePreferred.isEmpty ? (nonMale.isEmpty ? spanish : nonMale) : femalePreferred

        return pool.sorted { a, b in
            let qa = Self.qualityRank(a.quality)
            let qb = Self.qualityRank(b.quality)
            if qa != qb { return qa > qb }

            let na = Self.nameRank(a.name)
            let nb = Self.nameRank(b.name)
            if na != nb { return na < nb }

            let la = Self.localeRank(a.language)
            let lb = Self.localeRank(b.language)
            if la != lb { return la < lb }

            return a.name < b.name
        }
    }

    func voiceDisplayName(_ voice: AVSpeechSynthesisVoice) -> String {
        let badge: String
        switch voice.quality {
        case .premium: badge = " ★ HD"
        case .enhanced: badge = " ★ HD"
        default: badge = ""
        }
        return "\(voice.name) (\(voice.language))\(badge)"
    }

    private static func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }

    private static func nameRank(_ name: String) -> Int {
        let lower = name.lowercased()
        if let idx = preferredFemaleNames.firstIndex(where: { lower.contains($0) }) {
            return idx
        }
        return preferredFemaleNames.count + 1
    }

    private static func localeRank(_ language: String) -> Int {
        if let idx = preferredLocales.firstIndex(of: language) {
            return idx
        }
        return preferredLocales.count + 1
    }

    private func resolveActiveVoice() -> AVSpeechSynthesisVoice? {
        if !selectedVoiceIdentifier.isEmpty,
           let chosen = AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier) {
            return chosen
        }
        return availableFemaleSpanishVoices().first ?? Self.fallbackSpanishVoice()
    }

    private static func fallbackSpanishVoice() -> AVSpeechSynthesisVoice? {
        for tag in preferredLocales {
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
        utterance.voice = resolveActiveVoice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * voiceStyle.rateMultiplier
        utterance.pitchMultiplier = voiceStyle.pitchMultiplier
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

        switch voiceStyle {
        case .sultry:
            if alert.isOverspeeding {
                speak("Bajá un poquito, mi amor... hay \(alert.kind.spokenLabel) a \(distText)\(limitClause)", force: true)
            } else if alert.severity == .imminent {
                speak("Despacito... \(alert.kind.spokenLabel) en \(distText)\(limitClause)", force: false, minCooldown: 6.0)
            } else {
                speak("Ojo, lindo... \(alert.kind.spokenLabel) a \(distText)\(limitClause)", force: false, minCooldown: 8.0)
            }
        case .natural:
            if alert.isOverspeeding {
                speak("Bajá la velocidad, \(alert.kind.spokenLabel) a \(distText)\(limitClause)", force: true)
            } else if alert.severity == .imminent {
                speak("\(alert.kind.spokenLabel) en \(distText)\(limitClause)", force: false, minCooldown: 6.0)
            } else {
                speak("Precaución, \(alert.kind.spokenLabel) a \(distText)\(limitClause)", force: false, minCooldown: 8.0)
            }
        case .sport:
            if alert.isOverspeeding {
                speak("¡Exceso! \(alert.kind.spokenLabel) a \(distText)\(limitClause)", force: true)
            } else if alert.severity == .imminent {
                speak("\(alert.kind.spokenLabel), \(distText)\(limitClause)", force: false, minCooldown: 6.0)
            } else {
                speak("Atención, \(alert.kind.spokenLabel), \(distText)\(limitClause)", force: false, minCooldown: 8.0)
            }
        }
    }

    func testAlert() {
        playRadarChime(urgent: false)
        switch voiceStyle {
        case .sultry:
            speak("Hola... soy tu copiloto en la Himalayan. Ojo, radar fijo a 500 metros... bajá a 60 y disfrutá el viaje.", force: true)
        case .natural:
            speak("Hola, soy tu copiloto. Radar fijo a 500 metros. Máxima 60.", force: true)
        case .sport:
            speak("Atención, radar fijo a 500 metros. Máxima 60.", force: true)
        }
    }
}
