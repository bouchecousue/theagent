import Foundation
import XCTest
@testable import TheAgent

final class LocalizationTests: XCTestCase {
    private func catalog(_ name: String, _ language: String) throws -> [String: String] {
        let resources = try XCTUnwrap(Bundle.main.resourceURL)
        let url = resources.appending(path: "\(language).lproj/\(name).strings")
        let contents = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(contents as? [String: String])
    }

    func testMainBundleFollowsLanguagePreferences() {
        let available = Bundle.main.localizations
        XCTAssertEqual(Bundle.preferredLocalizations(from: available, forPreferences: ["fr-CA", "en"]).first, "fr")
        XCTAssertEqual(Bundle.preferredLocalizations(from: available, forPreferences: ["en-GB", "fr"]).first, "en")
        XCTAssertEqual(Bundle.preferredLocalizations(from: available, forPreferences: ["es", "en-US"]).first, "en")
    }

    func testAllInterfaceAndPrivacyKeysHaveBothTranslations() throws {
        let tokens = try NSRegularExpression(pattern: "%[@d%]")
        func placeholders(_ text: String) -> [String] {
            let range = NSRange(text.startIndex..., in: text)
            return tokens.matches(in: text, range: range).map { (text as NSString).substring(with: $0.range) }
        }
        for name in ["Localizable", "InfoPlist", "Help"] {
            let french = try catalog(name, "fr")
            let english = try catalog(name, "en")
            XCTAssertFalse(french.isEmpty)
            XCTAssertEqual(Set(french.keys), Set(english.keys))
            for (key, value) in french {
                let translation = try XCTUnwrap(english[key])
                XCTAssertFalse(value.isEmpty || translation.isEmpty, key)
                XCTAssertEqual(placeholders(value), placeholders(translation), key)
            }
        }
        let english = try catalog("Localizable", "en")
        XCTAssertEqual(english["Mon Internet va mal"], "My Internet Is Acting Up")
        XCTAssertEqual(english["Non disponible"], "Not available")
        XCTAssertEqual(english["HTTPS externe"], "External HTTPS")
        XCTAssertEqual(english["Liaison Wi‑Fi probablement responsable"], "Wi-Fi Connection Is the Likely Cause")
    }

    func testHelpUsesTheActiveLanguageAndHasContentForEveryTopic() throws {
        let english = Bundle.main.preferredLocalizations.first == "en"
        XCTAssertEqual(TheAgentHelpView.title, english ? "TheAgent Help" : "Aide de TheAgent")
        let strings = try catalog("Help", english ? "en" : "fr")
        for topic in ["start", "call", "diagnosis", "share", "privacy", "fix", "more"] {
            XCTAssertNotNil(strings[topic + ".title"])
            XCTAssertNotNil(strings[topic + ".intro"])
        }
        let report = try XCTUnwrap(strings["report.body"])
        XCTAssertTrue(report.contains(L10n.text("Mon Internet va mal")))
        let updates = try XCTUnwrap(strings["updates.body"])
        XCTAssertTrue(updates.contains(L10n.text("Rechercher des mises à jour…")))
        XCTAssertTrue(updates.contains(L10n.text("Données et confidentialité")))
    }

    func testRecordedDiagnosticsAreTranslatedWhenViewed() {
        let english = Bundle.main.preferredLocalizations.first == "en"
        XCTAssertEqual(L10n.diagnostic("1/3 sondes"), english ? "1/3 probes" : "1/3 sondes")
        XCTAssertEqual(L10n.diagnostic("Médiane récente : 42 ms"),
                       english ? "Recent median: 42 ms" : "Médiane récente : 42 ms")
        XCTAssertEqual(L10n.diagnostic("critical"), english ? "Critical" : "Critique")
        XCTAssertEqual(L10n.diagnostic("110 ms"), "110 ms")
    }

    func testNetworkNamesRespectSSIDAndTranslateOnlyGeneratedNames() {
        func network(_ name: String, kind: String, ssid: String?) -> NetworkIdentityObservation {
            NetworkIdentityObservation(
                id: "local", displayName: name, connectionKind: kind, interfaceName: "en0",
                localMAC: nil, wifiSSID: ssid, wifiBSSID: nil, wifiVendor: nil,
                gatewayAddress: nil, gatewayMAC: nil, gatewayVendor: nil, neighbors: [], observedAt: Date()
            )
        }
        let wifi = network("Réseau Wi‑Fi", kind: "Wi‑Fi", ssid: "Réseau Wi‑Fi")
        XCTAssertEqual(wifi.localizedDisplayName, "Réseau Wi‑Fi")
        let cellular = network("Réseau Cellulaire · 192.0.2.0/24", kind: "Cellulaire", ssid: nil)
        let english = Bundle.main.preferredLocalizations.first == "en"
        XCTAssertEqual(cellular.localizedDisplayName, english ? "Cellular Network · 192.0.2.0/24" : cellular.displayName)
        XCTAssertEqual(cellular.connectionSummary, english ? "Cellular · en0" : "Cellulaire · en0")
    }
}
