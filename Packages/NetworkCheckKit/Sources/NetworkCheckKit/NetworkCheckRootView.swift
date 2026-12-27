import SwiftUI
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif
#if os(tvOS)
import CoreImage
import CoreImage.CIFilterBuiltins
#endif
#if os(macOS)
import AppKit
#endif

public struct NetworkCheckRootView: View {
    @State private var model: DiagnosticViewModel
    private let client: AppleClientMetadata
    private let privacyPolicyURL: URL

    public init(
        configuration: DiagnosticConfiguration,
        client: AppleClientMetadata
    ) {
        self.client = client
        privacyPolicyURL = configuration.privacyPolicyURL
        _model = State(initialValue: DiagnosticViewModel(
            engine: DiagnosticEngine(configuration: configuration),
            uploader: AppleReportUploader(publicBaseURL: configuration.publicBaseURL),
            client: client
        ))
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    BrandHeader()
                    content
                    PrivacyPolicyFooter(url: privacyPolicyURL)
                }
                .frame(maxWidth: 1_080, alignment: .leading)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .background(Color.bcCanvas)
            .navigationTitle("Diagnostic réseau")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.run() }
                    } label: {
#if os(tvOS)
                        Image(systemName: "arrow.clockwise")
                            .font(.title2)
                            .frame(width: 44, height: 44)
#else
                        Label("Recommencer", systemImage: "arrow.clockwise")
#endif
                    }
                    .disabled(
                        model.state == .running
                            || model.performanceState == .running
                            || model.shareState == .uploading
                    )
                    .accessibilityLabel("Relancer le diagnostic")
                    .accessibilityIdentifier("restart-diagnostic")
                }
            }
            .task { await model.runIfNeeded() }
            .onDisappear { model.cancelPerformanceTest() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.state == .running, model.report == nil {
            VStack(spacing: 18) {
                ProgressView()
#if os(tvOS)
                    .controlSize(.extraLarge)
#endif
                Text("Analyse de la connexion…")
                    .font(.headline)
                Text("IPv4 et IPv6 sont testés séparément. Aucune donnée n’est transmise au support.")
                    .foregroundStyle(Color.bcSecondaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 300)
            .accessibilityElement(children: .combine)
        } else if let report = model.report {
            VStack(alignment: .leading, spacing: 20) {
                DiagnosticResultsView(report: report, isRefreshing: model.state == .running)
                NetworkPerformanceCard(
                    result: report.networkPerformance,
                    path: report.path,
                    state: model.performanceState,
                    shareState: model.shareState,
                    startAction: model.startPerformanceTest,
                    cancelAction: model.cancelPerformanceTest
                )
                PrivateSharingCard(
                    state: model.shareState,
                    isDisabled: model.performanceState == .running,
                    createAction: { Task { await model.createPrivateLink() } }
                )
#if os(iOS)
                AppleJSONExportCard(report: report, client: client)
#endif
            }
        } else {
            ContentUnavailableView(
                "Diagnostic non lancé",
                systemImage: "network",
                description: Text("Utilisez Recommencer pour analyser cette connexion.")
            )
        }
    }
}

private struct PrivacyPolicyFooter: View {
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Link(destination: url) {
                Label("Politique de confidentialité", systemImage: "hand.raised")
            }
            .tint(Color.bcButtonBlue)
            .accessibilityIdentifier("privacy-policy-link")
            Text("Aucun rapport n’est stocké sans l’action « Créer le lien privé ». Un rapport partagé contient les données techniques complètes annoncées dans l’interface.")
                .font(.footnote)
                .foregroundStyle(Color.bcSecondaryText)
        }
        .padding(.vertical, 4)
    }
}

#if os(iOS)
private struct AppleJSONDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct AppleJSONExportCard: View {
    let report: NativeDiagnosticReport
    let client: AppleClientMetadata

