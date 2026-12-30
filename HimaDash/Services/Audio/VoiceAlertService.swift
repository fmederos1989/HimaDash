import Foundation
import AVFoundation
import AudioToolbox
import UIKit

enum VoiceStyle: String, CaseIterable, Identifiable {
    case natural
    case sultry
    case sport

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .natural: return "Natural / Fluida"
        case .sultry: return "Cálida / Suave"
        case .sport: return "Directa / Rápida"
        }
    }

    var speechRate: Float {
        switch self {
        case .natural: return 0.52
        case .sultry: return 0.50
        case .sport: return 0.55
        }
    }

    var pitchMultiplier: Float {
        switch self {
        case .natural: return 1.00
        case .sultry: return 0.98
        case .sport: return 1.00
        }
    }
}

@MainActor
final class VoiceAlertService: ObservableObject {
    private static let styleStorageKey = "himadash.voice.style"
    private static let identifierStorageKey = "himadash.voice.identifier"
    private static let naturalMigrationKey = "himadash.voice.style.migratedNatural.v1"
    private static let voiceEnabledKey = "himadash.voice.enabled"
    private static let chimeEnabledKey = "himadash.voice.chime"
    private static let hapticsEnabledKey = "himadash.voice.haptics"

    private static let excludedRoboticNames: [String] = [
        "zarvox", "trinoids", "whisper", "wobble", "bells", "boing",
        "bubbles", "cellos", "jester", "organ", "superstar", "good news",
        "bad news", "bahh", "albert", "flo", "grandma", "shelley",
        "kathy", "eddy", "reed", "rocko", "sandy", "grandpa",
        "junior", "ralph", "fred", "bruce", "agnes", "vicki", "princess"
    ]

    private static let excludedMaleNames: Set<String> = [
        "diego", "jorge", "juan", "carlos", "marcos", "alvaro",
        "álvaro", "mateo", "tomas", "tomás", "pablo"
    ]

    private static let preferredFemaleNames: [String] = [
        "paulina", "sofia", "sofía", "isabela", "valentina", "elena",
        "camila", "lucia", "lucía", "jimena", "monica", "mónica",
        "marisol", "soledad", "angelica", "angélica", "francisca", "siri"
    ]

    private static let preferredLocales: [String] = [
        "es-AR", "es-UY", "es-MX", "es-419", "es-US", "es-CO", "es-CL", "es-ES"
    ]

