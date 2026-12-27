import SwiftUI

/// La schermata principale: un grande pulsante rotondo e le ultime risposte.
struct ContentView: View {
    let assistant: Assistant
    @AppStorage(Prefs.accentKey) private var accentName = Prefs.defaultAccent
    @AppStorage(Prefs.nameKey) private var name = Prefs.defaultName
    @State private var showSettings = false
    @Environment(\.openURL) private var openURL

    private var accent: Color { Prefs.accent(accentName) }
    private var isReady: Bool { assistant.isRegistered && assistant.hasKey }
    private var displayName: String { name.trimmed.isEmpty ? Prefs.defaultName : name.trimmed }

    var body: some View {
        NavigationStack {
            ZStack {
                background
                ScrollView {
                    VStack(spacing: 20) {
                        orb
                        Text(assistant.status)
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                        if let error = assistant.errorMessage {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                        controls
                        if !isReady { setupCard }
                        if let draft = assistant.draft { draftCard(draft) }
                        if !assistant.question.isEmpty {
                            Card("Hai chiesto", icon: "person.wave.2") {
                                Text(assistant.question)
                            }
                        }
                        if !assistant.answer.isEmpty {
                            Card(displayName, icon: "sparkles") {
                                Text(assistant.answer).textSelection(.enabled)
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Occhio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Impostazioni")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(assistant: assistant)
            }
        }
        .preferredColorScheme(.dark)
        .tint(accent)
    }

    private var background: some View {
        LinearGradient(
            colors: [
                Color(red: 0.05, green: 0.05, blue: 0.08),
                Color(red: 0.11, green: 0.09, blue: 0.15),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    /// Il pulsante principale: attiva o ferma l'ascolto di "Ehi Claude".
    private var orb: some View {
        Button {
            if assistant.isRunning {
                assistant.stop()
            } else {
                assistant.start(handsFree: true)
            }
        } label: {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.12))
                    .frame(width: 230, height: 230)
                    .scaleEffect(assistant.isRunning ? 1 : 0.82)
                Circle()
                    .fill(accent.opacity(0.22))
                    .frame(width: 185, height: 185)
                    .scaleEffect(assistant.isRunning ? 1 : 0.9)
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [accent, accent.opacity(0.65)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 140, height: 140)
                    .shadow(color: accent.opacity(0.55), radius: 24)
                Image(systemName: symbol)
                    .font(.system(size: 52, weight: .medium))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse, isActive: assistant.isRunning)
            }
            .animation(.easeInOut(duration: 0.5), value: assistant.isRunning)
        }
        .buttonStyle(.plain)
        .disabled(!assistant.isRunning && !isReady)
        .opacity(assistant.isRunning || isReady ? 1 : 0.45)
        .accessibilityLabel(assistant.isRunning ? "Ferma" : "Attiva Ehi \(displayName)")
        .padding(.top, 8)
    }

    private var symbol: String {
        switch assistant.phase {
        case .idle: return "eye"
        case .connecting: return "antenna.radiowaves.left.and.right"
        case .waiting: return "ear"
        case .listening: return "waveform"
        case .looking: return "camera.viewfinder"
        case .thinking: return "sparkles"
        case .speaking: return "speaker.wave.2.fill"
        }
    }

    @ViewBuilder
    private var controls: some View {
        if assistant.isRunning {
            Button("Ferma", role: .destructive) { assistant.stop() }
                .buttonStyle(.bordered)
                .controlSize(.large)
        } else {
            VStack(spacing: 12) {
                Text("Tocca il cerchio, poi di' «Ehi \(displayName)».")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Fai una sola domanda") { assistant.start() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(!isReady)
            }
        }
    }

    private var setupCard: some View {
        Card("Da completare", icon: "checklist") {
            if !assistant.isRegistered {
                Label("Collega gli occhiali", systemImage: "eyeglasses")
            }
            if !assistant.hasKey {
                Label("Inserisci la chiave di Claude", systemImage: "key")
            }
            Button("Apri le impostazioni") { showSettings = true }
                .buttonStyle(.borderedProminent)
        }
    }

    private func draftCard(_ draft: Draft) -> some View {
        Card(draft.recipient.isEmpty ? "Messaggio pronto" : "Messaggio per \(draft.recipient)", icon: "paperplane") {
            Text(draft.text).textSelection(.enabled)
            HStack(spacing: 10) {
                Button("WhatsApp") {
                    if let url = draft.whatsAppURL { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                ShareLink(item: draft.text) {
                    Text("Altre app")
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("Chiudi") { assistant.dismissDraft() }
                    .buttonStyle(.borderless)
            }
            Text("Il messaggio non parte da solo: scegli la chat e tocca Invia.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Un riquadro arrotondato con un titolo.
struct Card<Content: View>: View {
    private let title: String
    private let icon: String
    private let content: Content

    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
