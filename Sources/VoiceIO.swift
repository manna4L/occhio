import AVFoundation
import Speech

/// Microfono e altoparlanti degli occhiali, usati via Bluetooth.
@MainActor
final class VoiceIO {
    private let session = AVAudioSession.sharedInstance()
    private let synthesizer = AVSpeechSynthesizer()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "it-IT"))

    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    // Ogni ascolto ha un numero, così i risultati in ritardo del precedente vengono ignorati.
    private var listenID = 0
    private var transcript = ""
    private var lastChange = Date()
    private var finished = false

    func requestPermissions() async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw AppError("Consenti l'uso del microfono nelle Impostazioni.")
        }
        guard await Self.requestSpeechPermission() == .authorized else {
            throw AppError("Consenti il riconoscimento vocale nelle Impostazioni.")
        }
    }

    /// Da completare prima di accendere la fotocamera: lo richiede il toolkit di Meta.
    func activate() async throws {
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
        try session.setActive(true)
        guard let input = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) else {
            throw AppError("Occhiali non trovati come dispositivo audio. Controlla il Bluetooth.")
        }
        try session.setPreferredInput(input)
        try await Task.sleep(for: .seconds(2))
        let ready = try await waitUntil(seconds: 4) {
            session.currentRoute.inputs.contains { $0.portType == .bluetoothHFP }
        }
        guard ready else { throw AppError("Il microfono degli occhiali non risponde.") }
    }

    func deactivate() {
        stopListening()
        synthesizer.stopSpeaking(at: .immediate)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Ascolta una domanda. Restituisce nil se nessuno parla.
    func listen() async throws -> String? {
        guard let recognizer, recognizer.isAvailable else {
            throw AppError("Riconoscimento vocale italiano non disponibile.")
        }
        stopListening()
        listenID += 1
        let id = listenID
        transcript = ""
        lastChange = Date()
        finished = false

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Se possibile la voce viene trascritta sull'iPhone, senza inviarla ad Apple.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        self.request = request

        let engine = AVAudioEngine()
        self.engine = engine
        try Self.installTap(on: engine, feeding: request)
        engine.prepare()
        try engine.start()
        defer { stopListening() }

        task = Self.recognize(recognizer, request) { [weak self] text, isDone in
            Task { @MainActor in
                guard let self, self.listenID == id else { return }
                if let text, !text.isEmpty, text != self.transcript {
                    self.transcript = text
                    self.lastChange = Date()
                }
                if isDone { self.finished = true }
            }
        }

        let start = Date()
        while !finished {
            try await Task.sleep(for: .milliseconds(100))
            let now = Date()
            if transcript.isEmpty {
                if now.timeIntervalSince(start) > 7 { break }
            } else if now.timeIntervalSince(lastChange) > 1.5 || now.timeIntervalSince(start) > 30 {
                break
            }
        }
        return transcript.isEmpty ? nil : transcript
    }

    func speak(_ text: String) async throws {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "it-IT")
        synthesizer.speak(utterance)
        do {
            repeat {
                try await Task.sleep(for: .milliseconds(150))
            } while synthesizer.isSpeaking
        } catch {
            synthesizer.stopSpeaking(at: .immediate)
            throw error
        }
    }

    private func stopListening() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
    }

    // Queste funzioni sono "nonisolated" perché iOS richiama i blocchi
    // da thread audio, non da quello principale.

    private nonisolated static func requestSpeechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private nonisolated static func installTap(
        on engine: AVAudioEngine,
        feeding request: SFSpeechAudioBufferRecognitionRequest
    ) throws {
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AppError("Il microfono degli occhiali non è pronto.")
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    private nonisolated static func recognize(
        _ recognizer: SFSpeechRecognizer,
        _ request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @Sendable (String?, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            onUpdate(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }
}
