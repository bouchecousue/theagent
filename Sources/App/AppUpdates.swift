import AppKit
import Combine
import Sparkle

/// Keep the policy independent from Sparkle, including when no updater is running.
struct UpdatePolicy {
    static let disabledKey = "DisableAppUpdates"

    static var disabled: Bool { disabled(in: .standard) }

    static func disabled(in defaults: UserDefaults) -> Bool {
        // Read a configuration profile before considering launch arguments or user preferences.
        let domain = "fr.bouchecousue.theagent" as CFString
        let key = disabledKey as CFString
        if CFPreferencesAppValueIsForced(key, domain) {
            var valid: DarwinBoolean = false
            let disabled = CFPreferencesGetAppBooleanValue(key, domain, &valid)
            return !valid.boolValue || disabled
        }
        return defaults.bool(forKey: disabledKey)
    }

    // Only the launching process can opt into a loopback rehearsal. Neither a
    // stored feed override nor a test server can change the signing requirements.
    static func feed(production: String, arguments: [String]) -> String {
        guard let i = arguments.firstIndex(of: "--signed-update-test-port"),
              arguments.indices.contains(i + 1), let port = UInt16(arguments[i + 1]), port >= 1024 else {
            return production
        }
        return "http://127.0.0.1:\(port)/appcast.xml"
    }

    static func allows(archive: URL?, build: String, current: Int, feed: String) -> Bool {
        guard let number = Int(build), number > current, let archive, archive.pathExtension == "zip",
              archive.user == nil, archive.password == nil, archive.query == nil, archive.fragment == nil else {
            return false
        }
        if let source = URL(string: feed), source.host == "127.0.0.1" {
            return archive.host == source.host && archive.port == source.port && archive.scheme == source.scheme
        }
        return archive.scheme == "https" && archive.host == "github.com" && archive.port == nil
            && archive.path.range(
                of: #"^/bouchecousue/theagent/releases/download/v([0-9]+\.[0-9]+\.[0-9]+)/TheAgent-\1\.zip$"#,
                options: .regularExpression
            ) != nil
    }
}

@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var managed = UpdatePolicy.disabled
    @Published private(set) var canCheck = false
    @Published var automaticChecks = false {
        didSet {
            guard !readingPreferences, !UpdatePolicy.disabled, let updater = controller?.updater else { return }
            if !automaticChecks { automaticInstall = false }
            updater.automaticallyChecksForUpdates = automaticChecks
        }
    }
    @Published var automaticInstall = false {
        didSet {
            guard !readingPreferences, !UpdatePolicy.disabled else { return }
            controller?.updater.automaticallyDownloadsUpdates = automaticChecks && automaticInstall
        }
    }

    private var readingPreferences = false
    private var controller: SPUStandardUpdaterController?
    private var subscriptions = Set<AnyCancellable>()
    private var capturing = false
    private var pendingInstall: (() -> Void)?
    private let feed = UpdatePolicy.feed(
        production: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? "",
        arguments: CommandLine.arguments
    )

    func start() {
        guard TheAgentLaunchMode.maintenanceAction == nil,
              Bundle.main.bundleIdentifier == "fr.bouchecousue.theagent",
              subscriptions.isEmpty else { return }

        let center = NotificationCenter.default
        center.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: center.publisher(for: UserDefaults.didChangeNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshPolicy() }
            .store(in: &subscriptions)
        refreshPolicy()
    }

    private func refreshPolicy() {
        let blocked = UpdatePolicy.disabled
        if managed != blocked { managed = blocked }
        if blocked {
            canCheck = false
            return
        }
        if controller == nil {
            let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
            controller = driver
            let updater = driver.updater
            updater.sendsSystemProfile = false
            driver.startUpdater()
            Publishers.Merge3(
                updater.publisher(for: \.canCheckForUpdates).map { _ in () },
                updater.publisher(for: \.automaticallyChecksForUpdates).map { _ in () },
                updater.publisher(for: \.automaticallyDownloadsUpdates).map { _ in () }
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshControls() }
            .store(in: &subscriptions)
        }
        refreshControls()
    }

    private func refreshControls() {
        guard let updater = controller?.updater else { return }
        readingPreferences = true
        defer { readingPreferences = false }
        automaticChecks = updater.automaticallyChecksForUpdates
        automaticInstall = automaticChecks && updater.automaticallyDownloadsUpdates
        canCheck = !UpdatePolicy.disabled && !capturing && updater.canCheckForUpdates
    }

    func captureChanged(_ active: Bool) {
        guard active != capturing else { return }
        capturing = active
        refreshControls()
        if !active, let resume = pendingInstall {
            pendingInstall = nil
            // Sparkle checks updaterShouldRelaunchApplication again on resume.
            resume()
        }
    }

    func checkNow() {
        refreshPolicy()
        guard canCheck, !UpdatePolicy.disabled, !capturing else { return }
        controller?.checkForUpdates(nil)
    }

    func feedURLString(for updater: SPUUpdater) -> String? { feed }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard !UpdatePolicy.disabled, !capturing else { throw CocoaError(.userCancelled) }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard !UpdatePolicy.disabled,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let current = Int(version),
              UpdatePolicy.allows(archive: item.fileURL, build: item.versionString, current: current, feed: feed)
        else { throw CocoaError(.userCancelled) }
    }

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { !UpdatePolicy.disabled }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard capturing else { return false }
        pendingInstall = installHandler
        return true
    }
}
