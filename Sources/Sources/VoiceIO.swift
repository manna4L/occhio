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

    /// Riceve ciò che il riconoscimento vocale sta capendo, per mostrarlo sullo schermo.
    var onHeard: ((String) -> Void)?
    /// Vero mentre si ascolta, durante una risposta, se viene detto "Ehi Claude".
    private var monitoring = false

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
        defer { stopListening() }
        try beginListening(with: recognizer)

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

    /// Resta in ascolto finché sente "Ehi Claude" (o il nome scelto). Restituisce la domanda detta
    /// di seguito, oppure un testo vuoto se c'è stata solo la chiamata.
    func waitForWakePhrase() async throws -> String {
        // L'ascolto continuo deve restare sull'iPhone, senza inviare audio ad Apple.
        guard let recognizer, recognizer.supportsOnDeviceRecognition else {
            throw AppError("Per usare «Ehi Claude» attiva la dettatura in italiano nelle Impostazioni della tastiera.")
        }
        defer { stopListening() }
        var failures = 0
        while true {
            guard try await waitUntil(seconds: 15, { isUsingGlasses }) else {
                throw AppError("Occhiali scollegati. Ho smesso di ascoltare.")
            }
            let start = Date()
            do {
                try beginListening(with: recognizer)
                if let question = try await followWakePhrase(since: start) { return question }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Per esempio durante una telefonata: si riprova per circa un minuto.
                try? session.setActive(true)
            }
            if Date().timeIntervalSince(start) < 1 {
                failures += 1
                guard failures < 30 else { throw AppError("L'ascolto si è interrotto. Riattiva «Ehi Claude».") }
                try await Task.sleep(for: .seconds(2))
            } else {
                failures = 0
            }
        }
    }

    /// Restituisce nil quando conviene ricominciare l'ascolto da capo.
    private func followWakePhrase(since start: Date) async throws -> String? {
        var heard = false
        while true {
            try await Task.sleep(for: .milliseconds(100))
            let now = Date()
            let quiet = now.timeIntervalSince(lastChange)
            let elapsed = now.timeIntervalSince(start)
            let question = Self.textAfterWakePhrase(in: transcript)
            if question != nil { heard = true }

            if heard {
                // Dopo una pausa la trascrizione può ripartire senza "Ehi Claude".
                if finished || quiet > 1.5 || elapsed > 80 { return question ?? transcript }
            } else if finished || !isUsingGlasses || elapsed > 50 || (!transcript.isEmpty && quiet > 3) {
                return nil
            }
        }
    }

    private static func textAfterWakePhrase(in text: String) -> String? {
        // "Claude" è un nome straniero: si accettano anche le trascrizioni più comuni.
        let name = Prefs.name
        let names = name.lowercased() == "claude"
            ? "claude|claud|claudio|cloud|clod|clode|clodi|klod|clot|glod"
            : NSRegularExpression.escapedPattern(for: name)
        let pattern = #"\b(ehi|ehy|hey|hei|ei|ey|eh|hai|ok|okay|ciao)[\s,.!]+("# + names + #")\b"#
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return String(text[match.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private var isUsingGlasses: Bool {
        session.currentRoute.inputs.contains { $0.portType == .bluetoothHFP }
    }

    private func beginListening(with recognizer: SFSpeechRecognizer) throws {
        stopListening()
        listenID += 1
        let id = listenID
        transcript = ""
        lastChange = Date()
        finished = false

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = ["Ehi \(Prefs.name)", Prefs.name]
        // Se possibile la voce viene trascritta sull'iPhone, senza inviarla ad Apple.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        self.request = request

        let engine = AVAudioEngine()
        self.engine = engine
        try Self.installTap(on: engine, feeding: request)
        engine.prepare()
        try engine.start()

        task = Self.recognize(recognizer, request) { [weak self] text, isDone in
            Task { @MainActor in
                guard let self, self.listenID == id else { return }
                if let text, !text.isEmpty, text != self.transcript {
                    self.transcript = text
                    self.lastChange = Date()
                    self.onHeard?(text)
                }
                if isDone { self.finished = true }
            }
        }
    }

    /// Legge il testo ad alta voce. Con `interruptible`, dire "Ehi Claude"
    /// ferma la lettura: in quel caso restituisce true.
    @discardableResult
    func speak(_ text: String, interruptible: Bool = false) async throws -> Bool {
        // L'ascolto durante la lettura resta sull'iPhone, come per "Ehi Claude".
        var listener: SFSpeechRecognizer?
        if interruptible, let recognizer, recognizer.supportsOnDeviceRecognition {
            listener = recognizer
        }
        defer {
            if monitoring {
                stopListening()
                monitoring = false
            }
        }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Prefs.voice
        utterance.rate = Prefs.rate
        synthesizer.speak(utterance)
        return try await waitForSpeech(
            isSpeaking: { synthesizer.isSpeaking },
            stop: { synthesizer.stopSpeaking(at: .immediate) },
            listener: listener
        )
    }

    /// Prepara l'audio per la prova della voce, fuori da una conversazione.
    func prepareForPreview() {
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    /// Aspetta la fine della lettura. Restituisce true se è stata interrotta con "Ehi Claude".
    private func waitForSpeech(
        isSpeaking: () -> Bool,
        stop: () -> Void,
        listener: SFSpeechRecognizer?
    ) async throws -> Bool {
        do {
            repeat {
                if let listener, !monitoring || finished {
                    // Il riconoscimento si chiude da solo dopo circa un minuto: si riavvia.
                    monitoring = (try? beginListening(with: listener)) != nil
                }
                try await Task.sleep(for: .milliseconds(150))
                if monitoring, Self.textAfterWakePhrase(in: transcript) != nil {
                    stop()
                    return true
                }
            } while isSpeaking()
        } catch {
            stop()
            throw error
        }
        return false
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
