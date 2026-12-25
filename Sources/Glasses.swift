import Foundation
import MWDATCamera
import MWDATCore

/// Collegamento, fotocamera e avvio vocale degli occhiali.
@MainActor
final class Glasses {
    private let wearables: any WearablesInterface
    private let selector: AutoDeviceSelector
    private var hasActiveDevice = false

    private var session: DeviceSession?
    private var camera: MWDATCamera.Camera?
    private var tokens = ListenerTokenBag()
    private var streamState: StreamState = .stopped
    private var photo: Data?
    private var lastError: String?

    private var voiceStream: VoiceInvocationsStream?
    private var voiceDevice: DeviceIdentifier?
    private var voiceToken: (any AnyListenerToken)?
    private var monitors: [Task<Void, Never>] = []

    var onRegistrationChange: ((Bool) -> Void)?
    var onVoiceLaunch: (() -> Void)?

    var isRegistered: Bool { wearables.registrationState == .registered }

    init() {
        wearables = Wearables.shared
        selector = AutoDeviceSelector(wearables: Wearables.shared)
    }

    func startMonitoring() {
        guard monitors.isEmpty else { return }
        let wearables = wearables
        let selector = selector
        monitors = [
            Task { [weak self] in
                for await device in selector.activeDeviceStream() {
                    self?.hasActiveDevice = device != nil
                }
            },
            Task { [weak self] in
                for await state in wearables.registrationStateStream() {
                    self?.onRegistrationChange?(state == .registered)
                }
            },
            Task { [weak self] in
                for await devices in wearables.devicesStream() {
                    self?.listenForVoiceLaunch(on: devices)
                }
            },
        ]
    }

    // MARK: Registrazione

    func register() async throws {
        try await wearables.startRegistration()
    }

    func unregister() async throws {
        try await wearables.startUnregistration()
    }

    func handle(url: URL) async throws {
        _ = try await wearables.handleUrl(url)
    }

    // MARK: Fotocamera

    func connect() async throws {
        guard isRegistered else { throw AppError("Prima collega gli occhiali.") }
        if let session, session.state == .started { return }

        guard try await waitUntil(seconds: 10, { hasActiveDevice }) else {
            throw AppError("Occhiali non raggiungibili. Indossali e controlla il Bluetooth.")
        }
        if try await wearables.checkPermissionStatus(.camera) != .granted {
            guard try await wearables.requestPermission(.camera) == .granted else {
                throw AppError("Consenti l'uso della fotocamera nell'app Meta AI.")
            }
        }

        let session = try wearables.createSession(deviceSelector: selector)
        self.session = session
        try session.start()
        guard try await waitUntil(seconds: 20, { session.state == .started }) else {
            disconnect()
            throw AppError("Non riesco ad aprire la sessione con gli occhiali.")
        }
    }

    func startCamera() throws {
        guard let session else { throw AppError("Sessione con gli occhiali non aperta.") }
        stopCamera()
        let config = StreamConfiguration(videoCodec: .hvc1, resolution: .low, frameRate: 15)
        guard let camera = try session.addCamera(config: config) else {
            throw AppError("La fotocamera degli occhiali non è disponibile.")
        }
        self.camera = camera
        lastError = nil

        let stream = camera.stream
        stream.statePublisher.listen { [weak self] state in
            Task { @MainActor in self?.streamState = state }
        }.store(in: tokens)
        stream.photoDataPublisher.listen { [weak self] photo in
            let data = photo.data
            Task { @MainActor in self?.photo = data }
        }.store(in: tokens)
        stream.errorPublisher.listen { [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor in self?.lastError = message }
        }.store(in: tokens)
        stream.start()
    }

    func takePhoto() async throws -> Data {
        let ready = try await waitUntil(seconds: 20) { streamState == .streaming || lastError != nil }
        guard ready, streamState == .streaming, let camera else { throw cameraError() }
        photo = nil
        lastError = nil
        guard camera.stream.capturePhoto(format: .jpeg) else { throw cameraError() }
        _ = try await waitUntil(seconds: 12) { photo != nil || lastError != nil }
        guard let photo else { throw cameraError() }
        return photo
    }

    func disconnect() {
        stopCamera()
        session?.stop()
        session = nil
    }

    private func stopCamera() {
        camera?.stop()
        camera = nil
        tokens = ListenerTokenBag()
        streamState = .stopped
    }

    private func cameraError() -> AppError {
        AppError("Non riesco a scattare la foto. \(lastError ?? "Riprova.")")
    }

    // MARK: "Hey Meta, start Occhio"

    private func listenForVoiceLaunch(on devices: [DeviceIdentifier]) {
        guard let device = devices.first else {
            voiceDevice = nil
            return
        }
        guard device != voiceDevice else { return }
        do {
            let stream = try voiceStream ?? makeVoiceStream()
            voiceStream = stream
            try stream.start(deviceIdentifier: device)
            voiceDevice = device
        } catch {
            // Funzione sperimentale: se non è disponibile resta il pulsante.
            print("Avvio vocale non disponibile: \(error.localizedDescription)")
        }
    }

    private func makeVoiceStream() throws -> VoiceInvocationsStream {
        let stream = try VoiceInvocationsStream(wearables: wearables)
        voiceToken = stream.invocationsPublisher.listen { [weak self] invocation in
            guard let launch = invocation as? LaunchApp else { return }
            Task { @MainActor in
                _ = await launch.responseHandle.sendSuccess(actionOutput: nil)
                self?.onVoiceLaunch?()
            }
        }
        return stream
    }
}
