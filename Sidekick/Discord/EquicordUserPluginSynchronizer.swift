import Darwin
import Foundation

struct EquicordUserPluginSyncRequest: Sendable {
    let name: String
    let isEnabled: Bool
    let sourceURL: URL
    let destinationURL: URL
    let expectedSourceSHA256: String
    let expectedManagedSHA256: String
}

enum EquicordUserPluginSyncCompletion: Sendable {
    case synchronized(cleanupWarning: String?)
    case failed(String)
}

struct EquicordUserPluginSyncOutcome: Sendable {
    let name: String
    let isEnabled: Bool
    let sha256: String
    let completion: EquicordUserPluginSyncCompletion

    var didSynchronize: Bool {
        if case .synchronized = completion { return true }
        return false
    }
}

enum EquicordUserPluginSynchronizer {
    nonisolated static func synchronize(_ request: EquicordUserPluginSyncRequest) throws -> String? {
        let sameFolder = try validate(request)
        if sameFolder {
            let hash = try EquicordUserPluginScanner.fingerprintPluginFolder(at: request.sourceURL)
            guard hash == request.expectedSourceSHA256 else {
                throw EquicordUserPluginStoreError.pluginSourceChanged(request.sourceURL.path)
            }
            return nil
        }
        return try EquicordUserPluginSyncWorker.synchronize(request)
    }

    nonisolated private static func validate(_ request: EquicordUserPluginSyncRequest) throws -> Bool {
        let sourceURL = request.sourceURL.standardizedFileURL
        let destinationURL = request.destinationURL.standardizedFileURL
        guard EquicordUserPluginScanner.isSafePluginName(request.name) else {
            throw EquicordUserPluginStoreError.invalidPluginName
        }
        guard sourceURL.lastPathComponent.caseInsensitiveCompare(request.name) == .orderedSame else {
            throw EquicordUserPluginStoreError.pluginNameMismatch(request.name)
        }
        guard isSHA256(request.expectedSourceSHA256),
              isSHA256(request.expectedManagedSHA256) else {
            throw EquicordUserPluginStoreError.pluginSourceChanged(sourceURL.path)
        }
        guard EquicordUserPluginFileSystem.fileType(at: sourceURL) == S_IFDIR,
              EquicordUserPluginFileSystem.fileType(at: destinationURL) == S_IFDIR else {
            throw EquicordUserPluginStoreError.pluginNotFound(request.name)
        }

        let sourcePath = sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
        let destinationPath = destinationURL.resolvingSymlinksInPath().standardizedFileURL.path
        if sourcePath == destinationPath { return true }
        guard !EquicordUserPluginFileSystem.containsPath(sourcePath, destinationPath),
              !EquicordUserPluginFileSystem.containsPath(destinationPath, sourcePath) else {
            throw EquicordUserPluginStoreError.unsafePath(sourceURL.path)
        }
        guard EquicordUserPluginFileSystem.hasEntryPoint(in: sourceURL) else {
            throw EquicordUserPluginStoreError.unsupportedPluginFolder
        }
        return false
    }

    nonisolated private static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }
}
