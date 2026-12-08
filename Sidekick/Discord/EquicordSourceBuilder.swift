import Foundation

@MainActor
final class EquicordSourceBuilder {
    typealias RunCommand = EquicordSourceRunCommand

    private let fileManager: FileManager
    private let commandRunner: EquicordSourceCommandRunner
    private let executeCommand: RunCommand
    private let supportDirectoryURL: URL
    private let userPluginStore: EquicordUserPluginStore
    private var operationGeneration: UInt64 = 0
    private var sourceOperationActive = false

    let sourceDirectoryURL: URL
    let commandLogURL: URL

    init(
        supportDirectory: URL? = nil,
        tools: EquicordSourceTools? = nil,
        fileManager: FileManager = .default,
        runCommand: RunCommand? = nil
    ) {
        self.fileManager = fileManager
        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        let sidekickSupport = supportDirectory
            ?? applicationSupport.appendingPathComponent("Sidekick", isDirectory: true)
        supportDirectoryURL = sidekickSupport
        let sourceDirectory = sidekickSupport.appendingPathComponent("EquicordSource", isDirectory: true)
        sourceDirectoryURL = sourceDirectory
        commandLogURL = sidekickSupport.appendingPathComponent("EquicordSource.log")
        userPluginStore = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: sidekickSupport
        )

