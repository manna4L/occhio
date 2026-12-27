import Foundation
import UIKit

/// Un messaggio preparato da Claude, da inviare a mano da WhatsApp o da un'altra app.
struct Draft: Equatable {
    let recipient: String
    let text: String

    /// Apre WhatsApp con il testo già scritto; la chat si sceglie lì.
    var whatsAppURL: URL? {
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "https://wa.me/?text=\(encoded)")
    }
}

struct Reply {
    let text: String
    let draft: Draft?
}

/// Manda domanda e foto a Claude. Per Swift non esiste un SDK ufficiale,
/// quindi si usa direttamente l'API HTTP.
@MainActor
final class ClaudeClient {
    private static let maxMessages = 12
    private static let draftTool = "prepara_messaggio"

    private static let tools: [[String: Any]] = [[
        "name": "prepara_messaggio",
        "description": """
            Mostra sul telefono la bozza di un messaggio da inviare con WhatsApp o un'altra app. \
            Chiamalo quando la persona chiede di scrivere, mandare o rispondere a un messaggio. \
            Nel testo correggi gli errori della trascrizione vocale e la punteggiatura, \
            mantenendo le parole e il tono della persona. Il messaggio non viene inviato: \
            sarà la persona a inviarlo dal telefono.
            """,
        "input_schema": [
            "type": "object",
            "properties": [
                "testo": ["type": "string", "description": "Il testo del messaggio, pronto da inviare."],
                "destinatario": ["type": "string", "description": "Il nome del destinatario, se è stato detto."],
            ],
            "required": ["testo"],
        ],
    ]]

    private var messages: [[String: Any]] = []
    // Modello e istruzioni restano fissi per tutta la conversazione:
    // cambiarli a metà farebbe rifiutare la richiesta.
    private var model = Prefs.defaultModel
    private var system = ""

    func reset() { messages = [] }

