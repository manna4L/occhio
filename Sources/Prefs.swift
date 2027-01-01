import AVFoundation
import SwiftUI

/// Una scelta mostrata nelle Impostazioni.
struct Choice: Identifiable {
    let id: String
    let label: String
}

/// Preferenze scelte nelle Impostazioni, salvate sull'iPhone.
/// Le schermate le modificano con @AppStorage; il resto dell'app le legge da qui.
enum Prefs {
    static let voiceKey = "voce"
    static let rateKey = "velocita"
    static let detailKey = "dettaglio"
    static let nameKey = "nome"
    static let styleKey = "stile"
    static let modelKey = "modello"
    static let accentKey = "colore"
    static let autoStartKey = "avvioAutomatico"
    static let webKey = "ricercaInternet"
    static let agendaKey = "promemoriaCalendario"
    static let locationKey = "posizione"
    static let contactsKey = "rubrica"
    static let lookKey = "guardaSempre"
    static let sentKey = "messaggiAperti"

    private static func flag(_ key: String) -> Bool {
        store.object(forKey: key) as? Bool ?? true
    }

    static var usesWeb: Bool { flag(webKey) }
    static var usesAgenda: Bool { flag(agendaKey) }
    static var usesLocation: Bool { flag(locationKey) }
    static var usesContacts: Bool { flag(contactsKey) }
    /// Falso (predefinito): la foto si scatta solo quando la domanda lo richiede.
    static var looksAlways: Bool { store.bool(forKey: lookKey) }

    static let defaultRate = 0.5
    static let defaultDetail = "dettagliate"
    static let defaultName = "Claude"
    static let defaultModel = "claude-opus-5-6"
    static let defaultAccent = "arancio"

    static let details = [
        Choice(id: "brevi", label: "Brevi"),
        Choice(id: "normali", label: "Normali"),
        Choice(id: "dettagliate", label: "Ricche"),
    ]

    static let models = [
        Choice(id: "claude-opus-5-6", label: "Più intelligente"),
        Choice(id: "claude-sonnet-5-6", label: "Più veloce ed economico"),
    ]

    static let accents = [
        Choice(id: "arancio", label: "Arancio"),
        Choice(id: "blu", label: "Blu"),
        Choice(id: "verde", label: "Verde"),
        Choice(id: "viola", label: "Viola"),
        Choice(id: "rosa", label: "Rosa"),
    ]

    private static var store: UserDefaults { UserDefaults.standard }

    /// Il nome con cui si chiama l'assistente: "Ehi <nome>".
    static var name: String {
        let name = (store.string(forKey: nameKey) ?? "").trimmed
        return name.isEmpty ? defaultName : name
    }

    static var detail: String {
        store.string(forKey: detailKey) ?? defaultDetail
    }

    /// Indicazioni libere sul carattere dell'assistente.
    static var style: String {
        (store.string(forKey: styleKey) ?? "").trimmed
    }

    static var model: String {
        let saved = store.string(forKey: modelKey) ?? defaultModel
        return models.contains { $0.id == saved } ? saved : defaultModel
    }

    static var rate: Float {
        Float(store.object(forKey: rateKey) as? Double ?? defaultRate)
    }

    static var voice: AVSpeechSynthesisVoice? {
        if let id = store.string(forKey: voiceKey), !id.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: id) {
            return voice
        }
        // Senza una scelta si usa la voce italiana migliore tra quelle installate.
        return italianVoices.first ?? AVSpeechSynthesisVoice(language: "it-IT")
    }

    /// Le voci italiane installate sull'iPhone, prima le migliori.
    static var italianVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("it") }
            .sorted { first, second in
                if first.quality.rawValue != second.quality.rawValue {
                    return first.quality.rawValue > second.quality.rawValue
                }
                // A parità di qualità, Emma viene prima.
                let firstIsEmma = first.name.hasPrefix("Emma")
                if firstIsEmma != second.name.hasPrefix("Emma") { return firstIsEmma }
                return first.name < second.name
            }
    }

    static func label(for voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return "\(voice.name) (premium)"
        case .enhanced: return "\(voice.name) (migliorata)"
        default: return voice.name
        }
    }

    static func accent(_ id: String) -> Color {
        switch id {
        case "blu": return Color(red: 0.25, green: 0.55, blue: 0.98)
        case "verde": return Color(red: 0.20, green: 0.72, blue: 0.50)
        case "viola": return Color(red: 0.58, green: 0.42, blue: 0.95)
        case "rosa": return Color(red: 0.93, green: 0.36, blue: 0.60)
        default: return Color(red: 0.85, green: 0.47, blue: 0.34)
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
