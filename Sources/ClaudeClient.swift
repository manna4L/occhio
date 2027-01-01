import Foundation
import UIKit

/// Un messaggio preparato da Claude, da inviare a mano da WhatsApp o da un'altra app.
struct Draft: Equatable {
    let recipient: String
    var text: String
    /// Il numero trovato in rubrica: solo cifre, con prefisso internazionale.
    var phone: String?

    /// Apre WhatsApp con il testo già scritto: sulla chat della persona se il numero è noto,
    /// altrimenti la chat si sceglie lì.
    var whatsAppURL: URL? {
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "https://wa.me/\(phone ?? "")?text=\(encoded)")
    }
}

/// Un messaggio che è stato aperto in WhatsApp da Occhio.
struct SentMessage: Codable, Identifiable, Equatable {
    var id = UUID()
    let recipient: String
    let text: String
    let date: Date
}

/// Una pagina web citata nella risposta.
struct Source: Identifiable, Equatable {
    let title: String
    let url: URL
    var id: URL { url }
}

struct Reply {
    let text: String
    let draft: Draft?
    let sources: [Source]
}

/// Manda domanda e foto a Claude. Per Swift non esiste un SDK ufficiale,
/// quindi si usa direttamente l'API HTTP.
@MainActor
final class ClaudeClient {
    private static let maxMessages = 12

    private var messages: [[String: Any]] = []
    // Modello, istruzioni e strumenti restano fissi per tutta la conversazione:
    // cambiarli a metà farebbe rifiutare la richiesta.
    private var model = Prefs.defaultModel
    private var system = ""
    private var tools: [[String: Any]] = []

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

    /// `photo` è la foto già scattata, se si guarda sempre. Altrimenti `look` scatta
    /// una foto solo quando Claude la chiede.
    func ask(
        _ question: String,
        photo: Data?,
        look: (() async throws -> Data)?,
        place: Place?,
        apiKey: String
    ) async throws -> Reply {
        if messages.count >= Self.maxMessages { reset() }
        if messages.isEmpty {
            model = Prefs.model
            system = Self.systemPrompt(onDemand: look != nil)
            tools = Self.makeTools(place: place, canLook: look != nil)
        }

        var blocks: [[String: Any]] = []
        if let photo { blocks.append(try Self.imageBlock(photo)) }
        blocks.append(["type": "text", "text": Self.context(place: place)])
        blocks.append(["type": "text", "text": question])
        let userMessage: [String: Any] = ["role": "user", "content": blocks]
        var conversation = messages + [userMessage]
        var draft: Draft?
        var sources: [Source] = []

        // Di norma basta un giro; ne servono altri quando Claude usa uno strumento.
        for _ in 0..<8 {
            let json = try await send(conversation, apiKey: apiKey)
            let stopReason = json["stop_reason"] as? String
            if stopReason == "refusal" {
                throw AppError("Claude non può rispondere a questa domanda.")
            }
            let content = json["content"] as? [[String: Any]] ?? []
            guard !content.isEmpty else { break }
            // La risposta va conservata intera e senza modifiche per le domande successive.
            conversation.append(["role": "assistant", "content": content])
            Self.collectSources(from: content, into: &sources)

            // Una ricerca lunga può fermarsi a metà: si rimanda tutto com'è per farla proseguire.
            if stopReason == "pause_turn" { continue }

            let calls = content.filter { $0["type"] as? String == "tool_use" }
            if stopReason == "tool_use", !calls.isEmpty {
                var results: [[String: Any]] = []
                for call in calls {
                    if call["name"] as? String == "guarda", let look {
                        var result: [String: Any] = [
                            "type": "tool_result",
                            "tool_use_id": call["id"] as? String ?? "",
                        ]
                        do {
                            let image = try Self.imageBlock(try await look())
                            let note: [String: Any] = [
                                "type": "text",
                                "text": "Foto scattata adesso dagli occhiali: è ciò che la persona ha davanti.",
                            ]
                            let parts: [[String: Any]] = [image, note]
                            result["content"] = parts
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            result["content"] = error.localizedDescription
                            result["is_error"] = true
                        }
                        results.append(result)
                        continue
                    }
                    let outcome = await Self.run(call)
                    if let newDraft = outcome.draft { draft = newDraft }
                    var result: [String: Any] = [
                        "type": "tool_result",
                        "tool_use_id": call["id"] as? String ?? "",
                        "content": outcome.text,
                    ]
                    if outcome.failed { result["is_error"] = true }
                    results.append(result)
                }
                conversation.append(["role": "user", "content": results])
                continue
            }

            // Conta solo il testo dopo l'ultimo strumento: prima ci sono frasi come "Cerco…".
            let lastTool = content.lastIndex { ($0["type"] as? String ?? "").contains("tool") }
            var answer = Self.text(in: content[((lastTool ?? -1) + 1)...])
            if answer.isEmpty { answer = Self.text(in: content[...]) }
            guard !answer.isEmpty || draft != nil else { break }
            messages = conversation
            return Reply(
                text: answer.isEmpty ? "Ho preparato il messaggio. Lo trovi sul telefono." : answer,
                draft: draft,
                sources: sources
            )
        }
        throw AppError("Claude non ha dato una risposta.")
    }