    @State private var document: AppleJSONDocument?
    @State private var defaultFilename = "diagnostic-bouchecousue.json"
    @State private var isExporting = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Exporter le résultat JSON", systemImage: "doc.badge.arrow.up")
                .font(.headline)
            Text("Conservez localement le rapport technique complet. Le fichier ne contient ni le jeton ni l’URL du lien privé.")
                .foregroundStyle(Color.bcSecondaryText)
            Button {
                prepareExport()
            } label: {
                Label("Exporter en JSON", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .tint(Color.bcButtonBlue)
            .accessibilityIdentifier("export-json")

            if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        .cardStyle()
        .fileExporter(
            isPresented: $isExporting,
            document: document,
            contentType: .json,
            defaultFilename: defaultFilename
        ) { result in
            switch result {
            case .success:
                statusMessage = "Le rapport JSON a été exporté."
                errorMessage = nil
            case .failure:
                statusMessage = nil
                errorMessage = "Le rapport JSON n’a pas pu être enregistré."
            }
            document = nil
        }
    }

    private func prepareExport() {
        do {
            let exported = try AppleDiagnosticExport(report: report, client: client)
            document = AppleJSONDocument(data: exported.data)
            defaultFilename = exported.filename
            statusMessage = nil
            errorMessage = nil
            isExporting = true
        } catch {
            document = nil
            statusMessage = nil
            errorMessage = "Le rapport JSON n’a pas pu être préparé."
        }
    }
}
#endif

private struct PrivateSharingCard: View {
    let state: DiagnosticViewModel.ShareState
    let isDisabled: Bool
    let createAction: () -> Void
#if os(tvOS)
    @State private var hiddenLinkID: String?
#endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Partager avec BoucheCousue", systemImage: "link.badge.plus")
                .font(.headline)
            Text("Créez volontairement un lien privé contenant le rapport technique complet. Il est chiffré côté service et expire automatiquement.")
                .foregroundStyle(Color.bcSecondaryText)

