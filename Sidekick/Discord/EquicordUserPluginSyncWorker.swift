import Darwin
import Foundation

nonisolated enum EquicordUserPluginSyncWorker {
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
            let currentManagedDescriptor = try EquicordUserPluginFileSystem.openDirectory(
                named: destinationName,
                relativeTo: parentDescriptor
            )
            defer { close(currentManagedDescriptor) }
            guard try EquicordUserPluginFileSystem.directoryIdentity(of: currentManagedDescriptor) == managedIdentity else {
                throw EquicordUserPluginStoreError.pluginManagedChanged(request.name)
            }
            let currentManagedHash = try EquicordUserPluginScanner.fingerprintPluginFolder(
                directoryDescriptor: currentManagedDescriptor,
                pathForErrors: destinationURL.path
            )
            guard currentManagedHash == request.expectedManagedSHA256 else {
                throw EquicordUserPluginStoreError.pluginManagedChanged(request.name)
            }

            try EquicordUserPluginFileSystem.moveEntry(
                named: destinationName,
                from: parentDescriptor,
                to: backupName,
                in: parentDescriptor
            )
            backupNeedsRestore = true
            let backupDescriptor = try EquicordUserPluginFileSystem.openDirectory(
                named: backupName,
                relativeTo: parentDescriptor
            )
            defer { close(backupDescriptor) }
            try afterManagedFolderMovesToBackup(backupDescriptor)
            let backupIdentity = try EquicordUserPluginFileSystem.directoryIdentity(of: backupDescriptor)
            let backupHash = try EquicordUserPluginScanner.fingerprintPluginFolder(
                directoryDescriptor: backupDescriptor,
                pathForErrors: destinationURL.path
            )
            guard backupIdentity == managedIdentity,
                  backupHash == request.expectedManagedSHA256 else {
                throw EquicordUserPluginStoreError.pluginManagedChanged(request.name)
            }
            try EquicordUserPluginFileSystem.moveEntry(
                named: stagingName,
                from: parentDescriptor,
                to: destinationName,
                in: parentDescriptor
            )
            backupNeedsRestore = false
        } catch {
            let operationError = error
            var recoveryError: Error?
            if backupNeedsRestore {
                do {
                    guard case nil = try EquicordUserPluginFileSystem.entryInfo(
                        named: destinationName,
                        in: parentDescriptor
                    ) else {
                        throw EquicordUserPluginStoreError.pluginRecoveryRequired(
                            parentURL.appendingPathComponent(backupName).path
                        )
                    }
                    try EquicordUserPluginFileSystem.moveEntry(
                        named: backupName,
                        from: parentDescriptor,
                        to: destinationName,
                        in: parentDescriptor
                    )
                    backupNeedsRestore = false
                } catch {
                    recoveryError = EquicordUserPluginStoreError.pluginRecoveryRequired(
                        parentURL.appendingPathComponent(backupName).path
                    )
                }
            }

            do {
                try EquicordUserPluginImportWorker.removeEntry(
                    parentDescriptor: parentDescriptor,
                    name: stagingName
                )
            } catch {
                throw EquicordUserPluginStoreError.pluginSyncCleanupFailed(
                    parentURL.appendingPathComponent(stagingName).path,
                    operationError.localizedDescription,
                    error.localizedDescription
                )
            }
            if let recoveryError { throw recoveryError }
            throw operationError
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
}