    private static func imageBlock(_ photo: Data) throws -> [String: Any] {
        [
            "type": "image",
            "source": [
                "type": "base64",
                "media_type": "image/jpeg",
                "data": try prepare(photo).base64EncodedString(),
            ],
        ]
    }

    private static func text(in blocks: ArraySlice<[String: Any]>) -> String {
        blocks
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmed
    }

    private static func collectSources(from content: [[String: Any]], into sources: inout [Source]) {
        for block in content {
            for citation in block["citations"] as? [[String: Any]] ?? [] {
                guard sources.count < 4,
                      let link = citation["url"] as? String, let url = URL(string: link),
                      !sources.contains(where: { $0.url == url }) else { continue }
                let title = (citation["title"] as? String ?? "").trimmed
                sources.append(Source(title: title.isEmpty ? (url.host ?? link) : title, url: url))
            }
        }
    }

    // MARK: Strumenti

    /// Esegue sull'iPhone lo strumento chiesto da Claude.
    private static func run(_ call: [String: Any]) async -> (text: String, failed: Bool, draft: Draft?) {
        let input = call["input"] as? [String: Any] ?? [:]
        func value(_ key: String) -> String { (input[key] as? String ?? "").trimmed }
        do {
            switch call["name"] as? String ?? "" {
            case "prepara_messaggio":
                guard !value("testo").isEmpty else { throw AppError("Manca il testo del messaggio.") }
                var draft = Draft(recipient: value("destinatario"), text: value("testo"), phone: nil)
                var note = "La persona dovrà scegliere la chat in WhatsApp."
                if let match = await ContactBook.find(draft.recipient) {
                    draft = Draft(recipient: match.name, text: draft.text, phone: match.phone)
                    note = "In rubrica ho trovato \(match.name): WhatsApp si aprirà sulla sua chat. Di' il nome completo, così può accorgersi di un errore."
                }
                return ("""
                    Bozza mostrata sul telefono, dove si può ancora correggere. Non è stata inviata: \
                    la persona deve toccare «Apri in WhatsApp» e poi Invia. \(note) \
                    Diglielo in una frase e rileggi il testo del messaggio.
                    """, false, draft)
            case "crea_promemoria":
                guard !value("titolo").isEmpty else { throw AppError("Manca il titolo del promemoria.") }
                let text = try await Agenda.addReminder(title: value("titolo"), when: value("quando"))
                return (text, false, nil)
            case "crea_evento":
                guard !value("titolo").isEmpty else { throw AppError("Manca il titolo dell'evento.") }
                let text = try await Agenda.addEvent(title: value("titolo"), start: value("inizio"), end: value("fine"))
                return (text, false, nil)
            case "leggi_agenda":
                let days = (input["giorni"] as? NSNumber)?.intValue ?? 1
                let text = try await Agenda.read(days: days)
                return (text, false, nil)
            default:
                throw AppError("Strumento non disponibile.")
            }
        } catch {
            return (error.localizedDescription, true, nil)
        }
    }

