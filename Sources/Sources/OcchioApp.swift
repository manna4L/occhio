import MWDATCore
import SwiftUI

@main
struct OcchioApp: App {
    @State private var assistant: Assistant

    init() {
        // Va chiamato prima di usare Wearables.shared.
        var configurationError: String?
        do {
            try Wearables.configure()
        } catch {
            configurationError = "Toolkit Meta non configurato: \(error.localizedDescription)"
        }
        _assistant = State(initialValue: Assistant(startupError: configurationError))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(assistant: assistant)
                .onOpenURL { url in
                    Task { await assistant.handle(url: url) }
                }
        }
    }
}
