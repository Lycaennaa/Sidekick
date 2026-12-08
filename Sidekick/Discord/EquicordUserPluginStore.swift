import Darwin
import Foundation

struct EquicordUserPlugin: Equatable, Sendable {
    let name: String
    let isEnabled: Bool
}

enum EquicordUserPluginStoreError: LocalizedError {
    case invalidPluginName
    case unsupportedPluginFolder
    case unsafePath(String)
    case pluginAlreadyExists(String)
    case pluginNotFound(String)
    case scanLimitExceeded(String)
    case importLimitExceeded(String)
    case pluginImportCleanupFailed(String, String, String)
    case pluginSyncCleanupFailed(String, String, String)
    case hashLimitExceeded(String)
    case pluginNameMismatch(String)
    case pluginSourceChanged(String)
    case pluginManagedChanged(String)
    case pluginRecoveryRequired(String)
    case pluginBackupCleanupFailed(String)
    case pluginRemovalFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .invalidPluginName:
            return "The selected folder name cannot be used as a userplugin name."
        case .unsupportedPluginFolder:
            return "Choose a userplugin folder with index.ts or index.tsx at its root."
        case .unsafePath(let path):
            return "Sidekick cannot safely use this userplugin path: \(path)"
        case .pluginAlreadyExists(let name):
            return "A userplugin named \(name) is already managed."
        case .pluginNotFound(let name):
            return "The userplugin \(name) is no longer present. Refresh the list and retry."
        case .scanLimitExceeded(let path):
            return "Recursive userplugin detection stopped after reaching its scan limit in \(path). Choose a smaller folder."
        case .importLimitExceeded:
            return "The selected userplugin exceeds Sidekick's limits for folder depth, entry count, file count or total size."
        case .pluginImportCleanupFailed(let path, let importError, let cleanupError):
            return "Plugin import failed: " + importError + " Temporary data remains at " + path + " because cleanup failed: " + cleanupError
        case .pluginSyncCleanupFailed(let path, let syncError, let cleanupError):
            return "Plugin sync failed: " + syncError + " Temporary data remains at " + path + " because cleanup failed: " + cleanupError
        case .hashLimitExceeded(let path):
            return "Sidekick couldn't fingerprint this folder because it exceeded the hashing limits: \(path)"
        case .pluginNameMismatch(let name):
            return "The watched folder name doesn't match the managed userplugin \(name)."
        case .pluginSourceChanged(let path):
            return "The watched source changed while Sidekick was syncing it: \(path). The managed copy was left unchanged."
        case .pluginManagedChanged(let name):
            return "The managed userplugin \(name) changed after discovery. Refresh before syncing it."
        case .pluginRecoveryRequired(let path):
            return "Sidekick could not restore the previous managed plugin. Its recovery copy is at \(path)."
        case .pluginBackupCleanupFailed(let path):
            return "The managed plugin was updated, but Sidekick could not remove its previous copy at \(path)."
        case .pluginRemovalFailed(let name, let reason):
            return "Sidekick couldn't finish removing \(name): \(reason). Some files may remain; retry Remove to finish."
        }
    }
}

@MainActor
final class EquicordUserPluginStore {
    private let sourceDirectoryURL: URL
    private let supportDirectoryURL: URL

    private var enabledDirectoryURL: URL {
        sourceDirectoryURL.appendingPathComponent("src/userplugins", isDirectory: true)
    }

    private var disabledDirectoryURL: URL {
        supportDirectoryURL.appendingPathComponent("EquicordDisabledUserplugins", isDirectory: true)
    }

    init(sourceDirectoryURL: URL, supportDirectoryURL: URL) {
        self.sourceDirectoryURL = sourceDirectoryURL
        self.supportDirectoryURL = supportDirectoryURL
    }

