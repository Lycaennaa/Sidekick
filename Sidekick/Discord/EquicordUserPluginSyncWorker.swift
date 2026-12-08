import Darwin
import Foundation

nonisolated enum EquicordUserPluginSyncWorker {
    private struct SynchronizationContext {
        let request: EquicordUserPluginSyncRequest
        let destinationURL: URL
        let parentURL: URL
        let destinationName: String
        let stagingName: String
        let backupName: String
        let parentDescriptor: Int32
        let managedIdentity: EquicordUserPluginFileSystem.DirectoryIdentity
    }

    static func synchronize(
        _ request: EquicordUserPluginSyncRequest,
        afterManagedFolderMovesToBackup: (Int32) throws -> Void = { _ in }
    ) throws -> String? {
        let destinationURL = request.destinationURL.standardizedFileURL
        let parentURL = destinationURL.deletingLastPathComponent()
        let destinationName = destinationURL.lastPathComponent
        let stagingName = ".sidekick-sync-" + UUID().uuidString
        let backupName = ".sidekick-previous-" + UUID().uuidString
        let parentDescriptor = try EquicordUserPluginFileSystem.openDirectory(at: parentURL)
        defer { close(parentDescriptor) }

        let managedDescriptor = try EquicordUserPluginFileSystem.openDirectory(
            named: destinationName,
            relativeTo: parentDescriptor
        )
        defer { close(managedDescriptor) }
        let managedIdentity = try EquicordUserPluginFileSystem.directoryIdentity(of: managedDescriptor)
        let managedHash = try EquicordUserPluginScanner.fingerprintPluginFolder(
            directoryDescriptor: managedDescriptor,
            pathForErrors: destinationURL.path
        )
        guard managedHash == request.expectedManagedSHA256 else {
            throw EquicordUserPluginStoreError.pluginManagedChanged(request.name)
        }

        try EquicordUserPluginFileSystem.createDirectory(named: stagingName, under: parentDescriptor)
        let stagingDescriptor = try EquicordUserPluginFileSystem.openDirectory(
            named: stagingName,
            relativeTo: parentDescriptor
        )
        defer { close(stagingDescriptor) }

        let context = SynchronizationContext(
            request: request,
            destinationURL: destinationURL,
            parentURL: parentURL,
            destinationName: destinationName,
            stagingName: stagingName,
            backupName: backupName,
            parentDescriptor: parentDescriptor,
            managedIdentity: managedIdentity
        )
        var backupNeedsRestore = false
        do {
            try EquicordUserPluginImportWorker.copyFolderContents(
                from: request.sourceURL,
                into: stagingDescriptor
            )
            let stagedHash = try EquicordUserPluginScanner.fingerprintPluginFolder(
                directoryDescriptor: stagingDescriptor,
                pathForErrors: request.sourceURL.path
            )
            guard stagedHash == request.expectedSourceSHA256 else {
                throw EquicordUserPluginStoreError.pluginSourceChanged(request.sourceURL.path)
            }

            try Task.checkCancellation()
            try verifyCurrentManagedFolder(context)
            try promoteStagedFolder(
                context,
                afterManagedFolderMovesToBackup: afterManagedFolderMovesToBackup,
                backupNeedsRestore: &backupNeedsRestore
            )
        } catch {
            try recoverFailedSynchronization(
                operationError: error,
                context: context,
                backupNeedsRestore: backupNeedsRestore
            )
        }

        do {
            try EquicordUserPluginImportWorker.removeEntry(
                parentDescriptor: parentDescriptor,
                name: backupName
            )
            return nil
        } catch {
            return EquicordUserPluginStoreError.pluginBackupCleanupFailed(
                parentURL.appendingPathComponent(backupName).path
            ).localizedDescription
        }
    }

    private static func verifyCurrentManagedFolder(_ context: SynchronizationContext) throws {
        let currentManagedDescriptor = try EquicordUserPluginFileSystem.openDirectory(
            named: context.destinationName,
            relativeTo: context.parentDescriptor
        )
        defer { close(currentManagedDescriptor) }
        guard try EquicordUserPluginFileSystem.directoryIdentity(of: currentManagedDescriptor) == context.managedIdentity else {
            throw EquicordUserPluginStoreError.pluginManagedChanged(context.request.name)
        }
        let currentManagedHash = try EquicordUserPluginScanner.fingerprintPluginFolder(
            directoryDescriptor: currentManagedDescriptor,
            pathForErrors: context.destinationURL.path
        )
        guard currentManagedHash == context.request.expectedManagedSHA256 else {
            throw EquicordUserPluginStoreError.pluginManagedChanged(context.request.name)
        }
    }

    private static func promoteStagedFolder(
        _ context: SynchronizationContext,
        afterManagedFolderMovesToBackup: (Int32) throws -> Void,
        backupNeedsRestore: inout Bool
    ) throws {
        try EquicordUserPluginFileSystem.moveEntry(
            named: context.destinationName,
            from: context.parentDescriptor,
            to: context.backupName,
            in: context.parentDescriptor
        )
        backupNeedsRestore = true
        let backupDescriptor = try EquicordUserPluginFileSystem.openDirectory(
            named: context.backupName,
            relativeTo: context.parentDescriptor
        )
        defer { close(backupDescriptor) }
        try afterManagedFolderMovesToBackup(backupDescriptor)
        let backupIdentity = try EquicordUserPluginFileSystem.directoryIdentity(of: backupDescriptor)
        let backupHash = try EquicordUserPluginScanner.fingerprintPluginFolder(
            directoryDescriptor: backupDescriptor,
            pathForErrors: context.destinationURL.path
        )
        guard backupIdentity == context.managedIdentity,
              backupHash == context.request.expectedManagedSHA256 else {
            throw EquicordUserPluginStoreError.pluginManagedChanged(context.request.name)
        }
        try EquicordUserPluginFileSystem.moveEntry(
            named: context.stagingName,
            from: context.parentDescriptor,
            to: context.destinationName,
            in: context.parentDescriptor
        )
        backupNeedsRestore = false
    }

    private static func recoverFailedSynchronization(
        operationError: Error,
        context: SynchronizationContext,
        backupNeedsRestore: Bool
    ) throws -> Never {
        var recoveryError: Error?
        if backupNeedsRestore {
            do {
                guard case nil = try EquicordUserPluginFileSystem.entryInfo(
                    named: context.destinationName,
                    in: context.parentDescriptor
                ) else {
                    throw EquicordUserPluginStoreError.pluginRecoveryRequired(
                        context.parentURL.appendingPathComponent(context.backupName).path
                    )
                }
                try EquicordUserPluginFileSystem.moveEntry(
                    named: context.backupName,
                    from: context.parentDescriptor,
                    to: context.destinationName,
                    in: context.parentDescriptor
                )
            } catch {
                recoveryError = EquicordUserPluginStoreError.pluginRecoveryRequired(
                    context.parentURL.appendingPathComponent(context.backupName).path
                )
            }
        }

        do {
            try EquicordUserPluginImportWorker.removeEntry(
                parentDescriptor: context.parentDescriptor,
                name: context.stagingName
            )
        } catch {
            throw EquicordUserPluginStoreError.pluginSyncCleanupFailed(
                context.parentURL.appendingPathComponent(context.stagingName).path,
                operationError.localizedDescription,
                error.localizedDescription
            )
        }
        if let recoveryError { throw recoveryError }
        throw operationError
    }
}
