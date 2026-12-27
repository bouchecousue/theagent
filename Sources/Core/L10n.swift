import Foundation

enum L10n {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: .autoupdatingCurrent, arguments: arguments)
    }

    static func count(_ value: Int, singularKey: String, pluralKey: String) -> String {
        format(value == 1 ? singularKey : pluralKey, value)
    }

    static func diagnostic(_ value: String) -> String {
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

    static func networkName(_ value: String) -> String {
        guard value.hasPrefix("Réseau ") else { return value }
        return format("Réseau %@", String(value.dropFirst("Réseau ".count)))
    }

    private static func integer(in value: String, prefix: String, suffix: String) -> Int? {
        guard value.hasPrefix(prefix), value.hasSuffix(suffix) else { return nil }
        return Int(value.dropFirst(prefix.count).dropLast(suffix.count))
    }

    private static func enclosed(in value: String, prefix: String, suffix: String) -> String? {
        guard value.hasPrefix(prefix), value.hasSuffix(suffix) else { return nil }
        return String(value.dropFirst(prefix.count).dropLast(suffix.count))
    }
}