    func plugins() throws -> [EquicordUserPlugin] {
        let enabled = try pluginFolders(in: enabledDirectoryURL, isEnabled: true)
        let disabled = try pluginFolders(in: disabledDirectoryURL, isEnabled: false)
        return (enabled + disabled).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func enabledPluginNames() async throws -> [String] {
        try Task.checkCancellation()
        let directory = enabledDirectoryURL
        let worker = Task.detached(priority: .utility) {
            try EquicordUserPluginScanner.validatedEnabledPluginNames(at: directory)
        }
        let names = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return names
    }

    func enabledPluginNamesForWarning() throws -> [String] {
        guard let directoryDescriptor = try EquicordUserPluginFileSystem.openDirectoryIfPresent(at: enabledDirectoryURL) else {
            return []
        }
        defer { close(directoryDescriptor) }

        let names = try EquicordUserPluginFileSystem.directoryNames(
            in: directoryDescriptor,
            pathForErrors: enabledDirectoryURL.path
        )
        var pluginNames = [String]()
        for name in names where Self.isSafePluginName(name) {
            let pluginDescriptor = try EquicordUserPluginFileSystem.openDirectory(
                named: name,
                relativeTo: directoryDescriptor
            )
            var hasEntryPoint = false
            do {
                defer { close(pluginDescriptor) }
                let pluginPath = enabledDirectoryURL.appendingPathComponent(name, isDirectory: true).path
                for entryPoint in ["index.ts", "index.tsx"] {
                    guard let info = try EquicordUserPluginFileSystem.entryInfo(
                        named: entryPoint,
                        in: pluginDescriptor
                    ) else {
                        continue
                    }
                    let fileType = info.st_mode & S_IFMT
                    if fileType == S_IFLNK {
                        throw EquicordUserPluginStoreError.unsafePath(pluginPath + "/" + entryPoint)
                    }
                    if fileType == S_IFREG { hasEntryPoint = true }
                }
            }
            if hasEntryPoint { pluginNames.append(name) }
        }
        return pluginNames.sorted()
    }

    @discardableResult
    func importPlugin(from sourceURL: URL) async throws -> EquicordUserPlugin {
        try Task.checkCancellation()
        let sourceURL = sourceURL.standardizedFileURL
        let name = sourceURL.lastPathComponent
        guard Self.isSafePluginName(name) else {
            throw EquicordUserPluginStoreError.invalidPluginName
        }
        try ensureDirectory(at: enabledDirectoryURL)

        let existingNames = try plugins().map { $0.name }
        guard !existingNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw EquicordUserPluginStoreError.pluginAlreadyExists(name)
        }

        let parentURL = enabledDirectoryURL
        let parentIdentity = try EquicordUserPluginImportWorker.directoryIdentity(at: parentURL)
        let stagingName = ".sidekick-import-" + UUID().uuidString
        let importTask = Task.detached(priority: .utility) {
            try EquicordUserPluginImportWorker.importPluginFolder(
                from: sourceURL,
                into: parentURL,
                named: name,
                stagingName: stagingName,
                expectedParentIdentity: parentIdentity
            )
        }
        try await withTaskCancellationHandler {
            try await importTask.value
        } onCancel: {
            importTask.cancel()
        }
        return EquicordUserPlugin(name: name, isEnabled: true)
    }

    func setEnabled(_ isEnabled: Bool, for plugin: EquicordUserPlugin) throws {
        guard isEnabled != plugin.isEnabled else { return }
        guard Self.isSafePluginName(plugin.name) else {
            throw EquicordUserPluginStoreError.invalidPluginName
        }

        let sourceDirectory = plugin.isEnabled ? enabledDirectoryURL : disabledDirectoryURL
        let destinationDirectory = isEnabled ? enabledDirectoryURL : disabledDirectoryURL
        guard let sourceDescriptor = try EquicordUserPluginFileSystem.openDirectoryIfPresent(at: sourceDirectory) else {
            throw EquicordUserPluginStoreError.pluginNotFound(plugin.name)
        }
        defer { close(sourceDescriptor) }
        guard let sourceInfo = try EquicordUserPluginFileSystem.entryInfo(named: plugin.name, in: sourceDescriptor),
              sourceInfo.st_mode & S_IFMT == S_IFDIR else {
            throw EquicordUserPluginStoreError.pluginNotFound(plugin.name)
        }
        let pluginDescriptor = try EquicordUserPluginFileSystem.openDirectory(
            named: plugin.name,
            relativeTo: sourceDescriptor
        )
        do {
            defer { close(pluginDescriptor) }
            try validatePluginFolder(
                at: pluginDescriptor,
                path: sourceDirectory.appendingPathComponent(plugin.name, isDirectory: true).path
            )
        }

        try ensureDirectory(at: destinationDirectory)
        let destinationDescriptor = try EquicordUserPluginFileSystem.openDirectory(at: destinationDirectory)
        defer { close(destinationDescriptor) }
        do {
            try EquicordUserPluginFileSystem.moveEntry(
                named: plugin.name,
                from: sourceDescriptor,
                to: plugin.name,
                in: destinationDescriptor
            )
        } catch let error as POSIXError where error.code == .EEXIST {
            throw EquicordUserPluginStoreError.pluginAlreadyExists(plugin.name)
        }
    }

