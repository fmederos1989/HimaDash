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

enum VoiceVolumeBoost: String, CaseIterable, Identifiable {
    case normal
    case loud
    case motoMax

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .normal: return "Normal"
        case .loud: return "Alto (+7 dB)"
        case .motoMax: return "Máximo Moto (+12 dB)"
        }
    }

    var linearGain: Float {
        switch self {
        case .normal: return 1.0
        case .loud: return 2.25
        case .motoMax: return 3.95
        }
    }
}

enum SpeechPriority: Int, Comparable {
    case low = 0
    case normal = 1
    case high = 2
    case urgent = 3

    static func < (lhs: SpeechPriority, rhs: SpeechPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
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
    private static let volumeBoostStorageKey = "himadash.voice.volumeBoost"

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
    @Published var volumeBoost: VoiceVolumeBoost {
        didSet { UserDefaults.standard.set(volumeBoost.rawValue, forKey: Self.volumeBoostStorageKey) }
    }

    var shouldKeepAudioSessionActive: (() -> Bool)?

    var systemMediaVolume: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    private let synthesizer = AVSpeechSynthesizer()
    private let speechDelegate = SpeechFinishDelegate()
    private var lastSpokenAt: Date = .distantPast
    private var lastSpokenMessage: String = ""
    private var cachedFemaleVoices: [AVSpeechSynthesisVoice]?
    private var voicesObserver: NSObjectProtocol?

    // Monotonic generation & priority guards to prevent canceled utterances from cutting off or restoring new speech
    private var speechGeneration: Int = 0
    private var activePriority: SpeechPriority = .low
    private var activeDirectUtteranceID: ObjectIdentifier?
    private var activeDirectGeneration: Int = 0

    // Boosted PCM playback pipeline (`AVSpeechSynthesizer.write` -> `AVAudioEngine` + soft-limiter)
    private var boostEngine: AVAudioEngine?
    private var boostPlayer: AVAudioPlayerNode?
    private var boostFormat: AVAudioFormat?
    private var isBoostSpeaking: Bool = false
    private var boostWritingDone: Bool = false
    private var boostReceivedAnyFrames: Bool = false
    private var boostActiveBuffers: Int = 0
    private var boostFallbackWorkItem: DispatchWorkItem?
    private var voicesUnsupportedByWrite: Set<String> = []

    // In-session chime engine (works even with iPhone silent switch ON and over Bluetooth intercoms)
    private var chimeEngine: AVAudioEngine?
    private var chimePlayer: AVAudioPlayerNode?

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

        let savedBoostRaw = UserDefaults.standard.string(forKey: Self.volumeBoostStorageKey) ?? ""
        self.volumeBoost = VoiceVolumeBoost(rawValue: savedBoostRaw) ?? .motoMax

        synthesizer.delegate = speechDelegate
        speechDelegate.onFinish = { [weak self] utterance in
            let id = ObjectIdentifier(utterance)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.activeDirectUtteranceID == id else { return }
                let gen = self.activeDirectGeneration
                self.activeDirectUtteranceID = nil
                self.restoreAudioSessionAfterSpeech(forGeneration: gen)
            }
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
        boostFallbackWorkItem?.cancel()
        boostPlayer?.stop()
        boostEngine?.stop()
        chimePlayer?.stop()
        chimeEngine?.stop()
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

    // MARK: - Audio Session

    private func activateAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playback,
            mode: .default,
            options: [.duckOthers]
        )
        try? session.setActive(true, options: [])
    }

    /// After the active utterance finishes, drop `.duckOthers` so background music returns to full volume.
    /// Guarded by `speechGeneration` so an older canceled utterance cannot tear down a newly started one.
    private func restoreAudioSessionAfterSpeech(forGeneration generation: Int) {
        guard generation == speechGeneration else { return }
        guard !synthesizer.isSpeaking, !isBoostSpeaking else { return }
        activePriority = .low
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        if shouldKeepAudioSessionActive?() == true {
            try? session.setActive(true, options: [])
        } else {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    // MARK: - DSP & Chime Helpers

    nonisolated static func applySoftLimitedGain(sample: Float, gain: Float) -> Float {
        guard sample.isFinite, gain.isFinite, gain > 0 else { return 0 }
        let amplified = sample * gain
        guard amplified.isFinite else { return sample >= 0 ? 0.98 : -0.98 }
        let knee: Float = 0.78
        let headroom: Float = 0.20 // ceiling = knee + headroom = 0.98
        let absVal = abs(amplified)
        if absVal <= knee {
            return amplified
        }
        let sign: Float = amplified >= 0 ? 1.0 : -1.0
        return sign * (knee + headroom * tanhf((absVal - knee) / headroom))
    }

    private static func makeChimeBuffer(urgent: Bool, sampleRate: Double = 22_050) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            return nil
        }

        struct ToneSegment {
            let frequencyHz: Double
            let durationSeconds: Double
            let amplitude: Float
        }

        let segments: [ToneSegment] = urgent
            ? [
                ToneSegment(frequencyHz: 1320, durationSeconds: 0.080, amplitude: 0.85),
                ToneSegment(frequencyHz: 0, durationSeconds: 0.045, amplitude: 0.0),
                ToneSegment(frequencyHz: 1320, durationSeconds: 0.080, amplitude: 0.85),
                ToneSegment(frequencyHz: 0, durationSeconds: 0.060, amplitude: 0.0)
            ]
            : [
                ToneSegment(frequencyHz: 880, durationSeconds: 0.085, amplitude: 0.65),
                ToneSegment(frequencyHz: 0, durationSeconds: 0.025, amplitude: 0.0),
                ToneSegment(frequencyHz: 1175, durationSeconds: 0.100, amplitude: 0.65),
                ToneSegment(frequencyHz: 0, durationSeconds: 0.055, amplitude: 0.0)
            ]

        let totalFrames = segments.reduce(0) { $0 + Int(($1.durationSeconds * sampleRate).rounded()) }
        guard totalFrames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let samples = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(totalFrames)

        let fadeFrames = max(1, Int((0.008 * sampleRate).rounded()))
        var writeIdx = 0
        for seg in segments {
            let count = Int((seg.durationSeconds * sampleRate).rounded())
            for i in 0..<count where writeIdx < totalFrames {
                if seg.frequencyHz <= 0 || seg.amplitude <= 0 {
                    samples[writeIdx] = 0
                } else {
                    var env: Float = 1.0
                    if i < fadeFrames {
                        env = Float(i) / Float(fadeFrames)
                    } else if i >= count - fadeFrames {
                        env = Float(count - 1 - i) / Float(fadeFrames)
                    }
                    let phase = 2.0 * Double.pi * seg.frequencyHz * Double(i) / sampleRate
                    samples[writeIdx] = Float(sin(phase)) * seg.amplitude * env
                }
                writeIdx += 1
            }
        }
        return buffer
    }

    private func triggerRadarHaptic(urgent: Bool) {
        if isHapticsEnabled {
            let gen = UINotificationFeedbackGenerator()
            gen.notificationOccurred(urgent ? .error : .warning)
        }
    }

    private func playStandaloneChime(urgent: Bool) {
        guard isChimeEnabled else { return }
        let sampleRate: Double = 22_050
        guard let buffer = Self.makeChimeBuffer(urgent: urgent, sampleRate: sampleRate) else {
            AudioServicesPlaySystemSound(urgent ? 1005 : 1057)
            return
        }

        if chimeEngine == nil {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            chimeEngine = engine
            chimePlayer = player
        }

        guard let engine = chimeEngine, let player = chimePlayer else {
            AudioServicesPlaySystemSound(urgent ? 1005 : 1057)
            return
        }

        activateAudioSessionIfNeeded()
        do {
            if !engine.isRunning {
                try engine.start()
            }
            if player.isPlaying {
                player.stop()
            }
            player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
            player.play()
        } catch {
            AudioServicesPlaySystemSound(urgent ? 1005 : 1057)
        }
    }

    func playRadarChime(urgent: Bool) {
        triggerRadarHaptic(urgent: urgent)
        playStandaloneChime(urgent: urgent)
    }

    // MARK: - Text Normalization & Duration Formatting

    nonisolated static func normalizeTextForSpeech(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "...", with: ", ")
            .replacingOccurrences(of: "…", with: ", ")
            .replacingOccurrences(of: "Nº", with: "número ")
            .replacingOccurrences(of: "N°", with: "número ")
            .replacingOccurrences(of: "km/h", with: "kilómetros por hora", options: .caseInsensitive)

        let abbrevRules: [(pattern: String, replacement: String)] = [
            (#"(?<!\p{L})Av\.\s+"#, "Avenida "),
            (#"(?<!\p{L})Bv\.\s+"#, "Bulevar "),
            (#"(?<!\p{L})Blvr\.\s+"#, "Bulevar "),
            (#"(?<!\p{L})Gral\.\s+"#, "General "),
            (#"(?<!\p{L})Dr\.\s+"#, "Doctor "),
            (#"(?<!\p{L})Rbla\.\s+"#, "Rambla "),
            (#"(?<!\p{L})Cno\.\s+"#, "Camino "),
            (#"(?<!\p{L})Pza\.\s+"#, "Plaza "),
            (#"(?<!\p{L})Pje\.\s+"#, "Pasaje "),
            (#"(?<!\p{L})Pte\.\s+"#, "Presidente "),
            (#"(?<!\p{L})Ing\.\s+"#, "Ingeniero "),
            (#"(?<!\p{L})Arq\.\s+"#, "Arquitecto "),
            (#"(?<!\p{L})Prof\.\s+"#, "Profesor "),
            (#"(?<!\p{L})Cnel\.\s+"#, "Coronel "),
            (#"(?<!\p{L})Tte\.\s+"#, "Teniente "),
            (#"(?<!\p{L})Brig\.\s+"#, "Brigadier "),
            (#"(?<!\p{L})Cap\.\s+"#, "Capitán "),
            (#"(?<!\p{L})Alm\.\s+"#, "Almirante "),
            (#"(?<!\p{L})Gdor\.\s+"#, "Gobernador "),
            (#"(?<!\p{L})Int\.\s+"#, "Intendente "),
            (#"(?<!\p{L})Sta\.\s+"#, "Santa "),
            (#"(?<!\p{L})Sto\.\s+"#, "Santo "),
            (#"(?<!\p{L})Sra\.\s+"#, "Señora "),
            (#"(?<!\p{L})Ntra\.\s+"#, "Nuestra "),
            (#"(?<!\p{L})Ruta\s+Nal\.\s+"#, "Ruta Nacional ")
        ]
        for rule in abbrevRules {
            result = applyRegex(result, pattern: rule.pattern, template: rule.replacement, caseInsensitive: true)
        }

        // Convert decimal dots before "kilómetros" (e.g. "1.5 kilómetros" -> "1 coma 5 kilómetros")
        result = applyRegex(result, pattern: #"(\d+)\.(\d+)\s+kilómetros"#, template: "$1 coma $2 kilómetros", caseInsensitive: false)

        // Expand standalone distance & duration units
        result = applyRegex(result, pattern: #"(\d+)\.(\d+)\s*km(?![\p{L}])"#, template: "$1 coma $2 kilómetros", caseInsensitive: true)
        result = applyRegex(result, pattern: #"(?<!\d)1\s*km(?![\p{L}])"#, template: "1 kilómetro", caseInsensitive: true)
        result = applyRegex(result, pattern: #"(\d+)\s*km(?![\p{L}])"#, template: "$1 kilómetros", caseInsensitive: true)
        result = applyRegex(result, pattern: #"(?<!\d)1\s*m(?![\p{L}])"#, template: "1 metro", caseInsensitive: false)
        result = applyRegex(result, pattern: #"(\d+)\s*m(?![\p{L}])"#, template: "$1 metros", caseInsensitive: false)

        result = expandHoursAndMinutes(result)
        result = applyRegex(result, pattern: #"(?<!\d)1\s*min(?![\p{L}])"#, template: "1 minuto", caseInsensitive: true)
        result = applyRegex(result, pattern: #"(\d+)\s*min(?![\p{L}])"#, template: "$1 minutos", caseInsensitive: true)

        // Convert formal Apple MapKit navigation verbs to natural Rioplatense Spanish (vos)
        let verbRules: [(pattern: String, replacement: String)] = [
            (#"(?<!\p{L})Haga un cambio de sentido(?![\p{L}])"#, "Hacé un giro en U"),
            (#"(?<!\p{L})haga un cambio de sentido(?![\p{L}])"#, "hacé un giro en U"),
            (#"(?<!\p{L})D[eé] la vuelta en U(?![\p{L}])"#, "Hacé un giro en U"),
            (#"(?<!\p{L})d[eé] la vuelta en U(?![\p{L}])"#, "hacé un giro en U"),
            (#"(?<!\p{L})Gire(?![\p{L}])"#, "Doblá"),
            (#"(?<!\p{L})gire(?![\p{L}])"#, "doblá"),
            (#"(?<!\p{L})Gira(?![\p{L}])"#, "Doblá"),
            (#"(?<!\p{L})gira(?![\p{L}])"#, "doblá"),
            (#"(?<!\p{L})Continúe(?![\p{L}])"#, "Seguí"),
            (#"(?<!\p{L})continúe(?![\p{L}])"#, "seguí"),
            (#"(?<!\p{L})Continúa(?![\p{L}])"#, "Seguí"),
            (#"(?<!\p{L})continúa(?![\p{L}])"#, "seguí"),
            (#"(?<!\p{L})Manténgase(?![\p{L}])"#, "Mantenete"),
            (#"(?<!\p{L})manténgase(?![\p{L}])"#, "mantenete"),
            (#"(?<!\p{L})Mantente(?![\p{L}])"#, "Mantenete"),
            (#"(?<!\p{L})mantente(?![\p{L}])"#, "mantenete"),
            (#"(?<!\p{L})Tome(?![\p{L}])"#, "Tomá"),
            (#"(?<!\p{L})tome(?![\p{L}])"#, "tomá"),
            (#"(?<!\p{L})Toma(?![\p{L}])"#, "Tomá"),
            (#"(?<!\p{L})toma(?![\p{L}])"#, "tomá"),
            (#"(?<!\p{L})Incorpórese(?![\p{L}])"#, "Incorporate"),
            (#"(?<!\p{L})incorpórese(?![\p{L}])"#, "incorporate"),
            (#"(?<!\p{L})Incorpórate(?![\p{L}])"#, "Incorporate"),
            (#"(?<!\p{L})incorpórate(?![\p{L}])"#, "incorporate"),
            (#"(?<!\p{L})Diríjase(?![\p{L}])"#, "Andá"),
            (#"(?<!\p{L})diríjase(?![\p{L}])"#, "andá"),
            (#"(?<!\p{L})Dirígete(?![\p{L}])"#, "Andá"),
            (#"(?<!\p{L})dirígete(?![\p{L}])"#, "andá"),
            (#"(?<!\p{L})Salga(?![\p{L}])"#, "Salí"),
            (#"(?<!\p{L})salga(?![\p{L}])"#, "salí"),
            (#"(?<!\p{L})Vaya(?![\p{L}])"#, "Seguí"),
            (#"(?<!\p{L})vaya(?![\p{L}])"#, "seguí")
        ]
        for rule in verbRules {
            result = applyRegex(result, pattern: rule.pattern, template: rule.replacement, caseInsensitive: false)
        }

        // Collapse duplicate whitespace
        let collapsed = result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed
    }

    private nonisolated static func applyRegex(
        _ input: String,
        pattern: String,
        template: String,
        caseInsensitive: Bool
    ) -> String {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }

    private nonisolated static func expandHoursAndMinutes(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)\s*h\s+(\d+)\s*min(?![\p{L}])"#, options: [.caseInsensitive]) else {
            return input
        }
        let nsInput = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard !matches.isEmpty else { return input }

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let hStr = nsInput.substring(with: match.range(at: 1))
            let mStr = nsInput.substring(with: match.range(at: 2))
            let h = Int(hStr) ?? 0
            let m = Int(mStr) ?? 0
            let hLabel = h == 1 ? "1 hora" : "\(h) horas"
            let replacement: String
            if m == 0 {
                replacement = hLabel
            } else if m == 1 {
                replacement = "\(hLabel) y 1 minuto"
            } else {
                replacement = "\(hLabel) y \(m) minutos"
            }
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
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

    nonisolated static func formatSpokenDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "1 minuto" }
        if seconds < 90 {
            return "1 minuto"
        }
        let totalMinutes = Int((seconds / 60.0).rounded())
        if totalMinutes < 60 {
            return totalMinutes == 1 ? "1 minuto" : "\(totalMinutes) minutos"
        }
        let hours = totalMinutes / 60
        let remMins = totalMinutes % 60
        let hLabel = hours == 1 ? "1 hora" : "\(hours) horas"
        if remMins == 0 {
            return hLabel
        }
        let mLabel = remMins == 1 ? "1 minuto" : "\(remMins) minutos"
        return "\(hLabel) y \(mLabel)"
    }

    // MARK: - Speech Output (Boosted PCM + Direct Fallback)

    /// Returns `true` when the utterance was actually queued (callers can use this to avoid
    /// marking an alert as "announced" when it was dropped by cooldown or priority).
    @discardableResult
    func speak(
        _ text: String,
        force: Bool = false,
        minCooldown: TimeInterval = 4.0,
        priority: SpeechPriority = .normal
    ) -> Bool {
        speakInternal(text, force: force, minCooldown: minCooldown, priority: priority, preChimeUrgent: nil)
    }

    @discardableResult
    private func speakInternal(
        _ text: String,
        force: Bool,
        minCooldown: TimeInterval,
        priority: SpeechPriority,
        preChimeUrgent: Bool?
    ) -> Bool {
        guard isVoiceEnabled else { return false }
        let trimmed = Self.normalizeTextForSpeech(text)
        guard !trimmed.isEmpty else { return false }

        let effectivePriority: SpeechPriority = force ? max(priority, .high) : priority
        let currentlySpeaking = synthesizer.isSpeaking || isBoostSpeaking

        // Never let turn prompts or lower-priority cues cut off an urgent overspeed alert
        if currentlySpeaking && activePriority == .urgent && effectivePriority < .urgent {
            return false
        }

        let now = Date()
        if !force {
            if trimmed == lastSpokenMessage && now.timeIntervalSince(lastSpokenAt) < max(12.0, minCooldown) {
                return false
            }
            if now.timeIntervalSince(lastSpokenAt) < minCooldown && currentlySpeaking {
                return false
            }
        }

        lastSpokenAt = now
        lastSpokenMessage = trimmed

        stopCurrentSpeech()
        speechGeneration += 1
        let gen = speechGeneration
        activePriority = effectivePriority

        activateAudioSessionIfNeeded()

        let voice = resolveActiveVoice()
        let gain = volumeBoost.linearGain
        let voiceID = voice?.identifier ?? ""
        let canTryBoost = gain > 1.01 && !voicesUnsupportedByWrite.contains(voiceID)

        if canTryBoost {
            if startBoostedSpeech(
                text: trimmed,
                voice: voice,
                gain: gain,
                generation: gen,
                preChimeUrgent: isChimeEnabled ? preChimeUrgent : nil
            ) {
                return true
            }
        }

        if let urgent = preChimeUrgent, isChimeEnabled {
            playStandaloneChime(urgent: urgent)
        }
        speakDirectly(
            text: trimmed,
            voice: voice,
            generation: gen,
            preUtteranceDelay: (preChimeUrgent != nil && isChimeEnabled) ? 0.18 : 0.0
        )
        return true
    }

    private func stopCurrentSpeech() {
        boostFallbackWorkItem?.cancel()
        boostFallbackWorkItem = nil
        activeDirectUtteranceID = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if isBoostSpeaking || boostPlayer?.isPlaying == true {
            boostPlayer?.stop()
        }
        isBoostSpeaking = false
        boostWritingDone = false
        boostReceivedAnyFrames = false
        boostActiveBuffers = 0
    }

    private func makeFreshUtterance(text: String, voice: AVSpeechSynthesisVoice?, preUtteranceDelay: TimeInterval = 0.0) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = voiceStyle.speechRate
        utterance.pitchMultiplier = voiceStyle.pitchMultiplier
        utterance.preUtteranceDelay = preUtteranceDelay
        utterance.postUtteranceDelay = 0.05
        utterance.prefersAssistiveTechnologySettings = false
        utterance.volume = 1.0
        return utterance
    }

    private func speakDirectly(
        text: String,
        voice: AVSpeechSynthesisVoice?,
        generation: Int,
        preUtteranceDelay: TimeInterval = 0.0
    ) {
        guard generation == speechGeneration else { return }
        let utterance = makeFreshUtterance(text: text, voice: voice, preUtteranceDelay: preUtteranceDelay)
        activeDirectUtteranceID = ObjectIdentifier(utterance)
        activeDirectGeneration = generation
        synthesizer.speak(utterance)
    }

    private func ensureBoostEngine(format: AVAudioFormat) -> Bool {
        if let engine = boostEngine, let player = boostPlayer {
            if boostFormat?.sampleRate != format.sampleRate || boostFormat?.channelCount != format.channelCount {
                player.stop()
                engine.stop()
                engine.disconnectNodeOutput(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                boostFormat = format
            }
        } else {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            boostEngine = engine
            boostPlayer = player
            boostFormat = format
        }

        guard let engine = boostEngine, let player = boostPlayer else { return false }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                return false
            }
        }
        if !player.isPlaying {
            player.play()
        }
        return true
    }

    private func startBoostedSpeech(
        text: String,
        voice: AVSpeechSynthesisVoice?,
        gain: Float,
        generation: Int,
        preChimeUrgent: Bool?
    ) -> Bool {
        let initialFormat = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)
        guard let initialFormat, ensureBoostEngine(format: initialFormat) else {
            return false
        }

        isBoostSpeaking = true
        boostWritingDone = false
        boostReceivedAnyFrames = false
        boostActiveBuffers = 0

        if let urgent = preChimeUrgent,
           let chimeBuf = Self.makeChimeBuffer(urgent: urgent, sampleRate: initialFormat.sampleRate) {
            enqueueBoostBuffer(chimeBuf, generation: generation)
        }

        let voiceID = voice?.identifier ?? ""
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard generation == self.speechGeneration, self.isBoostSpeaking, !self.boostReceivedAnyFrames else { return }
            if !voiceID.isEmpty {
                self.voicesUnsupportedByWrite.insert(voiceID)
            }
            self.boostWritingDone = false
            self.boostActiveBuffers = 0
            self.isBoostSpeaking = false
            self.boostPlayer?.stop()
            if self.synthesizer.isSpeaking {
                self.synthesizer.stopSpeaking(at: .immediate)
            }
            self.speakDirectly(text: text, voice: voice, generation: generation)
        }
        boostFallbackWorkItem = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: watchdog)

        let writeUtterance = makeFreshUtterance(text: text, voice: voice)
        synthesizer.write(writeUtterance) { [weak self] buffer in
            guard let pcmBuffer = buffer as? AVAudioPCMBuffer else { return }
            if pcmBuffer.frameLength == 0 {
                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == self.speechGeneration else { return }
                    self.boostFallbackWorkItem?.cancel()
                    self.boostFallbackWorkItem = nil
                    self.boostWritingDone = true
                    if !self.boostReceivedAnyFrames {
                        if !voiceID.isEmpty {
                            self.voicesUnsupportedByWrite.insert(voiceID)
                        }
                        self.isBoostSpeaking = false
                        self.boostActiveBuffers = 0
                        self.boostPlayer?.stop()
                        self.speakDirectly(text: text, voice: voice, generation: generation)
                    } else if self.boostActiveBuffers == 0 {
                        self.finishBoostPlayback(generation: generation)
                    }
                }
                return
            }

            guard let ownedBoosted = Self.convertAndBoostBuffer(pcmBuffer, gain: gain) else {
                return
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.speechGeneration else { return }
                self.boostFallbackWorkItem?.cancel()
                self.boostFallbackWorkItem = nil
                self.boostReceivedAnyFrames = true
                self.enqueueBoostBuffer(ownedBoosted, generation: generation)
            }
        }
        return true
    }

    private func enqueueBoostBuffer(_ buffer: AVAudioPCMBuffer, generation: Int) {
        guard generation == speechGeneration, isBoostSpeaking else { return }
        var bufferToSchedule = buffer
        if boostActiveBuffers > 0,
           let activeFmt = boostFormat,
           buffer.format.sampleRate != activeFmt.sampleRate || buffer.format.channelCount != activeFmt.channelCount {
            if let resampled = Self.resampleBuffer(buffer, to: activeFmt) {
                bufferToSchedule = resampled
            } else {
                return
            }
        }
        guard ensureBoostEngine(format: bufferToSchedule.format), let player = boostPlayer else { return }
        boostActiveBuffers += 1
        player.scheduleBuffer(bufferToSchedule, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.speechGeneration else { return }
                self.boostActiveBuffers = max(0, self.boostActiveBuffers - 1)
                if self.boostWritingDone && self.boostActiveBuffers == 0 {
                    self.finishBoostPlayback(generation: generation)
                }
            }
        }
    }

    private nonisolated static func resampleBuffer(_ source: AVAudioPCMBuffer, to targetFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard source.frameLength > 0,
              let converter = AVAudioConverter(from: source.format, to: targetFormat) else {
            return nil
        }
        let ratio = targetFormat.sampleRate / max(1.0, source.format.sampleRate)
        let outCapacity = max(1, AVAudioFrameCount((Double(source.frameLength) * ratio).rounded(.up)) + 32)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }
        var didSupply = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, status in
            if didSupply {
                status.pointee = .endOfStream
                return nil
            }
            didSupply = true
            status.pointee = .haveData
            return source
        }
        guard error == nil, outBuffer.frameLength > 0 else { return nil }
        return outBuffer
    }

    private func finishBoostPlayback(generation: Int) {
        guard generation == speechGeneration else { return }
        boostFallbackWorkItem?.cancel()
        boostFallbackWorkItem = nil
        isBoostSpeaking = false
        boostWritingDone = false
        boostActiveBuffers = 0
        boostPlayer?.stop()
        restoreAudioSessionAfterSpeech(forGeneration: generation)
    }

    private nonisolated static func convertAndBoostBuffer(_ source: AVAudioPCMBuffer, gain: Float) -> AVAudioPCMBuffer? {
        let frameCount = source.frameLength
        guard frameCount > 0 else { return nil }
        let sampleRate = source.format.sampleRate
        guard let dstFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let dstBuffer = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: frameCount),
              let dstData = dstBuffer.floatChannelData?[0] else {
            return nil
        }

        let srcFormat = source.format
        let intFrameCount = Int(frameCount)

        if !srcFormat.isInterleaved && srcFormat.commonFormat == .pcmFormatFloat32,
           let srcData = source.floatChannelData?[0] {
            for i in 0..<intFrameCount {
                dstData[i] = applySoftLimitedGain(sample: srcData[i], gain: gain)
            }
            dstBuffer.frameLength = frameCount
            return dstBuffer
        }

        if !srcFormat.isInterleaved && srcFormat.commonFormat == .pcmFormatInt16,
           let srcData = source.int16ChannelData?[0] {
            let scale: Float = 1.0 / 32768.0
            for i in 0..<intFrameCount {
                dstData[i] = applySoftLimitedGain(sample: Float(srcData[i]) * scale, gain: gain)
            }
            dstBuffer.frameLength = frameCount
            return dstBuffer
        }

        if !srcFormat.isInterleaved && srcFormat.commonFormat == .pcmFormatInt32,
           let srcData = source.int32ChannelData?[0] {
            let scale: Float = 1.0 / 2147483648.0
            for i in 0..<intFrameCount {
                dstData[i] = applySoftLimitedGain(sample: Float(srcData[i]) * scale, gain: gain)
            }
            dstBuffer.frameLength = frameCount
            return dstBuffer
        }

        // General fallback for interleaved or unusual formats
        guard let converter = AVAudioConverter(from: srcFormat, to: dstFormat) else { return nil }
        var didSupplyInput = false
        var convError: NSError?
        converter.convert(to: dstBuffer, error: &convError) { _, outStatus in
            if didSupplyInput {
                outStatus.pointee = .endOfStream
                return nil
            }
            didSupplyInput = true
            outStatus.pointee = .haveData
            return source
        }
        guard convError == nil, dstBuffer.frameLength > 0 else { return nil }
        for i in 0..<Int(dstBuffer.frameLength) {
            dstData[i] = applySoftLimitedGain(sample: dstData[i], gain: gain)
        }
        return dstBuffer
    }

    // MARK: - Radar & Test Alerts

    @discardableResult
    func announceRadarAlert(_ alert: ActiveRadarAlert) -> Bool {
        let urgent = alert.kind.isEnforcedSpeedAlert && (alert.severity == .overspeed || alert.severity == .imminent)

        if !isVoiceEnabled {
            playRadarChime(urgent: urgent)
            return true
        }

        let distText = Self.formatSpokenDistance(alert.distanceMeters)
        let limitClause = alert.speedLimitKmh.map { ", máxima \($0)" } ?? ""
        let priority: SpeechPriority = alert.isOverspeeding ? .urgent : .high

        let message: String
        let force: Bool
        let cooldown: TimeInterval

        switch voiceStyle {
        case .natural:
            if alert.isOverspeeding {
                message = "Bajá la velocidad, \(alert.kind.spokenLabel) a \(distText)\(limitClause)."
                force = true; cooldown = 0
            } else if alert.severity == .imminent {
                message = "\(alert.kind.spokenLabel) en \(distText)\(limitClause)."
                force = false; cooldown = 3.0
            } else {
                message = "Precaución, \(alert.kind.spokenLabel) a \(distText)\(limitClause)."
                force = false; cooldown = 4.0
            }
        case .sultry:
            if alert.isOverspeeding {
                message = "Bajá un poco la velocidad, hay \(alert.kind.spokenLabel) a \(distText)\(limitClause)."
                force = true; cooldown = 0
            } else if alert.severity == .imminent {
                message = "Atento, \(alert.kind.spokenLabel) en \(distText)\(limitClause)."
                force = false; cooldown = 3.0
            } else {
                message = "Ojo más adelante, \(alert.kind.spokenLabel) a \(distText)\(limitClause)."
                force = false; cooldown = 4.0
            }
        case .sport:
            if alert.isOverspeeding {
                message = "Exceso de velocidad, \(alert.kind.spokenLabel) a \(distText)\(limitClause)."
                force = true; cooldown = 0
            } else if alert.severity == .imminent {
                message = "\(alert.kind.spokenLabel), \(distText)\(limitClause)."
                force = false; cooldown = 3.0
            } else {
                message = "Atención, \(alert.kind.spokenLabel) a \(distText)\(limitClause)."
                force = false; cooldown = 4.0
            }
        }

        let spoken = speakInternal(
            message,
            force: force,
            minCooldown: cooldown,
            priority: priority,
            preChimeUrgent: urgent
        )
        if spoken {
            triggerRadarHaptic(urgent: urgent)
        }
        return spoken
    }

    func testAlert() {
        let message: String
        switch voiceStyle {
        case .natural:
            message = "Hola, soy tu copiloto. Radar fijo a 500 metros, máxima 60."
        case .sultry:
            message = "Hola, te aviso que tenés un radar fijo a 500 metros, bajá a 60."
        case .sport:
            message = "Atención, radar fijo a 500 metros, máxima 60."
        }
        triggerRadarHaptic(urgent: false)
        _ = speakInternal(
            message,
            force: true,
            minCooldown: 0,
            priority: .urgent,
            preChimeUrgent: false
        )
    }
}

/// Bridges AVSpeechSynthesizerDelegate (NSObject-based) to the @MainActor service.
private final class SpeechFinishDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onFinish: ((AVSpeechUtterance) -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish?(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish?(utterance)
    }
}
