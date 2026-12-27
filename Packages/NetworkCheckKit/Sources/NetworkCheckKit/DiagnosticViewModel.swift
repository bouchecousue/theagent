import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

@MainActor
@Observable
public final class DiagnosticViewModel {
    public enum State: Equatable {
        case idle
        case running
        case loaded
    }

    public struct ShareResult: Equatable, Sendable {
        public let link: PrivateReportLink
        public let copiedAutomatically: Bool
    }

    public enum ShareState: Equatable, Sendable {
        case idle
        case uploading
        case ready(ShareResult)
        case failed(String)
    }

    public enum PerformanceState: Equatable, Sendable {
        case idle
        case running
    }

    public private(set) var state: State = .idle
    public private(set) var report: NativeDiagnosticReport?
    public private(set) var shareState: ShareState = .idle
    public private(set) var performanceState: PerformanceState = .idle
    private let engine: DiagnosticEngine
    private let uploader: AppleReportUploader
    private let performanceProbe: NetworkPerformanceProbe
    private let client: AppleClientMetadata
    private let accessTokenGenerator: @Sendable () -> String
    private var pendingReportID: UUID?
    private var pendingAccessToken: String?
    @ObservationIgnored private var performanceTask: Task<Void, Never>?

    public init(
        engine: DiagnosticEngine,
        uploader: AppleReportUploader,
        client: AppleClientMetadata,
        performanceProbe: NetworkPerformanceProbe = .live(),
        accessTokenGenerator: @escaping @Sendable () -> String = AppleReportUploader.makeAccessToken
    ) {
        self.engine = engine
        self.uploader = uploader
        self.performanceProbe = performanceProbe
        self.client = client
        self.accessTokenGenerator = accessTokenGenerator
    }

    public func runIfNeeded() async {
        guard state == .idle else { return }
        await run()
    }

    public func run() async {
        guard state != .running,
              performanceState != .running,
              shareState != .uploading else { return }
        state = .running
        shareState = .idle
        pendingReportID = nil
        pendingAccessToken = nil
        let completedReport = await engine.run()
        guard !Task.isCancelled else {
            state = report == nil ? .idle : .loaded
            return
        }
        report = completedReport
        state = .loaded
    }

    public func startPerformanceTest(mode: NetworkPerformanceDiagnostic.Mode) {
        guard let report,
              state == .loaded,
              performanceState == .idle,
              shareState == .idle else { return }
        performanceState = .running
        let reportID = report.reportID
        let path = report.path
        let probe = performanceProbe
        performanceTask = Task { [weak self] in
            let result = await probe.run(expectedPath: path, mode: mode)
            guard let self else { return }
            finishPerformanceTest(result, reportID: reportID)
        }
    }

    public func cancelPerformanceTest() {
        guard performanceState == .running else { return }
        performanceTask?.cancel()
    }

    private func finishPerformanceTest(
        _ result: NetworkPerformanceDiagnostic,
        reportID: UUID
    ) {
        defer {
            performanceState = .idle
            performanceTask = nil
        }
        guard let currentReport = report,
              currentReport.reportID == reportID else { return }
        report = currentReport.replacingNetworkPerformance(result)
        pendingReportID = nil
        pendingAccessToken = nil
    }

    public func createPrivateLink() async {
        guard let report,
              performanceState != .running,
              shareState != .uploading else { return }
        if case .ready = shareState { return }
        if pendingReportID != report.reportID || pendingAccessToken == nil {
            pendingReportID = report.reportID
            pendingAccessToken = accessTokenGenerator()
        }
        guard let accessToken = pendingAccessToken else { return }
        shareState = .uploading
        do {
            let link = try await uploader.upload(
                report: report,
                client: client,
                accessToken: accessToken
            )
            try Task.checkCancellation()
            guard self.report?.reportID == report.reportID else { return }
#if os(iOS)
            UIPasteboard.general.url = link.viewURL
            let copiedAutomatically = true
#else
            let copiedAutomatically = false
#endif
            shareState = .ready(ShareResult(
                link: link,
                copiedAutomatically: copiedAutomatically
            ))
        } catch is CancellationError {
            shareState = .idle
        } catch {
            shareState = .failed(
                (error as? LocalizedError)?.errorDescription
                    ?? "Le lien privé n’a pas pu être créé."
            )
        }
    }
}
