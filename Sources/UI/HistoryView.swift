import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedNetworkID = "all"

    private var networkGroups: [NetworkHistoryGroup] {
        Dictionary(grouping: model.archive.snapshots) { $0.networkIdentity?.id ?? "legacy" }
            .map { id, snapshots in
                let identity = snapshots.compactMap(\.networkIdentity).last
                return NetworkHistoryGroup(
                    id: id,
                    name: identity.map { L10n.networkName($0.displayName) } ?? L10n.text("Mesures précédentes"),
                    connection: identity?.connectionSummary ?? snapshots.last?.interface.kind ?? L10n.text("Connexion non identifiée"),
                    snapshots: snapshots.sorted { $0.capturedAt > $1.capturedAt }
                )
            }
            .sorted { ($0.snapshots.first?.capturedAt ?? .distantPast) > ($1.snapshots.first?.capturedAt ?? .distantPast) }
    }

    private var visibleGroups: [NetworkHistoryGroup] {
        selectedNetworkID == "all" ? networkGroups : networkGroups.filter { $0.id == selectedNetworkID }
    }

    private var internetSeries: [Double] {
        visibleGroups
            .flatMap(\.snapshots)
            .sorted { $0.capturedAt < $1.capturedAt }
            .suffix(80)
            .compactMap(\.internet.latencyMilliseconds)
    }

    var body: some View {
        VStack(spacing: 0) {
            if internetSeries.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Latence HTTPS récente").font(.headline)
                        Spacer()
                        Picker("Réseau", selection: $selectedNetworkID) {
                            Text("Tous les réseaux").tag("all")
                            ForEach(networkGroups) { group in
                                Text(group.name).tag(group.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 240)
                        Text(L10n.count(internetSeries.count, singularKey: "%d mesure", pluralKey: "%d mesures"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Sparkline(values: internetSeries)
                        .stroke(.blue.gradient, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .frame(height: 74)
                        .accessibilityLabel("Évolution récente de la latence HTTPS")
                }
                .padding(20)
                Divider()
            }

            List {
                ForEach(visibleGroups) { group in
                    Section {
                        ForEach(group.snapshots) { snapshot in
                            HStack(spacing: 16) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(snapshot.capturedAt, format: .dateTime.day().month().hour().minute().second())
                                        .font(.body.monospacedDigit().weight(.medium))
                                    Text(snapshot.networkIdentity?.connectionSummary ?? snapshot.interface.kind)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                ProbeCell(title: "LAN", probe: snapshot.gateway)
                                ProbeCell(title: "DNS", probe: snapshot.dns)
                                ProbeCell(title: "HTTPS", probe: snapshot.internet)
                            }
                            .padding(.vertical, 4)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name)
                            Text(group.connection).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if networkGroups.isEmpty {
                    ContentUnavailableView("Aucune mesure", systemImage: "clock", description: Text("La première mesure apparaîtra ici."))
                }
            }
        }
        .navigationTitle("Chronologie locale")
    }
}

private struct NetworkHistoryGroup: Identifiable {
    let id: String
    let name: String
    let connection: String
    let snapshots: [NetworkSnapshot]
}

private struct ProbeCell: View {
    let title: String
    let probe: ProbeObservation

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            if let latency = probe.latencyMilliseconds {
                Text("\(Int(latency.rounded())) ms").font(.callout.monospacedDigit())
            } else {
                Text(probe.state == .failed ? L10n.text("Échec") : "—").font(.callout).foregroundStyle(probe.state == .failed ? .red : .secondary)
            }
        }
        .frame(width: 72, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}