            switch state {
            case .idle:
                Button("Créer le lien privé", action: createAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.bcButtonBlue)
                    .disabled(isDisabled)
                    .accessibilityIdentifier("create-private-link")
                if isDisabled {
                    Text("Le partage sera disponible à la fin du test de performance.")
                        .font(.footnote)
                        .foregroundStyle(Color.bcSecondaryText)
                }
            case .uploading:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Création du lien privé…")
                }
                .accessibilityElement(children: .combine)
            case let .failed(message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Réessayer", action: createAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.bcButtonBlue)
                    .accessibilityIdentifier("retry-private-link")
            case let .ready(result):
                readyContent(result)
            }
        }
        .cardStyle()
    }

    @ViewBuilder
    private func readyContent(_ result: DiagnosticViewModel.ShareResult) -> some View {
#if os(tvOS)
        if hiddenLinkID == result.link.id {
            VStack(alignment: .leading, spacing: 16) {
                Label("QR masqué", systemImage: "eye.slash.fill")
                    .foregroundStyle(Color.bcSecondaryText)
                Text("Le lien privé reste disponible en mémoire jusqu’au prochain diagnostic.")
                Button("Afficher à nouveau le QR") {
                    hiddenLinkID = nil
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.bcButtonBlue)
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Label("Lien créé", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Scannez ce QR avec un iPhone, puis transmettez le lien à BoucheCousue. Le QR disparaît de cet écran après deux minutes.")
                PrivateLinkQRCode(url: result.link.viewURL)
                    .frame(width: 320, height: 320)
                    .frame(maxWidth: .infinity)
                Text("Expiration : \(result.link.expiresAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote)
                    .foregroundStyle(Color.bcSecondaryText)
                Button("Masquer le QR") {
                    hiddenLinkID = result.link.id
                }
                .buttonStyle(.bordered)
            }
            .task(id: result.link.id) {
                do {
                    try await Task.sleep(for: .seconds(120))
                    guard !Task.isCancelled else { return }
                    hiddenLinkID = result.link.id
                } catch {
                    // The task is expected to be cancelled when this result leaves the view.
                }
            }
        }
#else
        VStack(alignment: .leading, spacing: 12) {
            Label(
                result.copiedAutomatically
                    ? "Lien créé et copié dans le presse-papiers"
                    : "Lien privé créé",
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
            Text("Transmettez maintenant ce lien à BoucheCousue. Toute personne qui le possède peut consulter le rapport jusqu’à son expiration.")
            AdaptiveActionGroup(spacing: 10) {
                ShareLink(
                    item: result.link.viewURL,
                    subject: Text("Diagnostic réseau BoucheCousue"),
                    message: Text("Voici le lien privé vers mon diagnostic réseau BoucheCousue.")
                ) {
                    Label("Partager le lien", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.bcButtonBlue)
#if os(iOS)
                Button {
                    UIPasteboard.general.url = result.link.viewURL
                } label: {
                    Label("Copier", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .tint(Color.bcButtonBlue)
#endif
            }
            Text("Expiration : \(result.link.expiresAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(Color.bcSecondaryText)
        }
#endif
    }
}

private struct NetworkPerformanceCard: View {
    let result: NetworkPerformanceDiagnostic
    let path: NetworkPathSnapshot
    let state: DiagnosticViewModel.PerformanceState
    let shareState: DiagnosticViewModel.ShareState
    let startAction: (NetworkPerformanceDiagnostic.Mode) -> Void
    let cancelAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveCardHeader {
                Label("Performance vers Cloudflare", systemImage: "speedometer")
                    .font(.headline)
            } status: {
                ProbeExecutionBadge(label: statusLabel, color: statusColor)
            }
            Text("Choisissez un test rapide (8,2 Mo / 20 s maximum) ou complet (97,2 Mo / 60 s maximum). Aucun des deux n’est lancé automatiquement.")
                .font(.footnote)
                .foregroundStyle(Color.bcSecondaryText)

            if state == .running {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Mesure progressive en cours…")
                        Spacer()
                        cancelButton
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Mesure progressive en cours…")
                        }
                        cancelButton
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        quickButton
                        fullButton
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        quickButton
                        fullButton
                    }
                }
                if let disabledReason {
                    Text(disabledReason)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if result.execution == .completed {
                Divider()
                if let download = result.downloadMegabitsPerSecond {
                    MetricRow(
                        label: "Réception estimée",
                        value: "\(format(download)) Mbit/s",
                        monospaced: true
                    )
                }
                if let upload = result.uploadMegabitsPerSecond {
                    MetricRow(
                        label: "Envoi estimé",
                        value: "\(format(upload)) Mbit/s",
                        monospaced: true
                    )
                }
                if let idle = result.idleLatencyMilliseconds {
                    MetricRow(
                        label: "Latence au repos",
                        value: "\(format(idle)) ms",
                        monospaced: true
                    )
                }
                if let loaded = result.downloadLoadedLatencyMilliseconds {
                    MetricRow(
                        label: "Latence en parallèle de la réception",
                        value: "\(format(loaded)) ms",
                        monospaced: true
                    )
                }
                if let loaded = result.uploadLoadedLatencyMilliseconds {
                    MetricRow(
                        label: "Latence en parallèle de l’envoi",
                        value: "\(format(loaded)) ms",
                        monospaced: true
                    )
                }
                if let jitter = result.idleJitterMilliseconds {
                    MetricRow(
                        label: "Gigue au repos",
                        value: "\(format(jitter)) ms",
                        monospaced: true
                    )
                }
                if let downloaded = result.downloadedBytes,
                   let uploaded = result.uploadedBytes {
                    MetricRow(
                        label: "Volume utile réception / envoi",
                        value: "\(megabytes(downloaded)) / \(megabytes(uploaded)) Mo",
                        monospaced: true
                    )
                }
                if let family = result.observedFamily {
                    MetricRow(label: "Famille IP observée", value: familyLabel(family))
                }
                if let duration = result.durationMilliseconds {
                    MetricRow(
                        label: "Durée totale",
                        value: "\(format(duration / 1_000)) s",
                        monospaced: true
                    )
                }
                if let mode = result.mode {
                    MetricRow(
                        label: "Niveau du test",
                        value: mode == .full ? "Complet" : "Rapide"
                    )
                }
            } else if result.execution != .notRun, state != .running {
                Text(resultSummary)
                    .font(.footnote)
                    .foregroundStyle(statusColor)
            }

            Text("La mesure utilise directement speed.cloudflare.com et décrit cette cible à cet instant ; elle ne prétend pas mesurer le maximum absolu de la ligne. Aucun endpoint de collecte de résultats Cloudflare n’est appelé.")
                .font(.caption)
                .foregroundStyle(Color.bcSecondaryText)
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("network-performance")
    }

    private var cancelButton: some View {
        Button("Annuler", action: cancelAction)
            .buttonStyle(.bordered)
            .tint(Color.bcButtonBlue)
            .accessibilityIdentifier("cancel-performance-test")
    }

    private var quickButton: some View {
        Button {
            startAction(.quick)
        } label: {
            Label("Test rapide · 8,2 Mo max.", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.bcButtonBlue)
        .disabled(disabledReason != nil)
        .accessibilityIdentifier("start-quick-performance-test")
    }

    private var fullButton: some View {
        Button {
            startAction(.full)
        } label: {
            Label("Test complet · 97,2 Mo max.", systemImage: "speedometer")
        }
        .buttonStyle(.bordered)
        .tint(Color.bcButtonBlue)
        .disabled(disabledReason != nil)
        .accessibilityIdentifier("start-full-performance-test")
    }

    private var disabledReason: String? {
        guard path.status == .satisfied else {
            return "Le test nécessite une connexion disponible."
        }
        if path.isConstrained {
            return "Le test est désactivé en mode données réduites."
        }
        if path.isExpensive {
            return "Le test est désactivé sur une connexion potentiellement facturée."
        }
        switch shareState {
        case .idle:
            return nil
        case .uploading:
            return "Le rapport est en cours de partage."
        case .ready:
            return "Le lien privé contient déjà la version partagée du rapport. Relancez le diagnostic pour ajouter une nouvelle mesure."
        case .failed:
            return "Relancez le diagnostic avant de modifier un rapport dont le partage a échoué."
        }
    }

    private var statusLabel: String {
        if state == .running { return "En cours" }
        return switch result.execution {
        case .completed: "Mesuré"
        case .timeout: "Délai dépassé"
        case .cancelled: "Annulé"
        case .error: "Indisponible"
        case .pathChanged: "Connexion modifiée"
        case .skippedExpensive: "Connexion facturée"
        case .skippedConstrained: "Données réduites"
        case .notRun: "À la demande"
        }
    }

    private var statusColor: Color {
        if state == .running { return .bcBlue }
        return switch result.execution {
        case .completed: .green
        case .timeout, .error, .pathChanged: .orange
        case .cancelled, .skippedExpensive, .skippedConstrained, .notRun: .secondary
        }
    }

    private var resultSummary: String {
        switch result.execution {
        case .completed: "La mesure est terminée."
        case .timeout:
            result.mode == .full
                ? "La limite globale de soixante secondes a été atteinte."
                : "La limite globale de vingt secondes a été atteinte."
        case .cancelled: "Le test a été annulé sans résultat partiel publié."
        case .error: "La cible n’a pas produit une réponse exploitable."
        case .pathChanged: "La connexion a changé pendant la mesure ; le résultat a été écarté."
        case .skippedExpensive: "Aucune donnée n’a été transférée sur cette connexion potentiellement facturée."
        case .skippedConstrained: "Aucune donnée n’a été transférée en mode données réduites."
        case .notRun: "Le test n’a pas été lancé."
        }
    }

    private func familyLabel(
        _ family: NetworkPerformanceDiagnostic.ObservedFamily
    ) -> String {
        switch family {
        case .ipv4: "IPv4"
        case .ipv6: "IPv6"
        case .unknown: "Non attribuable"
        }
    }

    private func megabytes(_ bytes: Int) -> String {
        format(Double(bytes) / 1_000_000)
    }
}

#if os(tvOS)
private struct PrivateLinkQRCode: View {
    let url: URL

    var body: some View {
        if let image = Self.makeImage(url.absoluteString) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(18)
                .background(.white, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityLabel("QR du lien privé, valable deux minutes sur cet écran")
        } else {
            ContentUnavailableView(
                "QR indisponible",
                systemImage: "qrcode",
                description: Text("Relancez la création du lien.")
            )
        }
    }

    private static func makeImage(_ value: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(
            by: CGAffineTransform(scaleX: 8, y: 8)
        ) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
#endif

public struct DiagnosticResultsView: View {
    public let report: NativeDiagnosticReport
    public var isRefreshing = false
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

    public init(report: NativeDiagnosticReport, isRefreshing: Bool = false) {
        self.report = report
        self.isRefreshing = isRefreshing
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VerdictCard(report: report, isRefreshing: isRefreshing)
            ConnectionCard(report: report)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                FamilyCard(result: report.ipv4)
                FamilyCard(result: report.ipv6)
            }
            WebSocketCard(result: report.webSocket)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ApplicationDNSCard(result: report.applicationDNS)
                CaptivePortalCard(result: report.captivePortal)
            }
            Text("Une famille IP indisponible est indiquée comme non applicable : elle ne rend pas le diagnostic incomplet. Les latences mesurent des requêtes HTTPS vers le réseau Cloudflare, pas un ping ICMP.")
                .font(.footnote)
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 4)
        }
    }

    private var columns: [GridItem] {
#if os(tvOS)
        [
            GridItem(.flexible(), spacing: 20),
            GridItem(.flexible(), spacing: 20),
        ]
#elseif os(iOS)
        if horizontalSizeClass == .regular {
            [
                GridItem(.flexible(), spacing: 16),
                GridItem(.flexible(), spacing: 16),
            ]
        } else {
            [GridItem(.flexible())]
        }
#else
        [GridItem(.adaptive(minimum: 300), spacing: 16)]
#endif
    }
}

private struct ApplicationDNSCard: View {
    let result: ApplicationDNSDiagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveCardHeader {
                Label("DNS applicatif", systemImage: "textformat.abc.dottedunderline")
                    .font(.headline)
            } status: {
                ProbeExecutionBadge(label: statusLabel, color: statusColor)
            }
            Text(summary)
                .font(.footnote)
                .foregroundStyle(Color.bcSecondaryText)
            if let hostname = result.hostname {
                MetricRow(label: "Nom testé", value: hostname, monospaced: true)
            }
            if !result.resolvedAddresses.isEmpty {
                MetricRow(
                    label: "Adresses résolues",
                    value: result.resolvedAddresses.joined(separator: "\n"),
                    monospaced: true
                )
            }
            if let duration = result.durationMilliseconds {
                MetricRow(
                    label: "Durée de résolution",
                    value: "\(format(duration)) ms",
                    monospaced: true
                )
            }
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("application-dns-result")
    }

    private var summary: String {
        switch result.execution {
        case .completed: "Le résolveur natif Apple a retourné au moins une adresse."
        case .timeout: "La résolution n’a pas répondu dans le délai de trois secondes."
        case .error: "La résolution n’a pas produit de résultat exploitable."
        case .notRun: "Ce contrôle informatif n’a pas été exécuté."
        }
    }

    private var statusLabel: String {
        switch result.execution {
        case .completed: "Résolu"
        case .timeout: "Délai dépassé"
        case .error: "Indisponible"
        case .notRun: "Non exécuté"
        }
    }

    private var statusColor: Color {
        switch result.execution {
        case .completed: .green
        case .timeout, .error: .orange
        case .notRun: .secondary
        }
    }
}

private struct CaptivePortalCard: View {
    let result: CaptivePortalDiagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveCardHeader {
                Label("Portail captif", systemImage: "wifi.exclamationmark")
                    .font(.headline)
            } status: {
                ProbeExecutionBadge(label: statusLabel, color: statusColor)
            }
            Text(summary)
                .font(.footnote)
                .foregroundStyle(Color.bcSecondaryText)
            if let statusCode = result.httpStatusCode {
                MetricRow(label: "Réponse HTTP directe", value: String(statusCode), monospaced: true)
            }
            if let duration = result.durationMilliseconds {
                MetricRow(
                    label: "Durée du contrôle",
                    value: "\(format(duration)) ms",
                    monospaced: true
                )
            }
            Text("La redirection éventuelle n’est jamais suivie. Un contrôle indisponible reste informatif et ne modifie pas le verdict Internet.")
                .font(.caption)
                .foregroundStyle(Color.bcSecondaryText)
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("captive-portal-result")
    }

    private var summary: String {
        switch result.execution {
        case .timeout: "La sonde dédiée n’a pas répondu dans le délai de quatre secondes."
        case .error: "La sonde dédiée n’a pas pu être interrogée."
        case .notRun: "Ce contrôle informatif n’a pas été exécuté."
        case .completed:
            switch result.status {
            case .notDetected: "La réponse vide attendue a été reçue directement."
            case .suspected: "La réponse diffère du contrôle attendu : un portail est possible."
            case .detected: "Une redirection ou une demande d’authentification a été observée."
            case .unknown: "La sonde a répondu, mais le résultat n’est pas concluant."
            }
        }
    }

    private var statusLabel: String {
        switch result.execution {
        case .timeout: "Délai dépassé"
        case .error: "Indisponible"
        case .notRun: "Non exécuté"
        case .completed:
            switch result.status {
            case .notDetected: "Non détecté"
            case .suspected: "Possible"
            case .detected: "Détecté"
            case .unknown: "Non concluant"
            }
        }
    }

    private var statusColor: Color {
        switch result.execution {
        case .timeout, .error: .orange
        case .notRun: .secondary
        case .completed:
            switch result.status {
            case .notDetected: .green
            case .suspected, .unknown: .orange
            case .detected: .red
            }
        }
    }
}

private struct ProbeExecutionBadge: View {
    let label: String
    let color: Color

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct WebSocketCard: View {
    let result: WebSocketDiagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveCardHeader {
                Label("Compatibilité WebSocket", systemImage: "arrow.left.arrow.right.circle")
                    .font(.headline)
            } status: {
                Text(statusLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(statusColor.opacity(0.12), in: Capsule())
            }
            Text("Ouverture et écho uniques vers BoucheCousue. Ce contrôle applicatif est borné et ne modifie pas le verdict Internet.")
                .font(.footnote)
                .foregroundStyle(Color.bcSecondaryText)
            if let roundTrip = result.roundTripMilliseconds {
                MetricRow(
                    label: "Ouverture et aller-retour",
                    value: "\(format(roundTrip)) ms",
                    monospaced: true
                )
            }
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("websocket-result")
    }

    private var statusLabel: String {
        switch result.execution {
        case .completed: "Opérationnel"
        case .timeout: "Délai dépassé"
        case .error: "Échec"
        case .notRun: "Non disponible"
        }
    }

    private var statusColor: Color {
        switch result.execution {
        case .completed: .green
        case .timeout, .error: .orange
        case .notRun: .secondary
        }
    }
}

private struct BrandHeader: View {
    @ScaledMetric(relativeTo: .headline) private var markSize = 38.0

    var body: some View {
        HStack(spacing: 12) {
            Text("B")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: markSize, height: markSize)
                .background(Color.bcBlue, in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel("Logo BoucheCousue")
            VStack(alignment: .leading, spacing: 1) {
                Text("BoucheCousue")
                    .font(.headline)
                Text("Network Check — Apple")
                    .font(.caption)
                    .foregroundStyle(Color.bcSecondaryText)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct VerdictCard: View {
    let report: NativeDiagnosticReport
    let isRefreshing: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 52, height: 52)
                .background(color.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(report.verdict.title)
                    .font(.title2.bold())
                Text(isRefreshing ? "Actualisation en cours…" : subtitle)
                    .foregroundStyle(Color.bcSecondaryText)
                Text("Durée : \(format(report.durationMilliseconds)) ms")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.bcSecondaryText)
            }
            Spacer(minLength: 0)
            if isRefreshing { ProgressView().controlSize(.small) }
        }
        .cardStyle()
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        switch report.verdict {
        case .healthy: "Les sondes Internet disponibles ont répondu."
        case .degraded: "Internet répond, mais une sonde a rencontré une erreur."
        case .offline: "Aucune cible Internet n’a répondu."
        }
    }

    private var icon: String {
        switch report.verdict {
        case .healthy: "checkmark.circle.fill"
        case .degraded: "exclamationmark.triangle.fill"
        case .offline: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch report.verdict {
        case .healthy: .green
        case .degraded: .orange
        case .offline: .red
        }
    }
}

private struct ConnectionCard: View {
    let report: NativeDiagnosticReport

    private var path: NetworkPathSnapshot { report.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connexion utilisée", systemImage: interfaceIcon)
                .font(.headline)
            MetricRow(label: "Interface", value: path.interface.label)
            if !path.displayInterfaceNames.isEmpty {
                MetricRow(
                    label: "Interfaces système",
                    value: path.displayInterfaceNames.joined(separator: ", "),
                    monospaced: true
                )
            }
            MetricRow(label: "État", value: statusLabel)
            MetricRow(label: "IPv4 annoncé par le système", value: yesNo(path.supportsIPv4))
            MetricRow(label: "IPv6 annoncé par le système", value: yesNo(path.supportsIPv6))
            MetricRow(label: "DNS configuré", value: yesNo(path.supportsDNS))
            MetricRow(label: "Tunnel ou VPN", value: path.tunnelAssessment.label)
            MetricRow(
                label: "Relais privé iCloud",
                value: "Non déterminable avec Network.framework"
            )
            if path.isExpensive {
                Label("Connexion potentiellement facturée ou partage de connexion", systemImage: "eurosign.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if path.isConstrained {
                Label("Mode données réduites actif", systemImage: "leaf")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if !report.pathConsistencyNotes.isEmpty {
                Divider()
                Text("Comparaison du chemin et des sondes")
                    .font(.subheadline.weight(.semibold))
                ForEach(report.pathConsistencyNotes) { note in
                    Label(note.message, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(Color.bcSecondaryText)
                }
                Text("Ces écarts sont informatifs et ne modifient pas le verdict.")
                    .font(.caption)
                    .foregroundStyle(Color.bcSecondaryText)
            }
        }
        .cardStyle()
    }

    private var interfaceIcon: String {
        switch path.interface {
        case .wifi: "wifi"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .ethernet: "cable.connector"
        case .loopback: "arrow.triangle.2.circlepath"
        case .other: "network"
        }
    }

    private var statusLabel: String {
        switch path.status {
        case .satisfied: "Disponible"
        case .requiresConnection: "Connexion requise"
        case .unsatisfied: "Indisponible"
        case .unknown: "Non déterminé"
        }
    }
}

private struct FamilyCard: View {
    let result: FamilyDiagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveCardHeader {
                Text(result.family.label)
                    .font(.title3.bold())
            } status: {
                StatusBadge(status: result.status)
            }
            Text(result.message)
                .font(.subheadline)
                .foregroundStyle(Color.bcSecondaryText)
            if let context = result.context {
                MetricRow(label: "Adresse IP de sortie", value: context.ipAddress, monospaced: true)
                MetricRow(label: "ASN", value: context.asn.map { "AS\($0)" } ?? "Non disponible")
                if let asName = context.registration?.asName {
                    MetricRow(label: "Nom ASN", value: asName)
                }
                if let routingRegistry = context.routingRegistry {
                    MetricRow(
                        label: "Registre de routage",
                        value: routingRegistry == "ripencc"
                            ? "RIPE NCC"
                            : routingRegistry.uppercased()
                    )
                }
                if let countryCode = context.registration?.countryCode {
                    MetricRow(label: "Pays déclaré pour l’organisation", value: countryCode)
                }
                MetricRow(label: "Opérateur", value: context.organization ?? "Non disponible")
                if let routedPrefix = context.routedPrefix {
                    MetricRow(label: "Préfixe annoncé", value: routedPrefix, monospaced: true)
                }
                if let source = context.organizationSource ?? context.asnSource {
                    MetricRow(label: "Source opérateur", value: source)
                }
                MetricRow(label: "Point de présence", value: context.pointOfPresence ?? "Non disponible")
                MetricRow(label: "HTTP", value: context.httpProtocol ?? "Non disponible")
                MetricRow(label: "TLS", value: context.tlsVersion ?? "Non disponible")
                if context.observedFamily != result.family {
                    Text("La cible \(result.family.label) a été atteinte avec une sortie \(context.observedFamily.label), ce qui peut indiquer une traduction réseau.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            if let latency = result.latency {
                Divider()
                MetricRow(
                    label: "Latence min. / médiane / max.",
                    value: "\(format(latency.minimumMilliseconds)) / \(format(latency.medianMilliseconds)) / \(format(latency.maximumMilliseconds)) ms",
                    monospaced: true
                )
                MetricRow(
                    label: "Gigue HTTP",
                    value: "\(format(latency.jitterMilliseconds)) ms",
                    monospaced: true
                )
                MetricRow(label: "Échecs", value: "\(result.failures) sur \(result.attempts)")
            }
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("family-\(result.family.rawValue)")
    }
}

private struct StatusBadge: View {
    let status: ProbeStatus

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var label: String {
        switch status {
        case .success: "Accessible"
        case .unavailable: "Non disponible"
        case .failed: "Erreur"
        }
    }

    private var color: Color {
        switch status {
        case .success: .green
        case .unavailable: .orange
        case .failed: .red
        }
    }
}

private struct MetricRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        Group {
            if usesVerticalLayout {
                VStack(alignment: .leading, spacing: 4) {
                    labelText
                    valueText
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    labelText
                    Spacer(minLength: 12)
                    valueText
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var labelText: some View {
        Text(label)
            .font(.subheadline)
            .foregroundStyle(Color.bcSecondaryText)
    }

    @ViewBuilder
    private var valueText: some View {
        if monospaced {
            Text(value)
                .font(.subheadline.monospaced())
        } else {
            Text(value)
                .font(.subheadline.weight(.medium))
        }
    }

    private var usesVerticalLayout: Bool {
        dynamicTypeSize.isAccessibilitySize
            || dynamicTypeSize == .xLarge
            || dynamicTypeSize == .xxLarge
            || dynamicTypeSize == .xxxLarge
    }
}

private struct AdaptiveCardHeader<Title: View, Status: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let title: Title
    private let status: Status

    init(
        @ViewBuilder title: () -> Title,
        @ViewBuilder status: () -> Status
    ) {
        self.title = title()
        self.status = status()
    }

    var body: some View {
        if usesVerticalLayout {
            VStack(alignment: .leading, spacing: 8) {
                title
                status
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                title
                Spacer(minLength: 12)
                status
            }
        }
    }

    private var usesVerticalLayout: Bool {
        dynamicTypeSize.isAccessibilitySize
            || dynamicTypeSize == .xLarge
            || dynamicTypeSize == .xxLarge
            || dynamicTypeSize == .xxxLarge
    }
}

private struct AdaptiveActionGroup<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let spacing: CGFloat
    private let content: Content

    init(
        spacing: CGFloat,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))

        layout {
            content
        }
    }
}

private extension View {
    func cardStyle() -> some View {
        padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.bcCard, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            }
    }
}

private extension Color {
    static let bcBlue = Color(red: 0.08, green: 0.36, blue: 0.88)
    static let bcButtonBlue = Color(red: 0.02, green: 0.24, blue: 0.68)
    static let bcSecondaryText = Color.primary.opacity(0.72)
#if os(tvOS)
    static let bcCanvas = Color.black
    static let bcCard = Color.white.opacity(0.08)
#elseif os(iOS)
    static let bcCanvas = Color(uiColor: .systemGroupedBackground)
    static let bcCard = Color(uiColor: .secondarySystemGroupedBackground)
#else
    static let bcCanvas = Color(nsColor: .windowBackgroundColor)
    static let bcCard = Color(nsColor: .controlBackgroundColor)
#endif
}

private func format(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0)))
}

private func yesNo(_ value: Bool) -> String {
    value ? "Oui" : "Non"
}

#Preview("iPhone — résultat") {
    NetworkCheckRootView(configuration: .staging, client: .preview)
}

#Preview("Résultat déterministe") {
    ScrollView {
        DiagnosticResultsView(report: .preview)
            .padding()
    }
    .background(Color.bcCanvas)
}
