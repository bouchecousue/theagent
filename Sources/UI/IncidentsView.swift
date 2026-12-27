import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct IncidentsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedIncidentID: UUID?

    private var incidents: [IncidentRecord] {
        model.archive.incidents.sorted { $0.startedAt > $1.startedAt }
    }

    var body: some View {
        Group {
            if incidents.isEmpty {
                emptyState
            } else {
                incidentBrowser
            }
        }
        .navigationTitle("Incidents")
        .onAppear { selectRequestedOrFirst() }
        .onChange(of: model.revealedIncidentID) { _, _ in selectRequestedOrFirst() }
        .onChange(of: incidents.map(\.id)) { _, _ in selectRequestedOrFirst() }
    }

    private var incidentBrowser: some View {
        HSplitView {
            List(selection: $selectedIncidentID) {
                ForEach(incidents) { incident in
                    IncidentRow(incident: incident)
                        .tag(incident.id)
                }
            }
            .frame(minWidth: 280, idealWidth: 330, maxWidth: 380)

            Group {
                if let incident = selectedIncident {
                    IncidentDetailView(incident: incident)
                        .id(incident.id)
                        .environmentObject(model)
                } else {
                    ContentUnavailableView(
                        "Sélectionnez un incident",
                        systemImage: "waveform.path.ecg",
                        description: Text("Ses mesures, son diagnostic et son partage apparaîtront ici.")
                    )
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Aucun incident", systemImage: "waveform.path.ecg")
        } description: {
            Text("Cliquez sur « Mon Internet va mal » au moment où vous ressentez une dégradation.")
        } actions: {
            Button("Mon Internet va mal") {
                Task { await model.toggleIncident() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var selectedIncident: IncidentRecord? {
        guard let selectedIncidentID else { return nil }
        return incidents.first { $0.id == selectedIncidentID }
    }

    private func selectRequestedOrFirst() {
        if let requested = model.revealedIncidentID,
           incidents.contains(where: { $0.id == requested }) {
            selectedIncidentID = requested
            model.revealedIncidentID = nil
        } else if selectedIncidentID == nil || !incidents.contains(where: { $0.id == selectedIncidentID }) {
            selectedIncidentID = incidents.first?.id
        }
    }
}

private struct IncidentRow: View {
    let incident: IncidentRecord

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: incident.isActive ? "record.circle" : "checkmark.seal")
                .font(.title3)
                .foregroundStyle(incident.isActive ? .red : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text(incident.isActive ? "Capture en cours" : incident.finalAssessment?.incidentFinding.title ?? "Incident enregistré"))
                    .font(.headline)
                    .lineLimit(2)
                Text(incident.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                Text(L10n.count(incident.snapshotIDs.count, singularKey: "%d mesure", pluralKey: "%d mesures"))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct IncidentDetailView: View {
    @EnvironmentObject private var model: AppModel
    let incident: IncidentRecord
    @State private var showsShareSheet = false

    private var measurements: [NetworkSnapshot] {
        let ids = Set(incident.snapshotIDs)
        return model.archive.snapshots
            .filter { ids.contains($0.id) }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    private var networks: [NetworkIdentityObservation] {
        var identities: [String: NetworkIdentityObservation] = [:]
        for identity in measurements.compactMap(\.networkIdentity) {
            // During one incident, enrichment can arrive a few seconds after the
            // first sample (for example when ARP learns the gateway MAC). Keep
            // those samples together and retain the richest, latest identity.
            let incidentNetworkKey = [
                identity.connectionKind,
                identity.wifiSSID,
                identity.gatewayAddress,
            ].compactMap { $0 }.joined(separator: "|")
            identities[incidentNetworkKey.isEmpty ? identity.id : incidentNetworkKey] = identity
        }
        return identities.values.sorted { $0.displayName < $1.displayName }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !networks.isEmpty { networkSection }
                measurementsSection
                if let assessment = incident.finalAssessment { assessmentSection(assessment) }
            }
            .padding(24)
        }
        .sheet(isPresented: $showsShareSheet) {
            IncidentShareSheet(incident: incident, measurements: measurements) { incidentID in
                try await model.incidentJSON(incidentID: incidentID)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(incident.isActive
                    ? L10n.text("Capture d’incident en cours")
                    : L10n.format("Incident du %@", incident.startedAt.formatted(date: .abbreviated, time: .shortened)))
                    .font(.title2.weight(.semibold))
                Text(intervalText).foregroundStyle(.secondary)
                if let assessment = incident.finalAssessment { HealthPill(level: assessment.level) }
            }
            Spacer()
            if incident.isActive {
                Button("Terminer la capture d’incident") {
                    Task { await model.finishIncident(navigate: true) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    showsShareSheet = true
                } label: {
                    Label("Partager…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var networkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(networks.count == 1 ? "Réseau identifié" : "Réseaux traversés pendant l’incident"))
                .font(.headline)
            ForEach(networks) { network in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(network.localizedDisplayName, systemImage: network.connectionKind == "Wi‑Fi" ? "wifi" : "cable.connector")
                            .font(.body.weight(.semibold))
                        Spacer()
                        Text(network.connectionSummary).font(.caption).foregroundStyle(.secondary)
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 180), spacing: 20)],
                        alignment: .leading,
                        spacing: 10
                    ) {
                        if let mac = network.gatewayMAC {
                            MetricText(value: mac, label: network.gatewayVendor ?? L10n.text("MAC passerelle"))
                        }
                        if let bssid = network.wifiBSSID {
                            MetricText(value: bssid, label: network.wifiVendor ?? L10n.text("MAC Wi‑Fi"))
                        }
                        if let neighbor = network.neighbors.first {
                            MetricText(
                                value: neighbor.systemName ?? neighbor.chassisID ?? L10n.text("Voisin direct"),
                                label: "\(neighbor.discoveryProtocol.rawValue)\(neighbor.portID.map { " · \($0)" } ?? "")"
                            )
                        }
                    }
                }
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var measurementsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mesures enregistrées").font(.headline)
                Spacer()
                Text(L10n.count(measurements.count, singularKey: "%d échantillon", pluralKey: "%d échantillons"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Table(measurements) {
                TableColumn("Heure") { snapshot in
                    Text(snapshot.capturedAt, format: .dateTime.hour().minute().second()).monospacedDigit()
                }
                TableColumn("Connexion") { snapshot in
                    Text(snapshot.networkIdentity?.connectionSummary ?? snapshot.interface.localizedKind)
                }
                TableColumn("Passerelle") { snapshot in ProbeValue(probe: snapshot.gateway) }
                TableColumn("DNS") { snapshot in ProbeValue(probe: snapshot.dns) }
                TableColumn("HTTPS") { snapshot in ProbeValue(probe: snapshot.internet) }
            }
            .frame(minHeight: 190, idealHeight: 250)
        }
    }

    private func assessmentSection(_ assessment: HealthAssessment) -> some View {
        let conclusion = assessment.incidentFinding
        return VStack(alignment: .leading, spacing: 12) {
            Text("Conclusion au moment de la clôture").font(.headline)
            if assessment.level != .unknown {
                Text(L10n.format("Santé réseau %d sur 100, %@", assessment.score, assessment.level.label))
                    .font(.callout.weight(.medium).monospacedDigit())
                ScoreDeductions(assessment: assessment)
            }
            if let reference = assessment.gatewayReferenceMilliseconds {
                Text(L10n.format("RTT habituel de la passerelle à la clôture · %@", GatewayPingReadout.milliseconds(reference)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(L10n.text(conclusion.title)).font(.title3.weight(.semibold))
            Text(L10n.text(conclusion.explanation)).foregroundStyle(.secondary)
            ForEach(conclusion.evidence) { evidence in
                HStack(alignment: .top) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text("\(L10n.text(evidence.label)) · \(L10n.diagnostic(evidence.value))").fontWeight(.medium)
                        Text(L10n.diagnostic(evidence.interpretation)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private var intervalText: String {
        let end = incident.endedAt ?? Date()
        let interval = "\(incident.startedAt.formatted(date: .omitted, time: .standard)) → \(end.formatted(date: .omitted, time: .standard))"
        return "\(interval) · \(L10n.count(incident.snapshotIDs.count, singularKey: "%d mesure", pluralKey: "%d mesures"))"
    }
}

struct IncidentShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var confirmation: String?
    @State private var errorMessage: String?

    private let incident: IncidentRecord
    private let summary: String
    private let loadJSON: @MainActor (UUID) async throws -> Data

    init(
        incident: IncidentRecord,
        measurements: [NetworkSnapshot],
        loadJSON: @escaping @MainActor (UUID) async throws -> Data
    ) {
        self.incident = incident
        self.summary = IncidentReport.text(incident: incident, measurements: measurements)
        self.loadJSON = loadJSON
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "doc.text")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 42, height: 42)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Partager l’incident")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Relisez le résumé avant de le transmettre. Aucun envoi automatique.")
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                Text(verbatim: summary)
                    .textSelection(.enabled)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .frame(minHeight: 188, idealHeight: 410, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Données détaillées de cet incident").font(.headline)
                    Text("Le JSON peut contenir des adresses IP et MAC, le nom du Wi-Fi et des identifiants d’équipements. Réservez-le à un destinataire de confiance.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Exporter le JSON…") { Task { await save(.json) } }
                    .fixedSize()
            }

            Divider()
            HStack {
                Button("Fermer") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if let confirmation {
                    Label(confirmation, systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task { await save(.text) }
                } label: {
                    Label("Enregistrer…", systemImage: "arrow.down.doc")
                }
                .help("Enregistrer le résumé au format texte (.txt)")
                Button(action: copySummary) {
                    Label("Copier le résumé", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(minWidth: 620, idealWidth: 736, maxWidth: 840)
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
        .alert("Impossible de préparer le partage", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("Fermer", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func copySummary() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(summary, forType: .string) else {
            confirmation = nil
            errorMessage = L10n.text("Le résumé n’a pas pu être copié. Sélectionnez le texte et réessayez.")
            return
        }
        confirmation = L10n.text("Résumé copié")
    }

    private enum Format { case text, json }

    private func save(_ format: Format) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        confirmation = nil

        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .text ? .plainText : .json]
        panel.title = L10n.text(format == .text ? "Enregistrer le résumé" : "Exporter le JSON de cet incident")
        let stamp = incident.startedAt.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "TheAgent-\(stamp).\(format == .text ? "txt" : "json")"
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        guard response == .OK, let url = panel.url else { return }
        do {
            // No JSON is prepared until the user chooses a destination.
            let data: Data
            switch format {
            case .text: data = Data(summary.utf8)
            case .json: data = try await loadJSON(incident.id)
            }
            try data.write(to: url, options: .atomic)
            confirmation = L10n.text(format == .text ? "Résumé enregistré" : "JSON enregistré")
        } catch {
            errorMessage = L10n.format("Le fichier n’a pas pu être enregistré. %@", error.localizedDescription)
        }
    }
}
