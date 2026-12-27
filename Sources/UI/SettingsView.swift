import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmsDeletion = false

    var body: some View {
        Form {
            PermissionSettingsSection(permissions: model.permissions)
            UpdateSettingsView()
            TopologyHelperSettingsSection(helper: model.topologyHelper)
            Section("Mode local") {
                LabeledContent("Conservation", value: L10n.text("90 jours sur ce Mac"))
                LabeledContent("Détail", value: L10n.text("Complet 48 h, puis toutes les 15 min"))
                LabeledContent("Découverte locale", value: L10n.text("LLDP/CDP passif sur Ethernet"))
                Text("Lorsqu’un incident est enregistré, toutes les mesures prises pendant cet incident sont conservées pendant 90 jours.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Destinations contactées par les sondes") {
                ForEach(ProbeCoordinator.publicEndpoints, id: \.absoluteString) { url in
                    Text(url.absoluteString).font(.callout.monospaced()).textSelection(.enabled)
                }
                ForEach(ProbeCoordinator.publicDNSDestinations, id: \.self) { destination in
                    Text(destination).font(.callout.monospaced()).textSelection(.enabled)
                }
                Text("Cloudflare sert aux tests DNS et HTTPS ainsi qu’à l’observation séparée des IP publiques IPv4 et IPv6. Team Cymru associe chaque IP publique à son ASN ; RIPE Database peut compléter le nom de l’opérateur. Les échecs de cet enrichissement sont ignorés et aucune adresse MAC locale n’est transmise.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Les résultats restent sur ce Mac sauf partage ou export explicite.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Vos données") {
                HStack {
                    Button("Exporter…") { Task { await model.exportArchive() } }
                    Button("Supprimer l’historique…", role: .destructive) { confirmsDeletion = true }
                    Spacer()
                    Text(L10n.count(model.archive.snapshots.count, singularKey: "%d mesure", pluralKey: "%d mesures"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Limites") {
                Text("TheAgent observe ce Mac et les sondes qu’il exécute. Une absence d’anomalie ne prouve pas la santé de tous les équipements, liens ou services du réseau.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
        .navigationTitle("Données et confidentialité")
        .confirmationDialog("Supprimer définitivement l’historique local ?", isPresented: $confirmsDeletion) {
            Button("Supprimer les mesures et incidents", role: .destructive) { Task { await model.deleteHistory() } }
            Button("Annuler", role: .cancel) { }
        } message: {
            Text("Cette action ne modifie aucun réglage réseau du Mac.")
        }
    }
}

private struct TopologyHelperSettingsSection: View {
    @ObservedObject var helper: TopologyHelperManager

    var body: some View {
        Section("Découverte Ethernet LLDP/CDP") {
            LabeledContent("Helper privilégié", value: helper.statusLabel)
            HStack {
                if helper.status == .requiresApproval {
                    Button("Ouvrir les réglages système") { helper.openApprovalSettings() }
                } else if helper.status != .enabled {
                    Button("Activer le helper…") { helper.register() }
                }
                Button("Actualiser l’état") { helper.refresh() }
                Spacer()
            }
            Text("Le helper signé écoute uniquement les annonces LLDP/CDP sur une interface Ethernet validée, pendant 8 secondes au maximum et sans conserver les trames brutes.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = helper.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

private struct PermissionSettingsSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var permissions: PermissionCoordinator

    var body: some View {
        Section("Autorisations macOS") {
            LabeledContent("Réseau local", value: permissions.localNetworkStatusLabel)
            LabeledContent("Localisation", value: permissions.locationStatusLabel)
            HStack {
                Button("Demander l’accès au réseau local") {
                    Task { await model.requestLocalNetworkPermission() }
                }
                Spacer()
            }
            WiFiPermissionControls(permissions: permissions, inSettings: true)
            Text("macOS ne fournit pas à TheAgent un état détaillé pour l’accès au réseau local. Le bouton peut donc représenter la demande, sans affirmer qu’elle a été acceptée.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct WiFiPermissionControls: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var permissions: PermissionCoordinator
    let inSettings: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if permissions.isRequestingLocation {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("En attente de la réponse de macOS…")
                }
            } else {
                switch permissions.locationAction {
                case .request:
                    Button(L10n.text(inSettings ? "Demander la localisation" : "Autoriser l’identification Wi‑Fi")) {
                        Task { await model.requestWiFiIdentityPermission() }
                    }
                case .openSettings:
                    EmptyView()
                case .refresh:
                    if !inSettings {
                        Text("Accès autorisé. Le nom ou l’adresse du point d’accès Wi‑Fi reste indisponible.")
                            .foregroundStyle(.secondary).font(.caption)
                        Button("Actualiser le Wi‑Fi") { Task { await model.collectNow() } }
                            .disabled(model.isCollecting)
                    }
                }
                if let guidance = permissions.locationGuidance {
                    Text(guidance).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if permissions.locationAction == .openSettings || permissions.locationRequestTimedOut {
                    LocationSettingsButton()
                }
            }
        }
    }
}

struct LocationSettingsButton: View {
    var body: some View {
        Button("Ouvrir les réglages de localisation") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