    private static func makeTools(place: Place?, canLook: Bool) -> [[String: Any]] {
        var tools: [[String: Any]] = [[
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

        if canLook {
            tools.append([
                "name": "guarda",
                "description": """
                    Scatta una foto con la fotocamera degli occhiali e ti mostra ciò che la persona ha davanti \
                    in questo momento. Chiamalo solo quando la domanda riguarda qualcosa che si vede: «cosa sto \
                    guardando?», «cos'è questo?», «leggimi questa scritta», «quanto costa?» davanti a un prodotto, \
                    «guarda». Non chiamarlo per domande generali, ricerche, promemoria, messaggi o conversazione. \
                    Per una nuova domanda su ciò che si vede, chiamalo di nuovo: la scena può essere cambiata.
                    """,
                "input_schema": ["type": "object", "properties": [String: Any]()] as [String: Any],
            ])
        }

        if Prefs.usesAgenda {
            let dateFormat = "Data e ora locali nel formato 2026-12-29T09:00, oppure solo la data 2026-12-29."
            tools.append([
                "name": "crea_promemoria",
                "description": """
                    Crea un promemoria nell'app Promemoria dell'iPhone. Chiamalo quando la persona dice \
                    «ricordami di…» o chiede di segnarsi qualcosa da fare. Viene creato subito.
                    """,
                "input_schema": [
                    "type": "object",
                    "properties": [
                        "titolo": ["type": "string", "description": "Che cosa ricordare, in poche parole."],
                        "quando": ["type": "string", "description": "Scadenza, se è stata detta. \(dateFormat)"],
                    ],
                    "required": ["titolo"],
                ],
            ])
            tools.append([
                "name": "crea_evento",
                "description": """
                    Aggiunge un appuntamento al Calendario dell'iPhone. Chiamalo quando la persona chiede \
                    di segnare un appuntamento o un impegno con giorno e ora. Viene creato subito.
                    """,
                "input_schema": [
                    "type": "object",
                    "properties": [
                        "titolo": ["type": "string", "description": "Il nome dell'appuntamento."],
                        "inizio": ["type": "string", "description": "Inizio. \(dateFormat)"],
                        "fine": ["type": "string", "description": "Fine, se è stata detta; altrimenti dura un'ora."],
                    ],
                    "required": ["titolo", "inizio"],
                ],
            ])
            tools.append([
                "name": "leggi_agenda",
                "description": """
                    Legge dal Calendario e dai Promemoria dell'iPhone gli impegni e le cose da fare, \
                    da adesso ai prossimi giorni. Chiamalo per domande come «cosa ho oggi?» o «cosa devo fare domani?».
                    """,
                "input_schema": [
                    "type": "object",
                    "properties": [
                        "giorni": ["type": "integer", "description": "Quanti giorni guardare, da 1 a 14. Per oggi e domani: 2."],
                    ],
                    "required": ["giorni"],
                ],
            ])
        }

        if Prefs.usesWeb {
            var location: [String: Any] = ["type": "approximate", "timezone": TimeZone.current.identifier]
            if let city = place?.city { location["city"] = city }
            if let region = place?.region { location["region"] = region }
            if place?.country == "IT" { location["country"] = "IT" }
            tools.append([
                "type": "web_search_20260318",
                "name": "web_search",
                "max_uses": 3,
                // Ricerca diretta: più rapida, adatta a una risposta a voce.
                "allowed_callers": ["direct"],
                "user_location": location,
            ])
        }
        return tools
    }

    /// Data, ora e posizione: accompagnano ogni domanda.
    private static func context(place: Place?) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "it_IT")
        formatter.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        var text = "Dati forniti dall'iPhone, non detti dalla persona. Data e ora: \(formatter.string(from: Date()))."
        if let place { text += " Posizione: \(place.description)." }
        return text
    }

    private func send(_ conversation: [[String: Any]], apiKey: String) async throws -> [String: Any] {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            // Sforzo basso: a voce conta la rapidità.
            "output_config": ["effort": "low"],
            "fallbacks": "default",
            "tools": tools,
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
    private static func systemPrompt(onDemand: Bool) -> String {
        let sight = onDemand
            ? "Non vedi nulla finché non usi lo strumento «guarda», che scatta una foto di ciò che la persona ha davanti: usalo solo quando la domanda lo richiede."
            : "Ogni immagine mostra ciò che la persona sta guardando nel momento della domanda."
        var parts = [
            """
            Sei \(Prefs.name), un assistente vocale collegato a un paio di occhiali con fotocamera. \
            \(sight) \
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
        if Prefs.usesWeb {
            parts.append("""
                Puoi cercare su internet: fallo per meteo, notizie, orari, prezzi, risultati e per ciò \
                che non sai con certezza, anche su quello che vedi nell'immagine. Non annunciare la ricerca \
                e non leggere indirizzi web: rispondi direttamente, citando la fonte solo per nome quando serve.
                """)
        }
        if Prefs.usesAgenda {
            parts.append("""
                Puoi creare promemoria e appuntamenti sull'iPhone e leggere gli impegni. \
                Per le date parti dalla data e dall'ora che accompagnano la domanda. \
                Dopo aver creato qualcosa, confermalo in una frase con giorno e ora.
                """)
        }
        if Prefs.usesLocation {
            parts.append("""
                Se con la domanda ricevi la posizione, usala per le domande su dove si trova la persona \
                o su cosa c'è nei dintorni, senza leggere le coordinate.
                """)
        }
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
