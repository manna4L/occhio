import Observation
import SwiftUI

/// Coordina una conversazione: ascolta, fotografa, chiede a Claude, risponde a voce.
@MainActor
@Observable
final class Assistant {
    /// Che cosa sta facendo l'app: serve alla schermata per scegliere icona e animazione.
    enum Phase {
        case idle, connecting, waiting, listening, looking, thinking, speaking
    }

    private(set) var phase = Phase.idle
    private(set) var status = "Pronto"
    private(set) var question = ""
    private(set) var answer = ""
    private(set) var draft: Draft?
    private(set) var errorMessage: String?
    private(set) var isRegistered = false
    private(set) var isRunning = false
    private(set) var hasKey = KeyStore.load() != nil
    private(set) var isCheckingKey = false

    @ObservationIgnored private var glasses: Glasses?
    @ObservationIgnored private let voice = VoiceIO()
    @ObservationIgnored private let claude = ClaudeClient()
    @ObservationIgnored private var conversation: Task<Void, Never>?
    @ObservationIgnored private var preview: Task<Void, Never>?

    init(startupError: String?) {
        if let startupError {
            errorMessage = startupError
            return
        }
        let glasses = Glasses()
        self.glasses = glasses
        isRegistered = glasses.isRegistered
        glasses.onRegistrationChange = { [weak self] in self?.isRegistered = $0 }
        glasses.onVoiceLaunch = { [weak self] in self?.start() }
        glasses.startMonitoring()
    }

    // MARK: Chiave e occhiali

    /// Toglie spazi e "a capo" finiti nella copia, controlla la chiave e la salva solo se è valida.
    func saveKey(_ key: String) async {
        let clean = String(key.filter { $0.isASCII && !$0.isWhitespace })
        isCheckingKey = true
        defer { isCheckingKey = false }
        await report {
            guard clean.hasPrefix("sk-ant-") else {
                throw AppError("La chiave deve iniziare con sk-ant-. Copiala di nuovo per intero.")
            }
            try await ClaudeClient.verify(apiKey: clean)
            guard KeyStore.save(clean) else { throw AppError("Non riesco a salvare la chiave.") }
            self.hasKey = true
        }
    }

    func deleteKey() {
        _ = KeyStore.save("")
        hasKey = false
    }

    func register() async {
        await report { try await self.glasses?.register() }
    }

    func unregister() async {
        stop()
        await report { try await self.glasses?.unregister() }
    }

    func handle(url: URL) async {
        await report { try await self.glasses?.handle(url: url) }
    }

    func dismissDraft() {
        draft = nil
    }

    /// Fa sentire la voce scelta nelle Impostazioni.
    func previewVoice() {
        guard !isRunning, preview == nil else { return }
        preview = Task {
            try? await voice.speak("Ciao, sono \(Prefs.name). Questa è la mia voce.")
            preview = nil
        }
    }

    // MARK: Conversazione

    /// Con `handsFree` resta in attesa di "Ehi Claude" finché non si preme Ferma.
    func start(handsFree: Bool = false) {
        guard conversation == nil, let glasses else { return }
        preview?.cancel()
        errorMessage = nil
        isRunning = true
        conversation = Task {
            do {
                try await run(with: glasses, handsFree: handsFree)
            } catch is CancellationError {
                // Fermato dall'utente.
            } catch let error as URLError where error.code == .cancelled {
                // Fermato durante la richiesta a Claude.
            } catch {
                errorMessage = error.localizedDescription
                try? await voice.speak(error.localizedDescription)
            }
            glasses.disconnect()
            voice.deactivate()
            claude.reset()
            show(.idle, "Pronto")
            isRunning = false
            conversation = nil
        }
    }

    func stop() {
        conversation?.cancel()
    }

    private func run(with glasses: Glasses, handsFree: Bool) async throws {
        guard let key = KeyStore.load() else { throw AppError("Inserisci prima la chiave API.") }
        try await voice.requestPermissions()
        show(.connecting, "Mi collego agli occhiali…")
        try await glasses.connect()
        // L'audio va attivato prima della fotocamera.
        try await voice.activate()

        guard handsFree else {
            try await converse(with: glasses, key: key, firstQuestion: "")
            return
        }

        try await voice.speak("Sono in ascolto")
        while true {
            // In attesa la fotocamera e la sessione con gli occhiali restano chiuse.
            glasses.disconnect()
            claude.reset()
            show(.waiting, "Di' «Ehi \(Prefs.name)»")
            let firstQuestion = try await voice.waitForWakePhrase()
            errorMessage = nil
            do {
                try await converse(with: glasses, key: key, firstQuestion: firstQuestion)
            } catch {
                // Un errore non spegne l'ascolto, a meno che l'utente abbia premuto Ferma.
                if Task.isCancelled { throw error }
                errorMessage = error.localizedDescription
                try await voice.speak(error.localizedDescription)
            }
        }
    }

    /// Domande e risposte, finché l'utente smette di parlare.
    private func converse(with glasses: Glasses, key: String, firstQuestion: String) async throws {
        // La fotocamera si prepara mentre l'utente parla.
        async let camera: Void = openCamera(of: glasses)
        var next = firstQuestion
        show(.speaking, "Eccomi")
        try await voice.speak(next.isEmpty ? "Dimmi" : "Vediamo")

        while true {
            if next.isEmpty {
                show(.listening, "Ti ascolto…")
                guard let heard = try await voice.listen() else { return }
                next = heard
            }
            let current = next
            next = ""
            question = current
            answer = ""
            show(.looking, "Guardo…")
            try await camera
            let photo = try await glasses.takePhoto()
            show(.thinking, "\(Prefs.name) sta pensando…")
            let reply = try await claude.ask(current, photo: photo, apiKey: key)
            answer = reply.text
            if let newDraft = reply.draft { draft = newDraft }
            show(.speaking, "Rispondo…")
            try await voice.speak(reply.text)
        }
    }

    private func openCamera(of glasses: Glasses) async throws {
        try await glasses.connect()
        try Task.checkCancellation()
        try glasses.startCamera()
    }

    private func show(_ phase: Phase, _ status: String) {
        self.phase = phase
        self.status = status
    }

    private func report(_ action: () async throws -> Void) async {
        do {
            errorMessage = nil
            try await action()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
