import SwiftUI

struct ContentView: View {
    let assistant: Assistant
    @State private var key = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(assistant.status).font(.title2.bold())
                    if let error = assistant.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                    Button(assistant.isRunning ? "Ferma" : "Chiedi a Claude") {
                        assistant.isRunning ? assistant.stop() : assistant.start()
                    }
                    .font(.headline)
                    .disabled(!assistant.isRunning && !(assistant.isRegistered && assistant.hasKey))
                } footer: {
                    Text("Dopo ogni risposta puoi fare un'altra domanda. Se non parli, la conversazione si chiude.")
                }

                if !assistant.question.isEmpty {
                    Section("Hai chiesto") { Text(assistant.question) }
                }
                if !assistant.answer.isEmpty {
                    Section("Claude") { Text(assistant.answer).textSelection(.enabled) }
                }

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

                Section {
                    if assistant.hasKey {
                        Label("Chiave salvata", systemImage: "key")
                        Button("Elimina la chiave", role: .destructive) { assistant.saveKey("") }
                    } else {
                        SecureField("Chiave API", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Salva") {
                            assistant.saveKey(key)
                            key = ""
                        }
                        .disabled(key.isEmpty)
                    }
                } header: {
                    Text("Chiave API di Claude")
                } footer: {
                    Text("Resta solo nel portachiavi di questo iPhone. A ogni domanda, testo e foto vengono inviati ad Anthropic.")
                }
            }
            .navigationTitle("Occhio")
        }
    }
}
