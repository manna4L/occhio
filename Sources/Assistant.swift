import Observation
import SwiftUI

/// Coordina una conversazione: ascolta, fotografa, chiede a Claude, risponde a voce.
@MainActor
@Observable
final class Assistant {
    private(set) var status = "Pronto"
    private(set) var question = ""
    private(set) var answer = ""
    private(set) var errorMessage: String?
    private(set) var isRegistered = false
    private(set) var isRunning = false
    private(set) var hasKey = KeyStore.load() != nil

    @ObservationIgnored private var glasses: Glasses?
    @ObservationIgnored private let voice = VoiceIO()
    @ObservationIgnored private let claude = ClaudeClient()
    @ObservationIgnored private var conversation: Task<Void, Never>?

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

    func saveKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if KeyStore.save(trimmed) {
            hasKey = !trimmed.isEmpty
        } else {
            errorMessage = "Non riesco a salvare la chiave."
        }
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

    func start() {
        guard conversation == nil, let glasses else { return }
        errorMessage = nil
        isRunning = true
        conversation = Task {
            do {
                try await run(with: glasses)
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
            status = "Pronto"
            isRunning = false
            conversation = nil
        }
    }

    func stop() {
        conversation?.cancel()
    }

    private func run(with glasses: Glasses) async throws {
        guard let key = KeyStore.load() else { throw AppError("Inserisci prima la chiave API.") }
        try await voice.requestPermissions()
        status = "Mi collego agli occhiali…"
        try await glasses.connect()
        // L'audio va attivato prima della fotocamera.
        try await voice.activate()
        try glasses.startCamera()
        try await voice.speak("Dimmi")

        while true {
            status = "Ti ascolto…"
            guard let heard = try await voice.listen() else { return }
            question = heard
            answer = ""
            status = "Guardo…"
            let photo = try await glasses.takePhoto()
            status = "Claude sta pensando…"
            let reply = try await claude.ask(heard, photo: photo, apiKey: key)
            answer = reply
            status = "Rispondo…"
            try await voice.speak(reply)
        }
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
