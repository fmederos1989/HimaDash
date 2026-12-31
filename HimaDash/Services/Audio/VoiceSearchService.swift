import Foundation
import Speech
import AVFoundation
import Combine

@MainActor
final class VoiceSearchService: ObservableObject {
    @Published var isListening: Bool = false
    @Published var transcript: String = ""
    @Published var errorMessage: String?

    var onAudioSessionShouldRestore: (() -> Void)?
    var onFinalTranscript: ((String) -> Void)?

    private let speechRecognizer: SFSpeechRecognizer? =
        SFSpeechRecognizer(locale: Locale(identifier: "es-UY"))
        ?? SFSpeechRecognizer(locale: Locale(identifier: "es-AR"))
        ?? SFSpeechRecognizer(locale: Locale(identifier: "es-ES"))
        ?? SFSpeechRecognizer()

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var didInstallTap = false

    deinit {
        silenceTimer?.invalidate()
        recognitionTask?.cancel()
        if didInstallTap {
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        audioEngine.stop()
    }

    func toggleListening() {
        if isListening {
            stopListening(emitFinal: !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } else {
            Task {
                await startListening()
            }
        }
    }

    func startListening() async {
        stopListening(emitFinal: false)
        errorMessage = nil
        transcript = ""

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            errorMessage = "Reconocimiento de voz no disponible en este momento."
            return
        }

        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            errorMessage = "Habilitá el permiso de Reconocimiento de Voz en Ajustes."
            return
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            errorMessage = "Habilitá el permiso de Micrófono en Ajustes."
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            #if compiler(>=6.2)
            let audioOptions: AVAudioSession.CategoryOptions = [.duckOthers, .allowBluetoothHFP, .defaultToSpeaker]
            #else
            let audioOptions: AVAudioSession.CategoryOptions = [.duckOthers, .allowBluetooth, .defaultToSpeaker]
            #endif
            try session.setCategory(.playAndRecord, mode: .default, options: audioOptions)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = "No se pudo abrir el micrófono: \(error.localizedDescription)"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        if didInstallTap {
            inputNode.removeTap(onBus: 0)
            didInstallTap = false
        }
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.recognitionRequest?.append(buffer)
        }
        didInstallTap = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            teardownAudio()
            errorMessage = "Error iniciando audio: \(error.localizedDescription)"
            return
        }

        isListening = true
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.transcript = text
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.resetSilenceTimer()
                    }
                    if result.isFinal {
                        self.stopListening(emitFinal: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else if let error {
                    if self.isListening {
                        let nsErr = error as NSError
                        if nsErr.code != 1110 { // Ignore benign "no speech detected" when user cancels
                            self.errorMessage = "No se entendió el destino. Probá de nuevo."
                        }
                        self.stopListening(emitFinal: false)
                    }
                }
            }
        }
    }

    func stopListening(emitFinal: Bool = false) {
        let finalText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        silenceTimer?.invalidate()
        silenceTimer = nil

        let wasListening = isListening
        isListening = false

        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        teardownAudio()

        if wasListening {
            restoreAudioSession()
            onAudioSessionShouldRestore?()
            if emitFinal && !finalText.isEmpty {
                onFinalTranscript?(finalText)
            }
        }
    }

    private func resetSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                self.stopListening(emitFinal: true)
            }
        }
    }

    private func teardownAudio() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if didInstallTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            didInstallTap = false
        }
    }

    private func restoreAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true, options: [])
    }
}
