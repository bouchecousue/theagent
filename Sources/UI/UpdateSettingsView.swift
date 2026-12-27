import SwiftUI

struct UpdateSettingsView: View {
    @EnvironmentObject private var updates: AppUpdates

    var body: some View {
        Section("Mises à jour de TheAgent") {
            if updates.managed {
                Label("Votre organisation gère les mises à jour de TheAgent sur ce Mac.", systemImage: "building.2")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Rechercher les mises à jour chaque jour", isOn: $updates.automaticChecks)
                Toggle("Installer les mises à jour en quittant TheAgent", isOn: $updates.automaticInstall)
                    .disabled(!updates.automaticChecks)
                Button("Rechercher des mises à jour…") {
                    updates.checkNow()
                }
                .disabled(!updates.canCheck)
                Text("TheAgent contacte GitHub en HTTPS sans envoyer vos diagnostics. macOS peut demander l’autorisation d’un administrateur pour installer une mise à jour.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
