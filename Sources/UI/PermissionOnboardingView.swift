import SwiftUI

private enum PermissionOnboardingStep {
    case localNetwork
    case location
}

struct PermissionOnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var permissions: PermissionCoordinator
    @State private var step: PermissionOnboardingStep = .localNetwork
    @State private var isRequesting = false
    @State private var requestTask: Task<Void, Never>?

    let completion: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: step == .localNetwork ? "network" : "location.circle.fill")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)

            VStack(spacing: 10) {
                Text(L10n.text(step == .localNetwork ? "Accès au réseau local" : "Identification du réseau Wi‑Fi"))
                    .font(.title2.weight(.semibold))
                Text(explanation)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Circle().fill(.tint).frame(width: 7, height: 7)
                Circle().fill(step == .location ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: 7, height: 7)
            }

            if step == .location, let guidance = permissions.locationGuidance, !isRequesting {
                VStack(spacing: 8) {
                    Text(guidance).font(.callout).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    LocationSettingsButton()
                }
            }

            VStack(spacing: 10) {
                Button {
                    requestCurrentPermission()
                } label: {
                    if isRequesting {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    } else {
                        Text("Continuer").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isRequesting)

                Button("Pas maintenant") { skipCurrentPermission() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(36)
        .frame(width: 480)
        .interactiveDismissDisabled()
        .onDisappear { requestTask?.cancel() }
    }

    private var explanation: String {
        switch step {
        case .localNetwork:
            L10n.text("TheAgent utilise le réseau local pour tester votre passerelle et reconnaître les équipements réseau proches. Les résultats restent sur ce Mac.")
        case .location:
            L10n.text("macOS exige la localisation pour révéler le nom et l’adresse du point d’accès Wi‑Fi. TheAgent n’enregistre jamais votre position.")
        }
    }

    private func requestCurrentPermission() {
        requestTask?.cancel()
        isRequesting = true
        switch step {
        case .localNetwork:
            requestTask = Task { @MainActor in
                await model.requestLocalNetworkPermission()
                guard !Task.isCancelled else { return }
                isRequesting = false
                requestTask = nil
                advance()
            }
        case .location:
            requestTask = Task { @MainActor in
                let needsRequest = permissions.locationAction == .request
                if needsRequest { await model.requestWiFiIdentityPermission() }
                guard !Task.isCancelled else { return }
                isRequesting = false
                requestTask = nil
                if !needsRequest || permissions.locationAction == .refresh { advance() }
            }
        }
    }

    private func skipCurrentPermission() {
        requestTask?.cancel()
        requestTask = nil
        isRequesting = false
        advance()
    }

    private func advance() {
        switch step {
        case .localNetwork:
            step = .location
        case .location:
            completion()
        }
    }
}
