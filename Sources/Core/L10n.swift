import Foundation

enum L10n {
    static func text(_ key: String) -> String {
        DiagnosticStrings.current.text(key)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: .autoupdatingCurrent, arguments: arguments)
    }

    static func count(_ value: Int, singularKey: String, pluralKey: String) -> String {
        format(value == 1 ? singularKey : pluralKey, value)
    }

    static func diagnostic(_ value: String) -> String {
        DiagnosticStrings.current.diagnostic(value)
    }
}

/// Stored diagnostics use the original French messages as lookup keys.
/// The UI follows the app language. Support exports use the English catalog.
struct DiagnosticStrings {
    let bundle: Bundle
    let locale: Locale

    static let current = DiagnosticStrings(bundle: .main, locale: .autoupdatingCurrent)

    func text(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: locale, arguments: arguments)
    }

    func diagnostic(_ value: String) -> String {
        // The original single-packet probe included the gateway in the message.
        if value.hasPrefix("ICMP vers ") {
            return format("ICMP vers %@", String(value.dropFirst("ICMP vers ".count)))
        }
        if let number = integer(in: value, prefix: "Médiane récente : ", suffix: " ms") {
            return format("Médiane récente : %d ms", number)
        }
        if let number = integer(in: value, prefix: "Baseline locale : ", suffix: " ms") {
            return format("Baseline locale : %d ms", number)
        }
        if let number = integer(in: value, prefix: "", suffix: "/3 sondes") {
            return format("%d/3 sondes", number)
        }
        if let interface = enclosed(in: value, prefix: "macOS n’autorise pas encore l’écoute passive sur ", suffix: ".") {
            return format("macOS n’autorise pas encore l’écoute passive sur %@.", interface)
        }
        if let interface = enclosed(in: value, prefix: "La collecte LLDP/CDP n’a pas pu démarrer sur ", suffix: ".") {
            return format("La collecte LLDP/CDP n’a pas pu démarrer sur %@.", interface)
        }
        if let interface = enclosed(in: value, prefix: "Aucune annonce LLDP/CDP reçue pendant cette fenêtre sur ", suffix: ".") {
            return format("Aucune annonce LLDP/CDP reçue pendant cette fenêtre sur %@.", interface)
        }
        return text(value)
    }

    private func integer(in value: String, prefix: String, suffix: String) -> Int? {
        guard value.hasPrefix(prefix), value.hasSuffix(suffix) else { return nil }
        return Int(value.dropFirst(prefix.count).dropLast(suffix.count))
    }

    private func enclosed(in value: String, prefix: String, suffix: String) -> String? {
        guard value.hasPrefix(prefix), value.hasSuffix(suffix) else { return nil }
        return String(value.dropFirst(prefix.count).dropLast(suffix.count))
    }
}
