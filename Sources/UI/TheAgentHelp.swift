import SwiftUI

/// The help window works without a running monitor or an internet connection.
struct TheAgentHelpView: View {
    static var title: String { helpText("title") }

    @State private var selection: String? = "start"
    @State private var query = ""

    private var results: [HelpTopic] {
        let term = normalized(query)
        guard !term.isEmpty else { return HelpTopic.all }
        return HelpTopic.all.filter { normalized($0.searchText).localizedStandardContains(term) }
    }

    private func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "‑", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    var body: some View {
        let topics = results
        HSplitView {
            VStack(spacing: 8) {
                TextField(helpText("search"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding([.top, .horizontal], 12)
                List(topics, selection: $selection) { topic in
                    Label(topic.title, systemImage: topic.symbol)
                        .padding(.vertical, 4)
                        .tag(topic.id)
                }
                .listStyle(.sidebar)
                .accessibilityLabel(helpText("topics"))
            }
            .frame(minWidth: 216, idealWidth: 236, maxWidth: 300)

            if let topic = topics.first(where: { $0.id == selection }) ?? topics.first {
                article(topic).id(topic.id)
            } else {
                ContentUnavailableView.search(text: query)
                    .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: query) { _, _ in
            if !topics.contains(where: { $0.id == selection }) {
                selection = topics.first?.id
            }
        }
        .frame(minWidth: 690, minHeight: 420)
        .navigationTitle(Self.title)
    }

    private func article(_ topic: HelpTopic) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label(topic.title, systemImage: topic.symbol)
                    .font(.title.weight(.semibold))
                    .labelStyle(.titleAndIcon)
                    .accessibilityAddTraits(.isHeader)
                Text(topic.intro)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                ForEach(topic.sections, id: \.self) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(helpText(section + ".title"))
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(helpText(section + ".body"))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if topic.id == "more" {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(HelpTopic.links, id: \.key) { link in
                            Link(destination: link.url) {
                                Label(helpText(link.key), systemImage: "arrow.up.right.square")
                            }
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: 700, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
    }
}

private func helpText(_ key: String) -> String {
    NSLocalizedString(key, tableName: "Help", bundle: .main, comment: "")
}

private struct HelpTopic: Identifiable {
    let id: String
    let symbol: String
    let sections: [String]
    var title: String { helpText(id + ".title") }
    var intro: String { helpText(id + ".intro") }
    var searchText: String {
        let detail = sections.flatMap { [helpText($0 + ".title"), helpText($0 + ".body")] }
        let resources = id == "more" ? Self.links.map { helpText($0.key) } : []
        return ([title, intro] + detail + resources).joined(separator: " ")
    }

    static let all = [
        HelpTopic(id: "start", symbol: "play.circle", sections: ["launch", "setup", "monitor"]),
        HelpTopic(id: "call", symbol: "video", sections: ["report", "check", "compare"]),
        HelpTopic(id: "diagnosis", symbol: "gauge.with.dots.needle.50percent", sections: ["score", "local", "remote", "limits"]),
        HelpTopic(id: "share", symbol: "square.and.arrow.up", sections: ["timeline", "record", "send"]),
        HelpTopic(id: "privacy", symbol: "hand.raised", sections: ["permissions", "connections", "history"]),
        HelpTopic(id: "fix", symbol: "wrench.and.screwdriver", sections: ["noData", "noWiFi", "noPing", "ethernet"]),
        HelpTopic(id: "more", symbol: "book", sections: ["language", "updates", "contribute"])
    ]

    private static let english = Bundle.main.preferredLocalizations.first == "en"
    static let links = [
        (key: "github", url: URL(string: "https://github.com/bouchecousue/theagent" + (english ? "/blob/main/README.en.md" : ""))!),
        (key: "release", url: URL(string: "https://github.com/bouchecousue/theagent/releases/latest")!),
        (key: "jamf", url: URL(string: "https://github.com/bouchecousue/theagent/wiki/Jamf-Pro" + (english ? "-EN" : ""))!)
    ]
}
