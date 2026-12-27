import SwiftUI

private extension AppSection {
    var title: String {
        switch self {
        case .overview: L10n.text("Vue d’ensemble")
        case .history: L10n.text("Chronologie")
        case .incidents: L10n.text("Incidents")
        case .privacy: L10n.text("Données et confidentialité")
        }
    }
    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .history: "clock.arrow.circlepath"
        case .incidents: "waveform.path.ecg"
        case .privacy: "hand.raised.fill"
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("hasCompletedPermissionOnboardingV1") private var hasCompletedPermissionOnboarding = false
    @State private var showsPermissionOnboarding = false

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $model.selectedSection) { section in
                Label(section.title, systemImage: section.symbol).tag(section)
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
            .safeAreaInset(edge: .bottom) {
                Label("TheAgent Local", systemImage: "internaldrive")
                    .font(.caption.weight(.semibold))
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            Group {
                switch model.selectedSection {
                case .overview: OverviewView()
                case .history: HistoryView()
                case .incidents: IncidentsView()
                case .privacy: SettingsView()
                }
            }
            .environmentObject(model)
        }
        .frame(minWidth: 820, minHeight: 560)
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await model.collectNow() } } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
                .disabled(model.isCollecting)
                Button { Task { await model.toggleIncident() } } label: {
                    Label(
                        L10n.text(model.activeIncident == nil ? "Mon Internet va mal" : "Terminer la capture d’incident"),
                        systemImage: model.activeIncident == nil ? "waveform.path.ecg" : "stop.circle.fill"
                    )
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
        .task {
            if hasCompletedPermissionOnboarding {
                await model.beginMonitoring()
            } else {
                showsPermissionOnboarding = true
            }
        }
        .sheet(isPresented: $showsPermissionOnboarding) {
            PermissionOnboardingView(permissions: model.permissions) {
                hasCompletedPermissionOnboarding = true
                showsPermissionOnboarding = false
                Task { await model.beginMonitoring() }
            }
            .environmentObject(model)
        }
    }
}

