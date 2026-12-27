import AppKit
import Darwin
import SwiftUI

@main
struct TheAgentApp: App {
    @NSApplicationDelegateAdaptor(TheAgentAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(model)
        } label: {
            Label(menuTitle, systemImage: menuSymbol)
                .accessibilityLabel("TheAgent, \(model.assessment?.level.label ?? L10n.text("mesure en cours"))")
        }
        .menuBarExtraStyle(.window)

        Window("TheAgent", id: "dashboard") {
            DashboardView()
                .environmentObject(model)
                .environmentObject(model.updates)
        }
        .defaultSize(width: 1_080, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .help) {
                Button(TheAgentHelpView.title) {
                    HelpWindowPresenter.show()
                }
                .keyboardShortcut("?", modifiers: .command)
            }

            CommandGroup(replacing: .appInfo) {
                Button(L10n.text("À propos de TheAgent")) {
                    AboutPanelPresenter.show()
                }
                UpdateMenuItem(updates: model.updates)
            }

            CommandMenu("Diagnostic") {
                Button("Actualiser maintenant") { Task { await model.collectNow() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button(L10n.text(model.activeIncident == nil ? "Mon Internet va mal" : "Terminer la capture d’incident")) {
                    Task { await model.toggleIncident() }
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                Divider()
                Button("Exporter le diagnostic…") { Task { await model.exportArchive() } }
            }
        }

    }

    private var menuTitle: String {
        model.assessment.map { $0.level == .unknown ? "—" : String($0.score) } ?? "…"
    }

    private var menuSymbol: String {
        guard let level = model.assessment?.level else { return "network" }
        return switch level {
        case .excellent: "checkmark.circle.fill"
        case .good, .acceptable: "network"
        case .degraded: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

private struct UpdateMenuItem: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        if !updates.managed {
            Button("Rechercher des mises à jour…") { updates.checkNow() }
                .disabled(!updates.canCheck)
        }
    }
}

/// Launch arguments used by the installer integration.
///
/// A normal launch keeps the familiar dashboard-first behavior. The package
/// postinstall script passes `--background` so the first launch is limited to
/// the menu bar and does not interrupt the user with a window.
enum TheAgentLaunchMode {
    static let startsInBackground = CommandLine.arguments.contains("--background")

    enum MaintenanceAction: Equatable {
        case unregisterHelper
        case reregisterHelper
        case verifyHelper(interfaceName: String)
    }

    static var maintenanceAction: MaintenanceAction? {
        maintenanceAction(arguments: CommandLine.arguments)
    }

    static func maintenanceAction(arguments: [String]) -> MaintenanceAction? {
        if arguments.contains("--unregister-helper") {
            return .unregisterHelper
        }
        if arguments.contains("--reregister-helper") {
            return .reregisterHelper
        }
        guard let flagIndex = arguments.firstIndex(of: "--verify-helper"),
              arguments.indices.contains(flagIndex + 1) else {
            return nil
        }
        let interfaceName = arguments[flagIndex + 1]
        guard !interfaceName.hasPrefix("--"), !interfaceName.isEmpty else {
            return nil
        }
        return .verifyHelper(interfaceName: interfaceName)
    }
}

enum DashboardWindowSuppression {
    static func shouldSuppress(activationPolicy: NSApplication.ActivationPolicy) -> Bool {
        activationPolicy == .accessory
    }
}

@MainActor
enum AboutPanelPresenter {
    static func show() {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center

        let credits = NSAttributedString(
            string: L10n.text("Logiciel open source fourni par la société BoucheCousue.") + "\nGNU GPLv3",
            attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraphStyle,
            ]
        )

        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "TheAgent",
            .applicationIcon: AppIconProvider.image,
            .credits: credits,
        ])
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
enum AppIconProvider {
    static var image: NSImage {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let bundledIcon = NSImage(contentsOf: url) else {
            return NSApp.applicationIconImage
        }
        return bundledIcon
    }