    func remove(_ plugin: EquicordUserPlugin) async throws {
        guard Self.isSafePluginName(plugin.name) else {
            throw EquicordUserPluginStoreError.invalidPluginName
        }
        let directory = plugin.isEnabled ? enabledDirectoryURL : disabledDirectoryURL
        let name = plugin.name
        let removalTask = Task.detached(priority: .utility) {
            do {
                guard try EquicordUserPluginFileSystem.removeEntry(atParent: directory, named: name) else {
                    throw EquicordUserPluginStoreError.pluginNotFound(name)
                }
            } catch let error as EquicordUserPluginStoreError {
                throw error
            } catch {
                throw EquicordUserPluginStoreError.pluginRemovalFailed(name, error.localizedDescription)
            }
        }
        try await removalTask.value
    }

    func folderURL(for plugin: EquicordUserPlugin) throws -> URL {
        guard Self.isSafePluginName(plugin.name) else {
            throw EquicordUserPluginStoreError.invalidPluginName
        }
        let directoryURL = plugin.isEnabled ? enabledDirectoryURL : disabledDirectoryURL
        return directoryURL.appendingPathComponent(plugin.name, isDirectory: true)
    }

    private func pluginFolders(in directoryURL: URL, isEnabled: Bool) throws -> [EquicordUserPlugin] {
        guard let directoryDescriptor = try EquicordUserPluginFileSystem.openDirectoryIfPresent(at: directoryURL) else {
            return []
        }
        defer { close(directoryDescriptor) }
        let names = try EquicordUserPluginFileSystem.directoryNames(
            in: directoryDescriptor,
            pathForErrors: directoryURL.path
        )
        return names.filter(Self.isSafePluginName).map {
            EquicordUserPlugin(name: $0, isEnabled: isEnabled)
        }
    }

    private func validatePluginFolder(at directoryDescriptor: Int32, path: String) throws {
        var hasEntryPoint = false
        for name in ["index.ts", "index.tsx"] {
            guard let info = try EquicordUserPluginFileSystem.entryInfo(named: name, in: directoryDescriptor) else {
                continue
            }
            let fileType = info.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw EquicordUserPluginStoreError.unsafePath(path + "/" + name)
            }
            if fileType == S_IFREG { hasEntryPoint = true }
        }
        guard hasEntryPoint else { throw EquicordUserPluginStoreError.unsupportedPluginFolder }
        _ = try EquicordUserPluginScanner.fingerprintPluginFolder(
            directoryDescriptor: directoryDescriptor,
            pathForErrors: path
        )
    }

    private func ensureDirectory(at directoryURL: URL) throws {
        let mode: mode_t = directoryURL.standardizedFileURL == enabledDirectoryURL.standardizedFileURL
            ? mode_t(0o755)
            : mode_t(0o700)
        let descriptor = try EquicordUserPluginFileSystem.openDirectory(
            at: directoryURL,
            createIntermediateDirectories: true,
            mode: mode
        )
        close(descriptor)
    }

    private static func isSafePluginName(_ name: String) -> Bool {
        EquicordUserPluginScanner.isSafePluginName(name)
    }
}