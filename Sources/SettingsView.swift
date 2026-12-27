import AVFoundation
import SwiftUI

/// Le impostazioni: assistente, voce, aspetto, occhiali e chiave.
struct SettingsView: View {
    let assistant: Assistant
    @Environment(\.dismiss) private var dismiss

    @AppStorage(Prefs.nameKey) private var name = Prefs.defaultName
    @AppStorage(Prefs.detailKey) private var detail = Prefs.defaultDetail
    @AppStorage(Prefs.modelKey) private var model = Prefs.defaultModel
    @AppStorage(Prefs.styleKey) private var style = ""
    @AppStorage(Prefs.voiceKey) private var voiceID = ""
    @AppStorage(Prefs.rateKey) private var rate = Prefs.defaultRate
    @AppStorage(Prefs.accentKey) private var accentName = Prefs.defaultAccent

    @State private var key = ""
    @State private var voices = Prefs.italianVoices

    var body: some View {
        NavigationStack {
            Form {
                if let error = assistant.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                assistantSection
                voiceSection
                appearanceSection
                glassesSection
                keySection
            }
            .navigationTitle("Impostazioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Prefs.accent(accentName))
    }

    private var assistantSection: some View {
        Section {
            HStack {
                Text("Nome")
                TextField(Prefs.defaultName, text: $name)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
            }
            Picker("Risposte", selection: $detail) {
                ForEach(Prefs.details) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
            Picker("Modello", selection: $model) {
                ForEach(Prefs.models) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
            TextField("Carattere, per esempio: dammi del tu e sii spiritoso", text: $style, axis: .vertical)
                .lineLimit(2...5)
        } header: {
            Text("Assistente")
        } footer: {
            Text("Lo chiami dicendo «Ehi» seguito dal nome. Scegli un nome facile da pronunciare in italiano. Le modifiche valgono dalla domanda successiva.")
        }
    }

    private var voiceSection: some View {
        Section {
            Picker("Voce", selection: $voiceID) {
                Text("Automatica").tag("")
                ForEach(voices, id: \.identifier) { voice in
                    Text(Prefs.label(for: voice)).tag(voice.identifier)
                }
            }
            VStack(alignment: .leading) {
                Text("Velocità")
                Slider(value: $rate, in: 0.38...0.62) {
                    Text("Velocità")
                } minimumValueLabel: {
                    Image(systemName: "tortoise")
                } maximumValueLabel: {
                    Image(systemName: "hare")
                }
            }
            Button("Prova la voce") { assistant.previewVoice() }
                .disabled(assistant.isRunning)
        } header: {
            Text("Voce")
        } footer: {
            Text("Per voci più naturali, gratuite: Impostazioni dell'iPhone > Accessibilità > Contenuto letto ad alta voce > Voci > Italiano. Scarica una voce «migliorata» o «premium», poi riapri questa schermata.")
        }
    }

    private var appearanceSection: some View {
        Section("Colore") {
            HStack(spacing: 16) {
                ForEach(Prefs.accents) { choice in
                    Button {
                        accentName = choice.id
                    } label: {
                        Circle()
                            .fill(Prefs.accent(choice.id))
                            .frame(width: 36, height: 36)
                            .overlay {
                                if accentName == choice.id {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.label)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var glassesSection: some View {
        Section("Occhiali") {
            if assistant.isRegistered {
                Label("Collegati", systemImage: "checkmark.circle")
                Button("Scollega", role: .destructive) {
                    Task { await assistant.unregister() }
                }
            } else {
                Button("Collega gli occhiali") {
                    Task { await assistant.register() }
                }
            }
        }
    }

    private var keySection: some View {
        Section {
            if assistant.hasKey {
                Label("Chiave salvata", systemImage: "key")
                Button("Elimina la chiave", role: .destructive) { assistant.deleteKey() }
            } else {
                SecureField("Chiave API", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(assistant.isCheckingKey ? "Controllo la chiave…" : "Controlla e salva") {
                    Task {
                        await assistant.saveKey(key)
                        if assistant.hasKey { key = "" }
                    }
                }
                .disabled(key.isEmpty || assistant.isCheckingKey)
            }
        } header: {
            Text("Chiave API di Claude")
        } footer: {
            Text("Resta solo nel portachiavi di questo iPhone. A ogni domanda, testo e foto vengono inviati ad Anthropic.")
        }
    }
}