        let commandRunner = EquicordSourceCommandRunner()
        self.commandRunner = commandRunner
        if let runCommand {
            self.executeCommand = runCommand
        } else {
            self.executeCommand = { executable, arguments, directory, generation in
                try await commandRunner.run(
                    executable: executable,
                    arguments: arguments,
                    directory: directory,
                    operationGeneration: generation
                )
            }
        }
        injectedTools = tools
    }

    private let injectedTools: EquicordSourceTools?

    var hasSource: Bool {
        fileManager.fileExists(atPath: sourceDirectoryURL.appendingPathComponent("package.json").path)
    }

    var hasCommandLog: Bool {
        fileManager.fileExists(atPath: commandLogURL.path)
    }

    var canUseCorepackPnpm: Bool {
        if let injectedTools { return injectedTools.corepack != nil }
        return (try? resolveExecutable(named: "corepack")) != nil
    }

    func retainedUserPluginNames() throws -> [String] {
        try requireSourceIdle()
        do {
            return try userPluginStore.enabledPluginNamesForWarning()
        } catch EquicordUserPluginStoreError.unsafePath(_) {
            throw EquicordSourceBuildError.unsafeUserPluginDirectory
        } catch is POSIXError {
            throw EquicordSourceBuildError.unsafeUserPluginDirectory
        }
    }

    func userPlugins() throws -> [EquicordUserPlugin] {
        try requireSourceIdle()
        return try userPluginStore.plugins()
    }

    func userPluginFolderURL(for plugin: EquicordUserPlugin) throws -> URL {
        try requireSourceIdle()
        return try userPluginStore.folderURL(for: plugin)
    }

    func scanUserPlugins(
        in roots: [URL],
        managedFolders: [EquicordUserPluginManagedFolder]
    ) async throws -> EquicordUserPluginScanResult {
        let scanTask = Task.detached(priority: .utility) {
            try EquicordUserPluginScanner.scan(in: roots, managedFolders: managedFolders)
        }
        return try await withTaskCancellationHandler {
            try await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
    }

    func synchronizeUserPlugins(
        _ selections: [EquicordUserPluginSyncSelection]
    ) async throws -> [EquicordUserPluginSyncOutcome] {
        try requireSourceIdle()
        let requests = try selections.map { selection -> EquicordUserPluginSyncRequest in
            guard selection.plugin.name.caseInsensitiveCompare(selection.candidate.name) == .orderedSame else {
                throw EquicordUserPluginStoreError.pluginNameMismatch(selection.plugin.name)
            }
            return EquicordUserPluginSyncRequest(
                name: selection.plugin.name,
                isEnabled: selection.plugin.isEnabled,
                sourceURL: selection.candidate.sourceURL,
                destinationURL: try userPluginStore.folderURL(for: selection.plugin),
                expectedSourceSHA256: selection.candidate.sha256,
                expectedManagedSHA256: selection.expectedManagedSHA256
            )
        }
        guard !requests.isEmpty else { return [] }

        sourceOperationActive = true
        defer { sourceOperationActive = false }
        operationGeneration &+= 1
        let generation = operationGeneration
        let syncTask = Task.detached(priority: .utility) {
            requests.map { request in
                do {
                    let warning = try EquicordUserPluginSynchronizer.synchronize(request)
                    return EquicordUserPluginSyncOutcome(
                        name: request.name,
                        isEnabled: request.isEnabled,
                        sha256: request.expectedSourceSHA256,
                        completion: .synchronized(cleanupWarning: warning)
                    )
                } catch {
                    return EquicordUserPluginSyncOutcome(
                        name: request.name,
                        isEnabled: request.isEnabled,
                        sha256: request.expectedSourceSHA256,
                        completion: .failed(error.localizedDescription)
                    )
            }
        }
        }
        let outcomes = await syncTask.value
        guard generation == operationGeneration, sourceOperationActive else {
            throw CancellationError()
        }
        return outcomes
    }

    @discardableResult
    func importUserPlugin(from sourceURL: URL) async throws -> EquicordUserPlugin {
        try requireSourceIdle()
        return try await userPluginStore.importPlugin(from: sourceURL)
    }

    func setUserPluginEnabled(_ isEnabled: Bool, for plugin: EquicordUserPlugin) throws {
        try requireSourceIdle()
        try userPluginStore.setEnabled(isEnabled, for: plugin)
    }

    func removeUserPlugin(_ plugin: EquicordUserPlugin) async throws {
        try requireSourceIdle()
        sourceOperationActive = true
        defer { sourceOperationActive = false }
        try await userPluginStore.remove(plugin)
    }

    private func requireSourceIdle() throws {
        guard !sourceOperationActive else {
            throw EquicordSourceBuildError.sourceOperationInProgress
        }
    }

    func cancel() {
        let cancelledGeneration = operationGeneration
        operationGeneration &+= 1
        let commandRunner = self.commandRunner
        Task { await commandRunner.cancelCurrent(operationGeneration: cancelledGeneration) }
    }

    func build(
        useCorepackPnpm: Bool = false,
        progress: @escaping (String) -> Void
    ) async throws -> EquicordReleaseArtifact {
        guard !sourceOperationActive else {
            throw EquicordSourceBuildError.sourceOperationInProgress
        }
        sourceOperationActive = true
        defer { sourceOperationActive = false }
        operationGeneration &+= 1
        let generation = operationGeneration
        try fileManager.createDirectory(at: supportDirectoryURL, withIntermediateDirectories: true)
        let session = makeCommandSession(generation: generation)
        try session.beginCommandLog("Equicord development build")
        let tools = try injectedTools ?? resolveTools()
        progress("Checking Git and Node.js versions…")
        try await session.checkGitAndNodeVersions(tools)

        if !hasSource {
            try await cloneSource(using: tools.git, session: session, progress: progress)
        }
        let package = try validateCheckout(at: sourceDirectoryURL)
        try session.checkGeneration()
        let packageManagerExecutable: URL
        let packageManagerArguments: [String]
        let packageManagerCheckDirectory: URL
        if useCorepackPnpm {
            guard let corepack = tools.corepack else {
                throw EquicordSourceBuildError.missingTool("Corepack")
            }
            packageManagerExecutable = corepack
            packageManagerArguments = ["pnpm"]
            packageManagerCheckDirectory = sourceDirectoryURL
        } else {
            packageManagerExecutable = tools.pnpm
            packageManagerArguments = []
            packageManagerCheckDirectory = supportDirectoryURL
        }
        progress(useCorepackPnpm
            ? "Selecting Equicord’s pinned pnpm with Corepack…"
            : "Checking the pinned pnpm version…")
        try await session.checkPnpmVersion(
            packageManagerExecutable,
            required: package.pnpmVersion,
            arguments: packageManagerArguments,
            directory: packageManagerCheckDirectory
        )
        try session.checkGeneration()
        _ = try await userPluginStore.enabledPluginNames()
        progress("Building from enabled Sidekick-managed userplugins without editing Equicord source defaults.")

        progress("Installing locked dependencies from cache where possible…")
        _ = try await session.runCommand(
            packageManagerExecutable,
            packageManagerArguments + ["install", "--frozen-lockfile", "--prefer-offline"],
            sourceDirectoryURL
        )
        try session.checkGeneration()

        let archiveURL = sourceDirectoryURL.appendingPathComponent("dist/desktop.asar")
        try removeGeneratedArchive(at: archiveURL)
        progress("Building Equicord development bundle…")
        _ = try await session.runCommand(
            packageManagerExecutable,
            packageManagerArguments + ["build", "--dev"],
            sourceDirectoryURL
        )
        try session.checkGeneration()

        guard let values = try? archiveURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true else {
            throw EquicordSourceBuildError.buildOutputUnavailable
        }
        let revision = try await session.sourceRevision(using: tools.git)
        try session.checkGeneration()
        return try EquicordReleaseArtifact(
            fileURL: archiveURL,
            version: "dev-\(package.version)",
            lifetime: .retainedSource,
            sourceCommit: revision.commit,
            sourceCommitDate: revision.date
        )
    }

    func pullLatestSource(progress: @escaping (String) -> Void) async throws -> EquicordSourceRevision {
        guard !sourceOperationActive else {
            throw EquicordSourceBuildError.sourceOperationInProgress
        }
        sourceOperationActive = true
        defer { sourceOperationActive = false }
        operationGeneration &+= 1
        let generation = operationGeneration
        try fileManager.createDirectory(at: supportDirectoryURL, withIntermediateDirectories: true)
        let session = makeCommandSession(generation: generation)
        try session.beginCommandLog("Equicord source update")
        guard hasSource else { throw EquicordSourceBuildError.sourceUnavailable }
        let tools = try injectedTools ?? resolveTools()
        _ = try validateCheckout(at: sourceDirectoryURL)
        progress("Checking Git version…")
        try await session.checkGitVersion(tools.git)
        let remote = try await session.runCommand(
            tools.git,
            ["remote", "get-url", "origin"],
            sourceDirectoryURL
        )
        guard EquicordSourceCommandSession.isOfficialEquicordRemote(remote.output) else {
            throw EquicordSourceBuildError.unsafeRemote
        }
        progress("Fast-forwarding Equicord main…")
        _ = try await session.runCommand(
            tools.git,
            ["pull", "--ff-only", "origin", "main"],
            sourceDirectoryURL
        )
        try session.checkGeneration()
        _ = try validateCheckout(at: sourceDirectoryURL)
        let revision = try await session.sourceRevision(using: tools.git)
        try session.checkGeneration()
        return revision
    }

    private func cloneSource(
        using git: URL,
        session: EquicordSourceCommandSession,
        progress: (String) -> Void
    ) async throws {
        try fileManager.createDirectory(at: supportDirectoryURL, withIntermediateDirectories: true)
        let stagingURL = supportDirectoryURL.appendingPathComponent(
            ".EquicordSource-\(UUID().uuidString)",
            isDirectory: true
        )

        do {
            progress("Cloning Equicord main (shallow checkout)…")
            _ = try await session.runCommand(
                git,
                ["clone", "--depth", "1", "--single-branch", "--branch", "main", "https://github.com/Equicord/Equicord.git", stagingURL.path],
                supportDirectoryURL
            )
            try session.checkGeneration()
            _ = try validateCheckout(at: stagingURL)
            guard !fileManager.fileExists(atPath: sourceDirectoryURL.path) else {
                throw EquicordSourceBuildError.sourceDestinationExists
            }
            try session.checkGeneration()
            try fileManager.moveItem(at: stagingURL, to: sourceDirectoryURL)
        } catch {
            do {
                try removeIfPresent(stagingURL)
            } catch {
                throw EquicordSourceBuildError.cleanupFailed(stagingURL.path)
            }
            throw error
        }
    }

    private func makeCommandSession(generation: UInt64) -> EquicordSourceCommandSession {
        EquicordSourceCommandSession(
            executeCommand: executeCommand,
            generation: generation,
            currentGeneration: { [weak self] in self?.operationGeneration ?? 0 },
            supportDirectoryURL: supportDirectoryURL,
            sourceDirectoryURL: sourceDirectoryURL,
            commandLogURL: commandLogURL
        )
    }

    private func validateCheckout(at directory: URL) throws -> (version: String, pnpmVersion: String) {
        let gitDirectory = directory.appendingPathComponent(".git", isDirectory: true)
        let packageURL = directory.appendingPathComponent("package.json")
        guard fileManager.fileExists(atPath: gitDirectory.path),
              let data = try? Data(contentsOf: packageURL),
              let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              package["name"] as? String == "equicord",
              let repository = package["repository"] as? [String: Any],
              repository["url"] as? String == "git+https://github.com/Equicord/Equicord.git",
              let version = package["version"] as? String,
              let packageManager = package["packageManager"] as? String,
              packageManager.hasPrefix("pnpm@"),
              let pnpmVersion = packageManager.dropFirst("pnpm@".count).split(separator: "+").first else {
            throw EquicordSourceBuildError.invalidCheckout
        }
        return (version, String(pnpmVersion))
    }


    private func resolveTools() throws -> EquicordSourceTools {
        EquicordSourceTools(
            git: try resolveExecutable(named: "git"),
            node: try resolveExecutable(named: "node"),
            pnpm: try resolveExecutable(named: "pnpm"),
            corepack: try? resolveExecutable(named: "corepack")
        )
    }

    private func resolveExecutable(named name: String) throws -> URL {
        var directories = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        directories.append(contentsOf: EquicordSourceTools.fallbackSearchDirectories)
        for directory in directories {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        throw EquicordSourceBuildError.missingTool(name)
    }

    private func removeGeneratedArchive(at url: URL) throws {
        try removeIfPresent(url)
    }

    private func removeIfPresent(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try fileManager.removeItem(at: url)
    }
}