    static func install() {
        NSApp.applicationIconImage = image
    }
}

@MainActor
enum HelpWindowPresenter {
    // Keep a single help window. Restoring it must not start monitoring.
    static let identifier = NSUserInterfaceItemIdentifier("TheAgent.Help")
    private static let window: NSWindow = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: TheAgentHelpView()))
        window.identifier = identifier
        window.title = TheAgentHelpView.title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentMinSize = NSSize(width: 690, height: 420)
        window.setContentSize(NSSize(width: 840, height: 565))
        window.center()
        return window
    }()

    static func show() {
        AppWindowPresenter.prepareForDashboard()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
enum AppWindowPresenter {
    static func prepareForDashboard() {
        NSApp.setActivationPolicy(.regular)
        // The installer starts TheAgent with `open -g`. Changing the activation
        // policy alone does not clear AppKit's hidden state, so the dashboard
        // can otherwise become main while remaining invisible.
        NSApp.unhide(nil)
    }

    static func showDashboard(activate: Bool = true) {
        if activate {
            // A background launch starts as an accessory app so it has no Dock
            // icon. Opening the dashboard is the explicit transition back to
            // normal macOS application behavior.
            prepareForDashboard()
        }
        if let dashboard = NSApp.windows.first(where: {
            $0.canBecomeMain && !$0.isSheet && $0.identifier != HelpWindowPresenter.identifier
        }) {
            dashboard.makeKeyAndOrderFront(nil)
        } else if let dashboardItem = NSApp.windowsMenu?.items.first(where: { $0.title == "TheAgent" }),
                  let action = dashboardItem.action {
            NSApp.sendAction(action, to: dashboardItem.target, from: dashboardItem)
        }
        if activate { NSApp.activate(ignoringOtherApps: true) }
    }
}

@MainActor
final class TheAgentAppDelegate: NSObject, NSApplicationDelegate {
    private var backgroundWindowObservers: [NSObjectProtocol] = []
    private var backgroundTopologyHelper: TopologyHelperManager?
    private var maintenanceTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppIconProvider.install()

        if let action = TheAgentLaunchMode.maintenanceAction {
            NSApp.setActivationPolicy(.prohibited)
            runMaintenance(action)
            return
        }

        if TheAgentLaunchMode.startsInBackground {
            // MenuBarExtra remains available with the accessory activation
            // policy, while the main dashboard is intentionally not created.
            // The user can open it explicitly from the menu bar panel.
            NSApp.setActivationPolicy(.accessory)
            let helper = TopologyHelperManager()
            helper.ensureRegistered()
            backgroundTopologyHelper = helper
            installBackgroundWindowSuppression()
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            AppWindowPresenter.showDashboard(activate: true)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppWindowPresenter.showDashboard(activate: true)
        return true
    }

    private func runMaintenance(_ action: TheAgentLaunchMode.MaintenanceAction) {
        maintenanceTask = Task { @MainActor in
            let helper = TopologyHelperManager()
            switch action {
            case .unregisterHelper:
                let succeeded = helper.unregister()
                writeMaintenanceResult([
                    "operation": "unregister",
                    "status": helper.statusLabel,
                    "success": succeeded ? "true" : "false",
                    "error": helper.lastError ?? "",
                ])
                exit(succeeded ? EXIT_SUCCESS : EXIT_FAILURE)

            case .reregisterHelper:
                guard helper.unregister() else {
                    writeMaintenanceResult([
                        "operation": "reregister",
                        "helperStatus": helper.statusLabel,
                        "success": "false",
                        "error": helper.lastError ?? "unregister_failed",
                    ])
                    exit(EXIT_FAILURE)
                }
                helper.register()
                for _ in 0..<40 where helper.status == .notRegistered {
                    try? await Task.sleep(for: .milliseconds(250))
                    helper.refresh()
                }
                let succeeded = helper.status == .enabled || helper.status == .requiresApproval
                writeMaintenanceResult([
                    "operation": "reregister",
                    "helperStatus": helper.statusLabel,
                    "success": succeeded ? "true" : "false",
                    "error": helper.lastError ?? "",
                ])
                exit(succeeded ? EXIT_SUCCESS : EXIT_FAILURE)

            case let .verifyHelper(interfaceName):
                helper.ensureRegistered()
                for _ in 0..<40 where helper.status != .enabled {
                    try? await Task.sleep(for: .milliseconds(250))
                    helper.refresh()
                }
                guard helper.status == .enabled else {
                    writeMaintenanceResult([
                        "operation": "verify",
                        "interface": interfaceName,
                        "helperStatus": helper.statusLabel,
                        "success": "false",
                        "error": helper.lastError ?? "helper_not_enabled",
                    ])
                    exit(EXIT_FAILURE)
                }

                let response = await TopologyHelperClient().capture(interfaceName: interfaceName)
                let succeeded = response.state == .captured || response.state == .noAnnouncement
                writeMaintenanceResult([
                    "operation": "verify",
                    "interface": interfaceName,
                    "helperStatus": helper.statusLabel,
                    "xpcState": response.state.rawValue,
                    "neighbors": String(response.neighbors.count),
                    "detail": response.detail ?? "",
                    "success": succeeded ? "true" : "false",
                ])
                exit(succeeded ? EXIT_SUCCESS : EXIT_FAILURE)
            }
        }
    }

    private func writeMaintenanceResult(_ fields: [String: String]) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              var output = String(data: data, encoding: .utf8) else { return }
        output.append("\n")
        FileHandle.standardOutput.write(Data(output.utf8))
    }

    private func installBackgroundWindowSuppression() {
        let center = NotificationCenter.default
        let windowNotifications: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
        ]

        backgroundWindowObservers = windowNotifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let window = notification.object as? NSWindow
                DispatchQueue.main.async { [weak self] in
                    self?.suppressDashboardWindow(window)
                }
            }
        }

        // SwiftUI may restore the Window scene after applicationDidFinishLaunching.
        // Check once immediately and once after scene restoration has settled.
        suppressDashboardWindows()
        DispatchQueue.main.async { [weak self] in
            self?.suppressDashboardWindows()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.suppressDashboardWindows()
        }
    }

    private func suppressDashboardWindows() {
        NSApp.windows
            .filter { $0.canBecomeMain && !$0.isSheet }
            .forEach { suppressDashboardWindow($0) }
    }

    private func suppressDashboardWindow(_ window: NSWindow?) {
        // The observers are installed for the lifetime of a background-launched
        // process. Once the user explicitly opens TheAgent, showDashboard()
        // switches the app to `.regular`; any delayed window notification must
        // then leave the dashboard visible.
        guard DashboardWindowSuppression.shouldSuppress(activationPolicy: NSApp.activationPolicy()) else {
            return
        }
        guard let window, window.canBecomeMain, !window.isSheet else { return }
        window.orderOut(nil)
    }
}