    @Published var isVoiceEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isVoiceEnabled, forKey: Self.voiceEnabledKey) }
    }
    @Published var isChimeEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isChimeEnabled, forKey: Self.chimeEnabledKey) }
    }
    @Published var isHapticsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isHapticsEnabled, forKey: Self.hapticsEnabledKey) }
    }
    @Published var voiceStyle: VoiceStyle {
        didSet { UserDefaults.standard.set(voiceStyle.rawValue, forKey: Self.styleStorageKey) }
    }
    @Published var selectedVoiceIdentifier: String {
        didSet { UserDefaults.standard.set(selectedVoiceIdentifier, forKey: Self.identifierStorageKey) }
    }

    var shouldKeepAudioSessionActive: (() -> Bool)?

    private let synthesizer = AVSpeechSynthesizer()
    private let speechDelegate = SpeechFinishDelegate()
    private var lastSpokenAt: Date = .distantPast
    private var lastSpokenMessage: String = ""
    /// `speechVoices()` is expensive (it enumerates every installed asset); cache it and
    /// invalidate only when iOS reports that the voice set changed.
    private var cachedFemaleVoices: [AVSpeechSynthesisVoice]?
    private var voicesObserver: NSObjectProtocol?

    init() {
        if UserDefaults.standard.object(forKey: Self.voiceEnabledKey) != nil {
            self.isVoiceEnabled = UserDefaults.standard.bool(forKey: Self.voiceEnabledKey)
        }
        if UserDefaults.standard.object(forKey: Self.chimeEnabledKey) != nil {
            self.isChimeEnabled = UserDefaults.standard.bool(forKey: Self.chimeEnabledKey)
        }
        if UserDefaults.standard.object(forKey: Self.hapticsEnabledKey) != nil {
            self.isHapticsEnabled = UserDefaults.standard.bool(forKey: Self.hapticsEnabledKey)
        }
        if !UserDefaults.standard.bool(forKey: Self.naturalMigrationKey) {
            UserDefaults.standard.set(VoiceStyle.natural.rawValue, forKey: Self.styleStorageKey)
            UserDefaults.standard.set(true, forKey: Self.naturalMigrationKey)
            self.voiceStyle = .natural
        } else {
            let savedStyleRaw = UserDefaults.standard.string(forKey: Self.styleStorageKey) ?? ""
            self.voiceStyle = VoiceStyle(rawValue: savedStyleRaw) ?? .natural
        }
        self.selectedVoiceIdentifier = UserDefaults.standard.string(forKey: Self.identifierStorageKey) ?? ""

        synthesizer.delegate = speechDelegate
        speechDelegate.onFinish = { [weak self] in
            Task { @MainActor in self?.restoreAudioSessionAfterSpeech() }
        }
        voicesObserver = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.cachedFemaleVoices = nil }
        }
    }

    deinit {
        if let voicesObserver {
            NotificationCenter.default.removeObserver(voicesObserver)
        }
    }

    var activeVoiceLabel: String {
        guard let voice = resolveActiveVoice() else { return "Sin voz española" }
        return voiceDisplayName(voice)
    }

    var isUsingCompactVoice: Bool {
        guard let voice = resolveActiveVoice() else { return true }
        return Self.qualityRank(for: voice) <= 1
    }

    func availableFemaleSpanishVoices() -> [AVSpeechSynthesisVoice] {
        if let cached = cachedFemaleVoices { return cached }
        let sorted = Self.computeFemaleSpanishVoices()
        cachedFemaleVoices = sorted
        return sorted
    }

    private static func computeFemaleSpanishVoices() -> [AVSpeechSynthesisVoice] {
        let spanish = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("es") }
        let nonRobotic = spanish.filter { !Self.isRoboticVoice($0) }
        let basePool = nonRobotic.isEmpty ? spanish : nonRobotic

        let nonMale = basePool.filter { voice in
            let lower = voice.name.lowercased()
            return !Self.excludedMaleNames.contains(where: { lower.contains($0) })
        }
        let pool = nonMale.isEmpty ? basePool : nonMale

        return pool.sorted { a, b in
            let qa = Self.qualityRank(for: a)
            let qb = Self.qualityRank(for: b)
            if qa != qb { return qa > qb }

            let fa = (a.gender == .female) ? 0 : 1
            let fb = (b.gender == .female) ? 0 : 1
            if fa != fb { return fa < fb }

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
        switch Self.qualityRank(for: voice) {
        case 4: badge = " ★ Premium"
        case 3: badge = " ★ Mejorada"
        case 2: badge = " ★ Siri"
        default: badge = ""
        }
        return "\(voice.name) (\(voice.language))\(badge)"
    }

    private static func isRoboticVoice(_ voice: AVSpeechSynthesisVoice) -> Bool {
        let idLower = voice.identifier.lowercased()
        if idLower.contains("eloquence") || idLower.contains("speech.synthesis.voice.") {
            return true
        }
        let nameLower = voice.name.lowercased()
        return excludedRoboticNames.contains(where: { nameLower.contains($0) })
    }

    private static func qualityRank(for voice: AVSpeechSynthesisVoice) -> Int {
        switch voice.quality {
        case .premium: return 4
        case .enhanced: return 3
        default:
            if voice.identifier.lowercased().contains("siri") {
                return 2
            }
            return 1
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
           let chosen = AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier),
           !Self.isRoboticVoice(chosen) {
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
            options: [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers]
        )
        try? session.setActive(true, options: [])
    }

    /// After the last utterance finishes, drop `.duckOthers` so the rider's music returns to
    /// full volume. If the Tripper background keep-alive is active, keep the session active
    /// under `.playback` + `.mixWithOthers`; otherwise deactivate with `.notifyOthersOnDeactivation`.
    private func restoreAudioSessionAfterSpeech() {
        guard !synthesizer.isSpeaking else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        if shouldKeepAudioSessionActive?() == true {
            try? session.setActive(true, options: [])
        } else {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        }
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

    nonisolated static func normalizeTextForSpeech(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "...", with: ", ")
            .replacingOccurrences(of: "…", with: ", ")
            .replacingOccurrences(of: "Av. ", with: "Avenida ", options: .caseInsensitive)
            .replacingOccurrences(of: "Bv. ", with: "Bulevar ", options: .caseInsensitive)
            .replacingOccurrences(of: "Blvr. ", with: "Bulevar ", options: .caseInsensitive)
            .replacingOccurrences(of: "Gral. ", with: "General ", options: .caseInsensitive)
            .replacingOccurrences(of: "Dr. ", with: "Doctor ", options: .caseInsensitive)
            .replacingOccurrences(of: "km/h", with: "kilómetros por hora", options: .caseInsensitive)

        // Convert decimal dots before "kilómetros" (e.g. "1.5 kilómetros" -> "1 coma 5 kilómetros")
        if let regex = try? NSRegularExpression(pattern: #"(\d+)\.(\d+)\s+kilómetros"#) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1 coma $2 kilómetros")
        }

        // Collapse duplicate whitespace
        let collapsed = result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed
    }

    nonisolated static func formatSpokenDistance(_ meters: Double) -> String {
        guard meters.isFinite, meters >= 0 else { return "" }
        if meters < 60 {
            return "50 metros"
        }
        if meters < 100 {
            let rounded = Int((meters / 10.0).rounded() * 10.0)
            return "\(rounded) metros"
        }
        if meters < 950 {
            let rounded = Int((meters / 50.0).rounded() * 50.0)
            return "\(rounded) metros"
        }
        let kmTenths = (meters / 100.0).rounded() / 10.0
        if abs(kmTenths - 1.0) < 0.01 {
            return "1 kilómetro"
        }
        if abs(kmTenths - kmTenths.rounded()) < 0.01 {
            return "\(Int(kmTenths.rounded())) kilómetros"
        }
        let formatted = String(format: "%.1f", kmTenths).replacingOccurrences(of: ".", with: " coma ")
        return "\(formatted) kilómetros"
    }

    /// Returns `true` when the utterance was actually queued (callers can use this to avoid
    /// marking an alert as "announced" when it was dropped by the cooldown).
    @discardableResult
    func speak(_ text: String, force: Bool = false, minCooldown: TimeInterval = 4.0) -> Bool {
        guard isVoiceEnabled else { return false }
        let trimmed = Self.normalizeTextForSpeech(text)
        guard !trimmed.isEmpty else { return false }

        let now = Date()
        if !force {
            if trimmed == lastSpokenMessage && now.timeIntervalSince(lastSpokenAt) < max(12.0, minCooldown) {
                return false
            }
            if now.timeIntervalSince(lastSpokenAt) < minCooldown && synthesizer.isSpeaking {
                return false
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
        utterance.rate = voiceStyle.speechRate
        utterance.pitchMultiplier = voiceStyle.pitchMultiplier
        utterance.preUtteranceDelay = 0.0
        utterance.postUtteranceDelay = 0.05
        utterance.prefersAssistiveTechnologySettings = false
        utterance.volume = 1.0
        synthesizer.speak(utterance)
        return true
    }

    @discardableResult
    func announceRadarAlert(_ alert: ActiveRadarAlert) -> Bool {
        let urgent = alert.kind.isEnforcedSpeedAlert && (alert.severity == .overspeed || alert.severity == .imminent)

        if !isVoiceEnabled {
            playRadarChime(urgent: urgent)
            return true
        }

        let distText = Self.formatSpokenDistance(alert.distanceMeters)
        let limitClause = alert.speedLimitKmh.map { ", máxima \($0)" } ?? ""

        let spoken: Bool
        switch voiceStyle {
        case .natural:
            if alert.isOverspeeding {
                spoken = speak("Bajá la velocidad, \(alert.kind.spokenLabel) a \(distText)\(limitClause).", force: true)
            } else if alert.severity == .imminent {
                spoken = speak("\(alert.kind.spokenLabel) en \(distText)\(limitClause).", force: false, minCooldown: 3.0)
            } else {
                spoken = speak("Precaución, \(alert.kind.spokenLabel) a \(distText)\(limitClause).", force: false, minCooldown: 4.0)
            }
        case .sultry:
            if alert.isOverspeeding {
                spoken = speak("Bajá un poco la velocidad, hay \(alert.kind.spokenLabel) a \(distText)\(limitClause).", force: true)
            } else if alert.severity == .imminent {
                spoken = speak("Atento, \(alert.kind.spokenLabel) en \(distText)\(limitClause).", force: false, minCooldown: 3.0)
            } else {
                spoken = speak("Ojo más adelante, \(alert.kind.spokenLabel) a \(distText)\(limitClause).", force: false, minCooldown: 4.0)
            }
        case .sport:
            if alert.isOverspeeding {
                spoken = speak("Exceso de velocidad, \(alert.kind.spokenLabel) a \(distText)\(limitClause).", force: true)
            } else if alert.severity == .imminent {
                spoken = speak("\(alert.kind.spokenLabel), \(distText)\(limitClause).", force: false, minCooldown: 3.0)
            } else {
                spoken = speak("Atención, \(alert.kind.spokenLabel) a \(distText)\(limitClause).", force: false, minCooldown: 4.0)
            }
        }

        if spoken {
            playRadarChime(urgent: urgent)
        }
        return spoken
    }

    func testAlert() {
        playRadarChime(urgent: false)
        switch voiceStyle {
        case .natural:
            speak("Hola, soy tu copiloto. Radar fijo a 500 metros, máxima 60.", force: true)
        case .sultry:
            speak("Hola, te aviso que tenés un radar fijo a 500 metros, bajá a 60.", force: true)
        case .sport:
            speak("Atención, radar fijo a 500 metros, máxima 60.", force: true)
        }
    }
}

/// Bridges AVSpeechSynthesizerDelegate (NSObject-based) to the @MainActor service.
private final class SpeechFinishDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish?()
    }
}
