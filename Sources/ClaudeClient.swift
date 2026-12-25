import Foundation
import UIKit

/// Manda domanda e foto a Claude. Per Swift non esiste un SDK ufficiale,
/// quindi si usa direttamente l'API HTTP.
@MainActor
final class ClaudeClient {
    private static let model = "claude-opus-5-6"
    private static let maxExchanges = 6
    private static let systemPrompt = """
        Sei un assistente vocale collegato a un paio di occhiali con fotocamera. \
        Ogni immagine mostra ciò che la persona sta guardando nel momento della domanda. \
        Rispondi in italiano, con una o tre frasi adatte a essere lette ad alta voce: \
        niente elenchi, simboli o formattazione. Se la domanda chiede più dettagli, dilungati. \
        Se l'immagine non è abbastanza chiara per rispondere, dillo e suggerisci come inquadrare meglio.
        """

    private var messages: [[String: Any]] = []

    func reset() { messages = [] }

    func ask(_ question: String, photo: Data, apiKey: String) async throws -> String {
        if messages.count >= Self.maxExchanges * 2 { reset() }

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
        let conversation = messages + [userMessage]

        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": 16000,
            "system": Self.systemPrompt,
            // Sforzo basso: a voce conta la rapidità.
            "output_config": ["effort": "low"],
            "fallbacks": "default",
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

        if json["stop_reason"] as? String == "refusal" {
            throw AppError("Claude non può rispondere a questa domanda.")
        }
        let content = json["content"] as? [[String: Any]] ?? []
        let answer = content
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw AppError("Claude non ha dato una risposta.") }

        // La risposta va conservata intera e senza modifiche per le domande successive.
        messages = conversation + [["role": "assistant", "content": content]]
        return answer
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
