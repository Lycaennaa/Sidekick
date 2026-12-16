import Foundation
import OSLog

@MainActor
final class GatekeeperApplicationLocator: NSObject {
    private static let maximumCandidateCount = 16
    private static let searchTimeout: Duration = .seconds(4)
    typealias SpotlightLookup = @MainActor (String) async -> [URL]?
    typealias RegisteredApplicationsLookup = @MainActor () async -> [URL]?

    private let spotlightLookup: SpotlightLookup?
    private let registeredApplicationsLookup: RegisteredApplicationsLookup?
    private var activeQuery: NSMetadataQuery?
    private var activeFileName: String?
    private var activeGeneration: UInt64 = 0
    private var continuation: CheckedContinuation<[URL]?, Never>?
    private var timeoutTask: Task<Void, Never>?

    init(
        spotlightLookup: SpotlightLookup? = nil,
        registeredApplicationsLookup: RegisteredApplicationsLookup? = nil
    ) {
        self.spotlightLookup = spotlightLookup
        self.registeredApplicationsLookup = registeredApplicationsLookup
        super.init()
    }

    func locateApplications(named fileName: String) async -> [URL]? {
        async let spotlightResults = searchSpotlight(named: fileName)
        async let registeredApplications = searchRegisteredApplications()
        let (spotlight, registered) = await (spotlightResults, registeredApplications)
        guard !Task.isCancelled else { return nil }
        guard spotlight != nil || registered != nil else { return nil }

        var seenPaths = Set<String>()
        var matches: [URL] = []
        for candidate in (spotlight ?? []) + (registered ?? []) {
            let applicationURL = candidate.standardizedFileURL
            guard applicationURL.isFileURL,
                  applicationURL.lastPathComponent.caseInsensitiveCompare(fileName) == .orderedSame,
                  FinderRunningApplicationLookup.isApplicationBundle(applicationURL) else {
                continue
            }
            let path = FinderRunningApplicationLookup.normalizedPath(applicationURL)
            if seenPaths.insert(path).inserted {
                matches.append(applicationURL)
            }
        }
        return matches
    }

    private func searchSpotlight(named fileName: String) async -> [URL]? {
        if let spotlightLookup {
            return await spotlightLookup(fileName)
        }
        return await locateApplicationsUsingSpotlight(named: fileName)
    }

    private func searchRegisteredApplications() async -> [URL]? {
        if let registeredApplicationsLookup {
            return await registeredApplicationsLookup()
        }
        return await LaunchServicesApplicationDiscovery.shared.applications()?.map(\.url)
    }

    private func locateApplicationsUsingSpotlight(named fileName: String) async -> [URL]? {
        guard fileName.lowercased().hasSuffix(".app"),
              URL(fileURLWithPath: fileName).lastPathComponent == fileName,
              continuation == nil else {
            return nil
        }

        activeGeneration &+= 1
        let generation = activeGeneration
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[URL]?, Never>) in
                self.continuation = continuation
                self.activeFileName = fileName

                let query = NSMetadataQuery()
                self.activeQuery = query
                query.searchScopes = [NSMetadataQueryLocalComputerScope]
                query.predicate = NSPredicate(
                    format: "%K == %@",
                    NSMetadataItemFSNameKey,
                    fileName
                )
                query.notificationBatchingInterval = 0.1
                query.operationQueue = .main
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(queryDidFinishGathering(_:)),
                    name: Notification.Name.NSMetadataQueryDidFinishGathering,
                    object: query
                )

                self.timeoutTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: Self.searchTimeout)
                    } catch {
                        return
                    }
                    self?.finish(generation: generation, completed: false)
                }

                guard query.start() else {
                    self.finish(generation: generation, completed: false)
                    return
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(generation: generation, completed: false)
            }
        }
    }

    @objc private func queryDidFinishGathering(_ notification: Notification) {
        guard let query = notification.object as? NSMetadataQuery,
              let activeQuery,
              query === activeQuery else {
            return
        }
        finish(generation: activeGeneration, completed: true)
    }

    private func finish(generation: UInt64, completed: Bool) {
        guard activeGeneration == generation,
              let continuation,
              let query = activeQuery,
              let activeFileName else {
            return
        }

        timeoutTask?.cancel()
        timeoutTask = nil

        var locatedApplications: [URL]?
        if completed {
            query.disableUpdates()
            let resultCount = query.resultCount
            if resultCount <= Self.maximumCandidateCount {
                var seenPaths = Set<String>()
                var candidates: [URL] = []
                for index in 0..<resultCount {
                    guard let item = query.result(at: index) as? NSMetadataItem,
                          let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                          url.isFileURL,
                          url.lastPathComponent.caseInsensitiveCompare(activeFileName) == .orderedSame,
                          FinderRunningApplicationLookup.isApplicationBundle(url) else {
                        continue
                    }
                    let path = FinderRunningApplicationLookup.normalizedPath(url)
                    guard seenPaths.insert(path).inserted else { continue }
                    candidates.append(url.standardizedFileURL)
                }
                locatedApplications = candidates
            } else {
                FinderOpenTrashAlertReader.logger.info(
                    "Gatekeeper app lookup returned too many same-name candidates"
                )
            }
        } else {
            FinderOpenTrashAlertReader.logger.info(
                "Gatekeeper app lookup did not finish before its result deadline"
            )
        }

        query.stop()
        NotificationCenter.default.removeObserver(
            self,
            name: Notification.Name.NSMetadataQueryDidFinishGathering,
            object: query
        )
        activeQuery = nil
        self.activeFileName = nil
        self.continuation = nil
        continuation.resume(returning: locatedApplications)
    }
}
