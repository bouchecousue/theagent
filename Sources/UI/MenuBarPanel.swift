import AppKit
import SwiftUI

struct MenuBarPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("THEAGENT")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text(L10n.text(model.assessment?.finding.title ?? "Première mesure en cours…"))
                        .font(.headline)
                        .lineLimit(2)
                }
                Spacer()
                if let assessment = model.assessment {
                    Text(assessment.level == .unknown ? "—" : String(assessment.score))
                        .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(assessment.level.color)
                        .contentTransition(.numericText())
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            if let assessment = model.assessment {
                VStack(spacing: 9) {
                    ForEach(assessment.components) { component in
                        HStack {
                            Image(systemName: component.level.symbol)
                                .foregroundStyle(component.level.color)
                            Text(L10n.text(component.title))
                            Spacer()
                            Text(L10n.diagnostic(component.summary))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .font(.callout)
                    }
                }
            }

            if let snapshot = model.latestSnapshot {
                Divider()
                HStack {
                    Label(snapshot.interface.localizedKind, systemImage: snapshot.interface.kind == "Wi‑Fi" ? "wifi" : "cable.connector")
                    Spacer()
                    Text(snapshot.capturedAt, style: .time)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }

            Button {
                Task {
                    let transition = await model.toggleIncident()
                    if case .finished = transition {
                        AppWindowPresenter.showDashboard(activate: true)
                    }
                }
            } label: {
                Label(
                    L10n.text(model.activeIncident == nil ? "Mon Internet va mal" : "Terminer la capture d’incident"),
                    systemImage: model.activeIncident == nil ? "waveform.path.ecg" : "stop.circle.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.activeIncident == nil ? .accentColor : .red)

            HStack {
                Button("Ouvrir TheAgent") {
                    AppWindowPresenter.prepareForDashboard()
                    openWindow(id: "dashboard")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button {
                    HelpWindowPresenter.show()
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .help(TheAgentHelpView.title)
                .accessibilityLabel(TheAgentHelpView.title)
                Button {
                    Task { await model.collectNow() }
                } label: {
                    if model.isCollecting { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .help("Actualiser maintenant")
                .disabled(model.isCollecting)
                Button("Quitter") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}
