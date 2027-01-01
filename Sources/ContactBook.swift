import Contacts
import Foundation

/// Cerca nella rubrica dell'iPhone il numero di una persona,
/// per aprire WhatsApp direttamente sulla sua chat.
enum ContactBook {
    private static let store = CNContactStore()

    private static var isDeclared: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSContactsUsageDescription") != nil
    }

    /// Chiede il permesso mentre l'app è sullo schermo.
    static func requestAccess() async -> Bool {
        guard Prefs.usesContacts, isDeclared else { return false }
        return (try? await store.requestAccess(for: .contacts)) == true
    }

    /// Restituisce nome completo e numero (solo cifre, con prefisso internazionale).
    static func find(_ name: String) async -> (name: String, phone: String)? {
        guard !name.isEmpty, await requestAccess() else { return nil }
        let keys = [
            CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
            CNContactPhoneticGivenNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey,
        ] as [CNKeyDescriptor]
        let predicate = CNContact.predicateForContacts(matchingName: name)
        var found = (try? store.unifiedContacts(matching: predicate, keysToFetch: keys)) ?? []
        if found.isEmpty {
            // Contatti salvati con un'emoji o una sigla: si cerca nel soprannome,
            // nel nome fonetico e nella società, dove si può scrivere il nome "a parole".
            let request = CNContactFetchRequest(keysToFetch: keys)
            try? store.enumerateContacts(with: request) { contact, _ in
                let extra = [contact.nickname, contact.phoneticGivenName, contact.organizationName]
                if extra.contains(where: { $0.localizedCaseInsensitiveContains(name) }) {
                    found.append(contact)
                }
            }
        }
        for contact in found {
            // Si preferisce il cellulare, se indicato.
            let numbers = contact.phoneNumbers.sorted { first, second in
                first.label == CNLabelPhoneNumberMobile && second.label != CNLabelPhoneNumberMobile
            }
            for number in numbers {
                guard let phone = international(number.value.stringValue) else { continue }
                let fullName = [contact.givenName, contact.familyName]
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                // Se il nome è solo un'emoji, a voce si usa quello detto dalla persona.
                let speakable = fullName.contains { $0.isLetter }
                return (speakable ? fullName : name, phone)
            }
        }
        return nil
    }

    /// WhatsApp vuole il numero con il prefisso del Paese e senza simboli.
    private static func international(_ raw: String) -> String? {
        let text = raw.trimmed
        var digits = text.filter { $0.isASCII && $0.isNumber }
        if text.hasPrefix("+") {
            // Già completo.
        } else if digits.hasPrefix("00") {
            digits.removeFirst(2)
        } else {
            // Numero scritto senza prefisso: si considera italiano.
            digits = "39" + digits
        }
        return digits.count >= 8 ? digits : nil
    }
}