private struct OverviewView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let assessment = model.assessment {
                    hero(assessment)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                        ForEach(assessment.components) { ComponentCard(component: $0) }
                    }
                    if let wifi = model.latestSnapshot?.wifi,
                       let breakdown = WiFiScoreBreakdown.calculate(wifi) {
                        WiFiScoreExplanationView(wifi: wifi, breakdown: breakdown)
                    }
                    FindingCard(finding: assessment.finding)
                } else {
                    ContentUnavailableView("Première mesure en cours", systemImage: "network", description: Text("TheAgent observe le chemin réseau puis lance trois sondes légères."))
                        .frame(minHeight: 360)
                }
                if let snapshot = model.latestSnapshot { connectionDetails(snapshot) }
                if let error = model.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            .padding(28)
        }
        .navigationTitle("Santé réseau")
    }

    private func hero(_ assessment: HealthAssessment) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            scoreSummary(assessment)
            if let gateway = model.latestSnapshot?.gateway, let ping = GatewayPingReadout(gateway) {
                Divider()
                GatewayMetrics(ping: ping, reference: assessment.gatewayReferenceMilliseconds)
            } else if let reference = assessment.gatewayReferenceMilliseconds {
                Text(L10n.format("RTT habituel de la passerelle · %@", GatewayPingReadout.milliseconds(reference)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18))
    }

    private func scoreSummary(_ assessment: HealthAssessment) -> some View {
        let hasScore = assessment.level != .unknown
        return HStack(spacing: 24) {
            ZStack {
                Circle().stroke(assessment.level.color.opacity(0.16), lineWidth: 12)
                if hasScore {
                    Circle().trim(from: 0, to: Double(assessment.score) / 100)
                        .stroke(assessment.level.color, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                VStack(spacing: 0) {
                    Text(hasScore ? String(assessment.score) : "—")
                        .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    if hasScore { Text("sur 100").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .frame(width: 112, height: 112)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(hasScore
                ? L10n.format("Santé réseau %d sur 100, %@", assessment.score, assessment.level.label)
                : L10n.text("Note globale indisponible"))

            VStack(alignment: .leading, spacing: 8) {
                HealthPill(level: assessment.level)
                Text(L10n.text(assessment.finding.title)).font(.title2.weight(.semibold))
                Text(L10n.text(assessment.finding.explanation)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScoreDeductions(assessment: assessment)
                if let date = model.latestSnapshot?.capturedAt {
                    Text(L10n.format("Dernière mesure %@", date.formatted(date: .omitted, time: .standard)))
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }
    }

    private func connectionDetails(_ snapshot: NetworkSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connexion utilisée").font(.headline)
                    Text(snapshot.networkIdentity?.localizedDisplayName ?? snapshot.interface.localizedKind)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Label(snapshot.interface.localizedKind, systemImage: snapshot.interface.kind == "Wi‑Fi" ? "wifi" : "cable.connector")
                    .font(.callout.weight(.semibold))
            }
            HStack(spacing: 28) {
                MetricText(value: snapshot.interface.localizedKind, label: L10n.text("Accès Internet utilisé"))
                if let interfaceName = snapshot.interface.name { MetricText(value: interfaceName, label: L10n.text("Interface macOS")) }
                if let wifi = snapshot.wifi, let rssi = wifi.rssi { MetricText(value: "\(rssi) dBm", label: wifi.ssid ?? L10n.text("Signal Wi‑Fi")) }
                if let wifi = snapshot.wifi, let rate = wifi.transmitRateMbps { MetricText(value: "\(Int(rate.rounded())) Mb/s", label: L10n.text("Débit radio négocié")) }
                if let gateway = snapshot.gatewayAddress { MetricText(value: gateway, label: L10n.text("Passerelle")) }
                Spacer()
            }
            Divider()
            Text("Adresses de ce Mac")
                .font(.subheadline.weight(.semibold))
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220), alignment: .leading)],
                alignment: .leading,
                spacing: 14
            ) {
                AddressMetric(
                    value: snapshot.interface.ipv4Addresses.first ?? L10n.text("Non disponible"),
                    label: "IPv4 locale"
                )
                AddressMetric(
                    value: snapshot.interface.hardwareAddress ?? L10n.text("Non disponible"),
                    label: "Adresse MAC de l’interface active"
                )
            }
            if let identity = snapshot.networkIdentity {
                Divider()
                HStack(spacing: 24) {
                    if let mac = identity.gatewayMAC {
                        MetricText(value: mac, label: identity.gatewayVendor.map { L10n.format("Passerelle · %@", $0) } ?? L10n.text("MAC de la passerelle"))
                    }
                    if let bssid = identity.wifiBSSID {
                        MetricText(value: bssid, label: identity.wifiVendor.map { L10n.format("Point d’accès · %@", $0) } ?? L10n.text("MAC du point d’accès"))
                    }
                    if let neighbor = identity.neighbors.first {
                        MetricText(
                            value: neighbor.systemName ?? neighbor.chassisID ?? L10n.text("Voisin observé"),
                            label: "\(neighbor.discoveryProtocol.rawValue)\(neighbor.portID.map { " · \($0)" } ?? "")"
                        )
                    }
                    Spacer()
                }
            }
            if let publicInternet = snapshot.publicInternet {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sorties Internet observées")
                        .font(.subheadline.weight(.semibold))
                    Text("IPv4 et IPv6 sont testées séparément : elles peuvent utiliser des opérateurs différents.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 270), spacing: 12)],
                    spacing: 12
                ) {
                    InternetFamilyCard(title: "IPv4", observation: publicInternet.ipv4)
                    InternetFamilyCard(title: "IPv6", observation: publicInternet.ipv6)
                }
                Label(
                    "Le test IPv6 est informatif : son indisponibilité ne dégrade pas le score global.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            HStack {
                if snapshot.interface.kind == "Ethernet" {
                    Button {
                        Task { await model.refreshTopology() }
                    } label: {
                        if model.isDiscoveringTopology {
                            Label("Écoute LLDP/CDP…", systemImage: "waveform")
                        } else {
                            Label("Rechercher LLDP/CDP", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                    }
                    .disabled(model.isDiscoveringTopology)
                }
                if snapshot.interface.kind == "Wi‑Fi",
                   snapshot.wifi?.ssid?.isEmpty != false || snapshot.wifi?.bssid?.isEmpty != false {
                    WiFiPermissionControls(permissions: model.permissions, inSettings: false)
                }
                if let result = model.topologyCaptureResult, let detail = result.detail {
                    Text(L10n.diagnostic(detail)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if snapshot.interface.vpnDetected || snapshot.proxyEnabled || snapshot.constrained {
                HStack {
                    if snapshot.interface.vpnDetected { Label("Tunnel/VPN possible", systemImage: "lock.shield") }
                    if snapshot.proxyEnabled { Label("Proxy actif", systemImage: "arrow.triangle.branch") }
                    if snapshot.constrained { Label("Réseau contraint", systemImage: "tortoise") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct AddressMetric: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.callout.monospaced().weight(.semibold))
                .textSelection(.enabled)
            Text(L10n.text(label))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct InternetFamilyCard: View {
    let title: String
    let observation: InternetFamilyObservation

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Label(statusLabel, systemImage: statusSymbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
            Text(observation.publicAddress ?? L10n.text("Non observée"))
                .font(.callout.monospaced().weight(.semibold))
                .textSelection(.enabled)
                .lineLimit(2)
            Text(observation.operatorSummary ?? L10n.text("Opérateur non identifié"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .background(.background.tertiary, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var statusLabel: String {
        switch observation.state {
        case .measured:
            if let latency = observation.latencyMilliseconds {
                return L10n.format("Connectivité vérifiée · %d ms", Int(latency.rounded()))
            }
            return L10n.text("Connectivité vérifiée")
        case .notApplicable:
            return L10n.text("Non disponible sur ce réseau")
        case .unavailable:
            return L10n.text("Non observée")
        case .failed:
            return L10n.text("Test non concluant")
        }
    }

    private var statusSymbol: String {
        switch observation.state {
        case .measured: "checkmark.circle.fill"
        case .notApplicable, .unavailable: "minus.circle"
        case .failed: "questionmark.circle"
        }
    }

    private var statusColor: Color {
        switch observation.state {
        case .measured: .green
        case .notApplicable, .unavailable: .secondary
        case .failed: .orange
        }
    }
}

private struct ComponentCard: View {
    let component: ComponentHealth

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: component.level.symbol).foregroundStyle(component.level.color)
                Text(L10n.text(component.title)).font(.headline)
                Spacer()
                if let score = component.score { Text("\(score)").font(.headline.monospacedDigit()) }
            }
            Text(L10n.diagnostic(component.summary)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if component.awaitingConfirmation == true {
                Text("Mesure à confirmer").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

private struct FindingCard: View {
    @EnvironmentObject private var model: AppModel
    let finding: DiagnosticFinding

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pourquoi TheAgent arrive à cette conclusion").font(.headline)
                Spacer()
                if let confidence = finding.confidence {
                    Text(L10n.format("Confiance heuristique %d %%", confidence))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            ForEach(finding.evidence) { item in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(L10n.text(item.label)).fontWeight(.medium); Text(L10n.diagnostic(item.value)).monospacedDigit().foregroundStyle(.secondary) }
                        Text(L10n.diagnostic(item.interpretation)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Label(L10n.text(finding.nextAction), systemImage: "arrow.right.circle.fill")
                .font(.callout.weight(.medium))
            Button {
                Task { await model.toggleIncident() }
            } label: {
                Label(
                    L10n.text(model.activeIncident == nil ? "Mon Internet va mal" : "Terminer la capture d’incident"),
                    systemImage: model.activeIncident == nil ? "waveform.path.ecg" : "stop.circle.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.activeIncident == nil ? .accentColor : .red)
        }
        .padding(20)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct WiFiScoreExplanationView: View {
    let wifi: WiFiObservation
    let breakdown: WiFiScoreBreakdown

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Comment est calculé le score Wi‑Fi", systemImage: "wifi")
                    .font(.headline)
                Spacer()
                Text("\(breakdown.score) / 100")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(breakdown.level.color)
            }
            Text("Le score combine 45 % de signal, 35 % de rapport signal/bruit et 20 % de vitesse physique. Une donnée indisponible est ignorée et les poids restants sont renormalisés.")
                .font(.callout)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 18)], spacing: 14) {
                metric(
                    title: L10n.text("Signal"),
                    value: wifi.rssi.map { "\($0) dBm" } ?? L10n.text("Indisponible"),
                    score: breakdown.signalScore,
                    weight: "45 %"
                )
                metric(
                    title: L10n.text("Rapport signal/bruit"),
                    value: wifi.signalToNoise.map { "\($0) dB" } ?? L10n.text("Indisponible"),
                    score: breakdown.signalToNoiseScore,
                    weight: "35 %"
                )
                metric(
                    title: L10n.text("Vitesse physique"),
                    value: wifi.transmitRateMbps.map { "\(Int($0.rounded())) Mb/s" } ?? L10n.text("Indisponible"),
                    score: breakdown.physicalRateScore,
                    weight: "20 %"
                )
            }

            Label(
                "La vitesse physique est la vitesse négociée entre ce Mac et le point d’accès. Ce n’est pas une mesure du débit Internet.",
                systemImage: "info.circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(20)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }

    private func metric(title: String, value: String, score: Int?, weight: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                Text(weight).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(value).monospacedDigit()
                Spacer()
                Text(score.map(scoreLabel) ?? L10n.text("Indisponible"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(scoreColor(score))
            }
            ProgressView(value: Double(score ?? 0), total: 100)
                .tint(scoreColor(score))
                .accessibilityLabel(title)
                .accessibilityValue(score.map { "\($0) / 100" } ?? L10n.text("Indisponible"))
        }
    }

    private func scoreLabel(_ score: Int) -> String {
        switch score {
        case 85...100: L10n.text("Excellent")
        case 65..<85: L10n.text("Correct")
        case 40..<65: L10n.text("Dégradé")
        default: L10n.text("Critique")
        }
    }

    private func scoreColor(_ score: Int?) -> Color {
        guard let score else { return .secondary }
        return switch score {
        case 85...100: Color.green
        case 65..<85: Color.cyan
        case 40..<65: Color.orange
        default: Color.red
        }
    }
}