    /// Controlla la chiave chiedendo l'elenco dei modelli, senza generare risposte.
    static func verify(apiKey: String) async throws {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
        request.timeoutInterval = 20
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            throw Self.error(status: status, json: json)
        }
    }

    func ask(_ question: String, photo: Data, apiKey: String) async throws -> Reply {
        if messages.count >= Self.maxMessages { reset() }
        if messages.isEmpty {
            model = Prefs.model
            system = Self.systemPrompt()
        }

        let userMessage: [String: Any] = [
            "role": "user",
            "content": [
                [
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": try Self.prepare(photo).base64EncodedString(),
                    ],
                ],
                ["type": "text", "text": question],
            ],
        ]
        var conversation = messages + [userMessage]
        var draft: Draft?

        // Di norma basta un giro; ne serve un secondo quando Claude prepara un messaggio.
        for _ in 0..<3 {
            let json = try await send(conversation, apiKey: apiKey)
            let stopReason = json["stop_reason"] as? String
            if stopReason == "refusal" {
                throw AppError("Claude non può rispondere a questa domanda.")
            }
            let content = json["content"] as? [[String: Any]] ?? []
            guard !content.isEmpty else { break }
            // La risposta va conservata intera e senza modifiche per le domande successive.
            conversation.append(["role": "assistant", "content": content])

            let calls = content.filter { $0["type"] as? String == "tool_use" }
            if stopReason == "tool_use", !calls.isEmpty {
                var results: [[String: Any]] = []
                for call in calls {
                    let input = call["input"] as? [String: Any] ?? [:]
                    let text = (input["testo"] as? String ?? "").trimmed
                    var result: [String: Any] = [
                        "type": "tool_result",
                        "tool_use_id": call["id"] as? String ?? "",
                    ]
                    if call["name"] as? String == Self.draftTool, !text.isEmpty {
                        draft = Draft(recipient: (input["destinatario"] as? String ?? "").trimmed, text: text)
                        result["content"] = """
                            Bozza mostrata sul telefono. Non è stata inviata: la persona deve aprire \
                            il telefono, scegliere la chat e toccare Invia. Diglielo in una frase \
                            e rileggi il testo del messaggio.
                            """
                    } else {
                        result["content"] = "Richiesta non valida: manca il testo del messaggio."
                        result["is_error"] = true
                    }
                    results.append(result)
                }
                conversation.append(["role": "user", "content": results])
                continue
            }

            let answer = content
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined(separator: " ")
                .trimmed
            guard !answer.isEmpty || draft != nil else { break }
            messages = conversation
            return Reply(
                text: answer.isEmpty ? "Ho preparato il messaggio. Lo trovi sul telefono." : answer,
                draft: draft
            )
        }
        throw AppError("Claude non ha dato una risposta.")
    }

    private func send(_ conversation: [[String: Any]], apiKey: String) async throws -> [String: Any] {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            // Sforzo basso: a voce conta la rapidità.
            "output_config": ["effort": "low"],
            "fallbacks": "default",
            "tools": Self.tools,
            "messages": conversation,
        ]

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Self.error(status: status, json: json) }
        return json
    }

    /// Le istruzioni per Claude, costruite con le scelte fatte nelle Impostazioni.
    private static func systemPrompt() -> String {
        var parts = [
            """
            Sei \(Prefs.name), un assistente vocale collegato a un paio di occhiali con fotocamera. \
            Ogni immagine mostra ciò che la persona sta guardando nel momento della domanda. \
            Rispondi in italiano, con frasi scorrevoli adatte a essere lette ad alta voce: \
            niente elenchi, simboli o formattazione.
            """,
        ]
        switch Prefs.detail {
        case "brevi":
            parts.append("Rispondi sempre in modo breve: una o due frasi, solo l'essenziale.")
        case "normali":
            parts.append("""
                Rispondi in due-quattro frasi. Quando ti chiede cosa sta guardando, di' qual è \
                il soggetto principale e i particolari più importanti, comprese le scritte visibili.
                """)
        default:
            parts.append("""
                Quando ti chiede cosa sta guardando, dai una risposta ricca, di circa quattro-sette frasi: \
                parti dal soggetto principale, poi descrivi i particolari che contano, leggi le scritte visibili \
                e aggiungi ciò che è utile sapere, per esempio che cos'è, a cosa serve o la sua storia. \
                Alle domande semplici, come un'ora o un prezzo, rispondi invece in una o due frasi.
                """)
        }
        parts.append("""
            Se riconosci un prodotto, un luogo, un'opera, una pianta o un animale, dinne il nome \
            e segnala quando non ne sei sicuro. \
            La domanda è trascritta dalla voce: se una parola sembra sbagliata, interpretala dal contesto. \
            Se l'immagine non è abbastanza chiara per rispondere, dillo e suggerisci come inquadrare meglio. \
            Non puoi leggere i messaggi ricevuti né inviarne: puoi solo preparare una bozza.
            """)
        if !Prefs.style.isEmpty {
            parts.append("La persona ti ha chiesto di comportarti così: \(Prefs.style)")
        }
        return parts.joined(separator: " ")
    }

    /// Riduce la foto: meno attesa e meno costo.
    private static func prepare(_ photo: Data) throws -> Data {
        guard let image = UIImage(data: photo) else { throw AppError("Foto non leggibile.") }
        let scale = min(1, 1568 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format)
            .jpegData(withCompressionQuality: 0.8) { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
    }

    private static func error(status: Int, json: [String: Any]) -> AppError {
        let detail = (json["error"] as? [String: Any])?["message"] as? String ?? ""
        switch status {
        case 401: return AppError("Chiave API non valida.")
        case 429: return AppError("Troppe richieste. Riprova tra poco.")
        case 500...: return AppError("Il servizio di Claude non è disponibile. Riprova tra poco.")
        default: return AppError("Errore di Claude (\(status)). \(detail)")
        }
    }
}
