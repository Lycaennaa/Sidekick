import Darwin
import Foundation
import XCTest

private final class TrackingDirectoryEnumerator: EquicordUserPluginDirectoryEnumerating {
    private let platformEnumerator: EquicordFileManagerUserPluginDirectoryEnumerator
    var directoryReadCounts = [String: Int]()
    var virtualEntryCounts = [String: Int]()
    var enumeratedEntryCounts = [String: Int]()

    init(fileManager: FileManager = .default) {
        platformEnumerator = EquicordFileManagerUserPluginDirectoryEnumerator(fileManager: fileManager)
    }

    func enumerateDirectChildren(
        of directoryURL: URL,
        options: FileManager.DirectoryEnumerationOptions,
        visit: (URL) throws -> Void
    ) throws {
        let path = directoryURL.standardizedFileURL.path
        directoryReadCounts[path, default: 0] += 1
        if let count = virtualEntryCounts[path] {
            for index in 0..<count {
                enumeratedEntryCounts[path, default: 0] += 1
                try visit(directoryURL.appendingPathComponent("virtual-\(index)"))
            }
            return
        }
        try platformEnumerator.enumerateDirectChildren(of: directoryURL, options: options) { childURL in
            enumeratedEntryCounts[path, default: 0] += 1
            try visit(childURL)
        }
    }
}

@MainActor
final class EquicordUserPluginStoreTests: XCTestCase {

    func testImportRejectsFoldersOverTheFileCountLimitWithoutPromotion() async throws {
        let root = try makeTestRoot(named: "EquicordUserPluginImportLimitTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let supportDirectory = root.appendingPathComponent("Sidekick", isDirectory: true)
        let sourceDirectory = supportDirectory.appendingPathComponent("EquicordSource", isDirectory: true)
        let pluginFolder = try makePlugin(
            named: "TooManyFiles",
            contents: "export const entryPoint = true;",
            in: root
        )
        for index in 0..<EquicordUserPluginScanner.maximumFilesPerPlugin {
            let fileURL = pluginFolder.appendingPathComponent("extra-" + String(index) + ".ts")
            XCTAssertTrue(FileManager.default.createFile(atPath: fileURL.path, contents: Data()))
        }
        let store = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: supportDirectory
        )

        do {
            _ = try await store.importPlugin(from: pluginFolder)
            XCTFail("An import over the file-count limit must not be promoted.")
        } catch let storeError as EquicordUserPluginStoreError {
            guard case EquicordUserPluginStoreError.importLimitExceeded(_) = storeError else {
                XCTFail("The store should report its import limit.")
                return
            }
        } catch {
            XCTFail("Expected an import-limit error.")
        }

        let managedParent = sourceDirectory.appendingPathComponent("src/userplugins", isDirectory: true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: managedParent.path).isEmpty)
        XCTAssertTrue(try store.plugins().isEmpty)
    }

    func testCancelledImportBeforeCopyLeavesNoManagedPlugin() async throws {
        let root = try makeTestRoot(named: "EquicordUserPluginCancelledImportTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let supportDirectory = root.appendingPathComponent("Sidekick", isDirectory: true)
        let sourceDirectory = supportDirectory.appendingPathComponent("EquicordSource", isDirectory: true)
        let pluginFolder = try makePlugin(
            named: "CancelledPlugin",
            contents: "export const cancelled = true;",
            in: root
        )
        let store = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: supportDirectory
        )
        let importTask = Task { try await store.importPlugin(from: pluginFolder) }
        importTask.cancel()

        do {
            _ = try await importTask.value
            XCTFail("A cancelled import must not commit a managed plugin.")
        } catch is CancellationError {
        }
        catch {
            XCTFail("Expected cancellation to stop plugin import.")
        }
        XCTAssertTrue(try store.plugins().isEmpty)
    }

    func testSynchronizerRestoresManagedFolderWhenItsFingerprintChanged() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginSyncRollbackTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceContents = "export const version = \"new\";"
        let managedContents = "export const version = \"old\";"
        let source = try makePlugin(named: "SamplePlugin", contents: sourceContents, in: root.appendingPathComponent("watched"))
        let managedParent = root.appendingPathComponent("managed", isDirectory: true)
        let destination = try makePlugin(named: "SamplePlugin", contents: managedContents, in: managedParent)
        let sourceHash = try EquicordUserPluginScanner.fingerprintPluginFolder(at: source)
        let managedHash = try EquicordUserPluginScanner.fingerprintPluginFolder(at: destination)
        XCTAssertNotEqual(sourceHash, managedHash)
        let request = EquicordUserPluginSyncRequest(
            name: "SamplePlugin",
            isEnabled: true,
            sourceURL: source,
            destinationURL: destination,
            expectedSourceSHA256: sourceHash,
            expectedManagedSHA256: sourceHash
        )

        XCTAssertThrowsError(try EquicordUserPluginSynchronizer.synchronize(request)) { error in
            guard let storeError = error as? EquicordUserPluginStoreError else {
                XCTFail("The synchronizer should report that the managed copy changed.")
                return
            }
            guard case EquicordUserPluginStoreError.pluginManagedChanged("SamplePlugin") = storeError else {
                XCTFail("The synchronizer should reject the unexpected managed fingerprint.")
                return
            }
        }
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("index.tsx"), encoding: .utf8),
            managedContents
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: managedParent.path), ["SamplePlugin"])
    }

    func testScannerReadsNestedWatchedRootOnlyOnce() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginNestedScanTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let parent = root.appendingPathComponent("Parent", isDirectory: true)
        let nested = parent.appendingPathComponent("Nested", isDirectory: true)
        let pluginParent = nested.appendingPathComponent("Group", isDirectory: true)
        let plugin = try makePlugin(
            named: "SamplePlugin",
            contents: "export default definePlugin({ name: \"SamplePlugin\" });",
            in: pluginParent
        )
        let enumerator = TrackingDirectoryEnumerator(fileManager: FileManager.default)

        let result = try EquicordUserPluginScanner.scan(
            in: [nested, parent],
            managedFolders: [],
            directoryEnumerator: enumerator
        )

        XCTAssertEqual(result.candidates.map(\.sourceURL.path), [plugin.path])
        XCTAssertEqual(enumerator.directoryReadCounts[nested.path] ?? 0, 1)

    }

    func testScannerEnforcesEntryLimitAcrossWatchedRoots() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginScanLimitTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let firstRoot = root.appendingPathComponent("First", isDirectory: true)
        let secondRoot = root.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let entriesPerRoot = 10_001
        let enumerator = TrackingDirectoryEnumerator()
        enumerator.virtualEntryCounts[firstRoot.path] = entriesPerRoot
        enumerator.virtualEntryCounts[secondRoot.path] = entriesPerRoot

        XCTAssertThrowsError(try EquicordUserPluginScanner.scan(
            in: [firstRoot, secondRoot],
            managedFolders: [],
            directoryEnumerator: enumerator
        )) { error in
            guard let storeError = error as? EquicordUserPluginStoreError else {
                XCTFail("The scanner should reject a scan that exceeds its aggregate entry limit.")
                return
            }
            guard case let EquicordUserPluginStoreError.scanLimitExceeded(path) = storeError else {
                XCTFail("The scanner should report the aggregate scan limit.")
                return
            }
            XCTAssertEqual(path, secondRoot.path)
        }

        XCTAssertEqual(enumerator.enumeratedEntryCounts[firstRoot.path] ?? 0, entriesPerRoot)
        XCTAssertEqual(enumerator.enumeratedEntryCounts[secondRoot.path] ?? 0, 10_000)
    }

    func testScannerDoesNotDiscoverPluginsBeyondMaximumDepth() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginDepthTests")
        defer { try? FileManager.default.removeItem(at: root) }

        var levelEleven = root
        for index in 0..<11 {
            levelEleven.appendPathComponent("Level\(index)", isDirectory: true)
        }
        let withinLimit = try makePlugin(
            named: "WithinLimit",
            contents: "export const depth = 12;",
            in: levelEleven
        )
        let beyondLimitParent = levelEleven.appendingPathComponent("Level11", isDirectory: true)
        let beyondLimit = try makePlugin(
            named: "BeyondLimit",
            contents: "export const depth = 13;",
            in: beyondLimitParent
        )

        let result = try EquicordUserPluginScanner.scan(in: [root], managedFolders: [])

        XCTAssertEqual(result.candidates.map(\.sourceURL.path), [withinLimit.path])
        XCTAssertFalse(result.candidates.contains { $0.name == beyondLimit.lastPathComponent })
    }

    func testSymlinkedCheckoutAncestorBlocksManagedPluginOperations() async throws {
        let root = try makeTestRoot(named: "EquicordUserPluginManagedAncestorSymlinkTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let supportDirectory = root.appendingPathComponent("Sidekick", isDirectory: true)
        let sourceDirectory = supportDirectory.appendingPathComponent("EquicordSource", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let externalSource = root.appendingPathComponent("ExternalSource", isDirectory: true)
        let externalManagedParent = externalSource.appendingPathComponent("src/userplugins", isDirectory: true)
        let externalPlugin = try makePlugin(
            named: "ExternalPlugin",
            contents: "export const external = true;",
            in: externalManagedParent
        )
        try FileManager.default.createSymbolicLink(
            at: sourceDirectory.appendingPathComponent("src", isDirectory: true),
            withDestinationURL: externalSource.appendingPathComponent("src", isDirectory: true)
        )
        let incomingPlugin = try makePlugin(
            named: "IncomingPlugin",
            contents: "export const incoming = true;",
            in: root
        )
        let store = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: supportDirectory
        )

        XCTAssertThrowsError(try store.plugins()) { XCTAssertTrue($0 is POSIXError) }
        do {
            try await store.remove(EquicordUserPlugin(name: "ExternalPlugin", isEnabled: true))
            XCTFail("Removal must refuse a symlinked managed-root ancestor.")
        } catch let error as EquicordUserPluginStoreError {
            guard case .pluginRemovalFailed("ExternalPlugin", _) = error else {
                XCTFail("Expected the removal worker to report a failed managed-root open.")
                return
            }
        }
        do {
            _ = try await store.importPlugin(from: incomingPlugin)
            XCTFail("Import must refuse a symlinked managed-root ancestor.")
        } catch is POSIXError {
        } catch {
            XCTFail("Expected the managed-root no-follow check to reject import.")
        }

        XCTAssertEqual(
            try String(contentsOf: externalPlugin.appendingPathComponent("index.tsx"), encoding: .utf8),
            "export const external = true;"
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: externalManagedParent.path), ["ExternalPlugin"])
    }

    func testSynchronizerCannotReplacePluginOutsideSymlinkedManagedRoot() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginSyncAncestorSymlinkTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDirectory = root.appendingPathComponent("EquicordSource", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let externalSource = root.appendingPathComponent("ExternalSource", isDirectory: true)
        let externalManagedParent = externalSource.appendingPathComponent("src/userplugins", isDirectory: true)
        let managedPlugin = try makePlugin(
            named: "SamplePlugin",
            contents: "export const version = \"old\";",
            in: externalManagedParent
        )
        let watchedPlugin = try makePlugin(
            named: "SamplePlugin",
            contents: "export const version = \"new\";",
            in: root.appendingPathComponent("Watched", isDirectory: true)
        )
        try FileManager.default.createSymbolicLink(
            at: sourceDirectory.appendingPathComponent("src", isDirectory: true),
            withDestinationURL: externalSource.appendingPathComponent("src", isDirectory: true)
        )
        let destination = sourceDirectory
            .appendingPathComponent("src/userplugins", isDirectory: true)
            .appendingPathComponent("SamplePlugin", isDirectory: true)
        let request = EquicordUserPluginSyncRequest(
            name: "SamplePlugin",
            isEnabled: true,
            sourceURL: watchedPlugin,
            destinationURL: destination,
            expectedSourceSHA256: try EquicordUserPluginScanner.fingerprintPluginFolder(at: watchedPlugin),
            expectedManagedSHA256: try EquicordUserPluginScanner.fingerprintPluginFolder(at: managedPlugin)
        )

        XCTAssertThrowsError(try EquicordUserPluginSynchronizer.synchronize(request)) {
            XCTAssertTrue($0 is POSIXError)
        }
        XCTAssertEqual(
            try String(contentsOf: managedPlugin.appendingPathComponent("index.tsx"), encoding: .utf8),
            "export const version = \"old\";"
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: externalManagedParent.path), ["SamplePlugin"])
    }

    func testSynchronizerRejectsWatchedPluginBeyondDepthLimitBeforePromotion() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginSyncDepthTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let watchedPlugin = try makePlugin(
            named: "SamplePlugin",
            contents: "export const version = \"new\";",
            in: root.appendingPathComponent("Watched", isDirectory: true)
        )
        var tooDeep = watchedPlugin
        for index in 0...EquicordUserPluginScanner.maximumDepth {
            tooDeep.appendPathComponent("Level\(index)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: tooDeep, withIntermediateDirectories: true)
        try "export const tooDeep = true;".write(
            to: tooDeep.appendingPathComponent("extra.ts"),
            atomically: true,
            encoding: .utf8
        )
        let managedParent = root.appendingPathComponent("Managed", isDirectory: true)
        let managedPlugin = try makePlugin(
            named: "SamplePlugin",
            contents: "export const version = \"old\";",
            in: managedParent
        )
        let request = EquicordUserPluginSyncRequest(
            name: "SamplePlugin",
            isEnabled: true,
            sourceURL: watchedPlugin,
            destinationURL: managedPlugin,
            expectedSourceSHA256: String(repeating: "0", count: 64),
            expectedManagedSHA256: try EquicordUserPluginScanner.fingerprintPluginFolder(at: managedPlugin)
        )

        XCTAssertThrowsError(try EquicordUserPluginSynchronizer.synchronize(request)) { error in
            guard let storeError = error as? EquicordUserPluginStoreError,
                  case .importLimitExceeded(_) = storeError else {
                XCTFail("Sync must reject a source beyond the same depth limit used by import.")
                return
            }
        }
        XCTAssertEqual(
            try String(contentsOf: managedPlugin.appendingPathComponent("index.tsx"), encoding: .utf8),
            "export const version = \"old\";"
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: managedParent.path), ["SamplePlugin"])
    }

    private func makeTestRoot(named name: String) throws -> URL {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let root = projectRoot.appendingPathComponent(
            "build/TestArtifacts/\(name)-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makePlugin(named name: String, contents: String, in parent: URL) throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let plugin = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try contents.write(
            to: plugin.appendingPathComponent("index.tsx"),
            atomically: true,
            encoding: .utf8
        )
        return plugin
    }
}

extension EquicordUserPluginStoreTests {
    func testImportDisableEnableAndRemoveUseRetainedSourceFolders() async throws {
        let root = try makeTestRoot(named: "EquicordUserPluginStoreTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let supportDirectory = root.appendingPathComponent("Sidekick", isDirectory: true)
        let sourceDirectory = supportDirectory.appendingPathComponent("EquicordSource", isDirectory: true)
        let pluginFolder = try makePlugin(
            named: "SamplePlugin",
            contents: "export default definePlugin({ name: \"SamplePlugin\" });",
            in: root
        )

        let store = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: supportDirectory
        )
        let imported = try await store.importPlugin(from: pluginFolder)
        XCTAssertEqual(imported, EquicordUserPlugin(name: "SamplePlugin", isEnabled: true))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: sourceDirectory.appendingPathComponent("src/userplugins/SamplePlugin/index.tsx").path
        ))

        try store.setEnabled(false, for: imported)
        let disabled = try XCTUnwrap(store.plugins().first)
        XCTAssertEqual(disabled, EquicordUserPlugin(name: "SamplePlugin", isEnabled: false))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: sourceDirectory.appendingPathComponent("src/userplugins/SamplePlugin").path
        ))

        try store.setEnabled(true, for: disabled)
        let enabled = try XCTUnwrap(store.plugins().first)
        let enabledNames = try await store.enabledPluginNames()
        XCTAssertEqual(enabledNames, ["SamplePlugin"])
        XCTAssertEqual(enabled, imported)
        try await store.remove(enabled)
        XCTAssertTrue(try store.plugins().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: sourceDirectory.appendingPathComponent("src/userplugins/SamplePlugin").path
        ))
    }

    func testManagedPluginListingCountsNonDirectoryEntriesTowardLimit() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginListingLimitTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let directory = root.appendingPathComponent("src/userplugins", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0..<4 {
            try Data("junk".utf8).write(to: directory.appendingPathComponent("junk-\(index).txt"))
        }

        let directoryDescriptor = try EquicordUserPluginFileSystem.openDirectory(at: directory)
        defer { close(directoryDescriptor) }

        XCTAssertThrowsError(try EquicordUserPluginFileSystem.directoryNames(
            in: directoryDescriptor,
            pathForErrors: directory.path,
            maximumEntries: 3
        )) { error in
            guard let storeError = error as? EquicordUserPluginStoreError,
                  case let .scanLimitExceeded(path) = storeError else {
                XCTFail("Managed listing must count files toward its entry limit.")
                return
            }
            XCTAssertEqual(path, directory.path)
        }
    }

    func testEnabledPluginHashUsesAnAggregateByteBudgetAcrossFolders() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginAggregateHashTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let managedDirectory = root.appendingPathComponent("src/userplugins", isDirectory: true)
        _ = try makePlugin(named: "FirstPlugin", contents: "1234567", in: managedDirectory)
        _ = try makePlugin(named: "SecondPlugin", contents: "abcdef", in: managedDirectory)

        XCTAssertThrowsError(try EquicordUserPluginScanner.validatedEnabledPluginNames(
            at: managedDirectory,
            maximumEntries: 10,
            maximumBytes: 10
        )) { error in
            guard let storeError = error as? EquicordUserPluginStoreError,
                  case .hashLimitExceeded = storeError else {
                XCTFail("Enabled plugin validation must enforce one aggregate byte budget.")
                return
            }
        }
    }

    func testRemovalHandlesDeepManagedPluginFoldersAsynchronously() async throws {
        let root = try makeTestRoot(named: "EquicordUserPluginDeepRemovalTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDirectory = root.appendingPathComponent("EquicordSource", isDirectory: true)
        let managedDirectory = sourceDirectory.appendingPathComponent("src/userplugins", isDirectory: true)
        let pluginFolder = try makePlugin(
            named: "DeepPlugin",
            contents: "export const deep = true;",
            in: managedDirectory
        )
        var nestedDirectory = pluginFolder
        for level in 0..<20 {
            nestedDirectory.appendPathComponent("Level" + String(level), isDirectory: true)
            try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
        }
        try "deep content".write(
            to: nestedDirectory.appendingPathComponent("nested.ts"),
            atomically: true,
            encoding: .utf8
        )
        let store = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: root.appendingPathComponent("Sidekick", isDirectory: true)
        )

        try await store.remove(EquicordUserPlugin(name: "DeepPlugin", isEnabled: true))

        XCTAssertFalse(FileManager.default.fileExists(atPath: pluginFolder.path))
        XCTAssertTrue(try store.plugins().isEmpty)
    }

    func testImportRejectsSymlinksInsidePluginSource() async throws {
        let root = try makeTestRoot(named: "EquicordUserPluginSymlinkTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let supportDirectory = root.appendingPathComponent("Sidekick", isDirectory: true)
        let sourceDirectory = supportDirectory.appendingPathComponent("EquicordSource", isDirectory: true)
        let pluginFolder = try makePlugin(
            named: "UnsafePlugin",
            contents: "export default definePlugin({ name: \"UnsafePlugin\" });",
            in: root
        )
        let outsideFile = root.appendingPathComponent("outside.ts")
        try "export const outside = true;"
            .write(to: outsideFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: pluginFolder.appendingPathComponent("linked.ts"),
            withDestinationURL: outsideFile
        )

        let store = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: supportDirectory
        )
        do {
            _ = try await store.importPlugin(from: pluginFolder)
            XCTFail("A plugin containing a symlink must be rejected.")
        } catch let storeError as EquicordUserPluginStoreError {
            guard case EquicordUserPluginStoreError.unsafePath(_) = storeError else {
                XCTFail("The store should report an unsafe plugin path.")
                return
            }
        }
        catch {
            XCTFail("Expected an unsafe-path error from plugin import.")
        }
    }

    func testManagedPluginWithSymlinkRemainsVisibleAndCanBeRemovedSafely() async throws {
        let root = try makeTestRoot(named: "EquicordUserPluginManagedSymlinkTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let supportDirectory = root.appendingPathComponent("Sidekick", isDirectory: true)
        let sourceDirectory = supportDirectory.appendingPathComponent("EquicordSource", isDirectory: true)
        let pluginFolder = try makePlugin(
            named: "ManagedPlugin",
            contents: "export default definePlugin({ name: \"ManagedPlugin\" });",
            in: root
        )
        let store = EquicordUserPluginStore(
            sourceDirectoryURL: sourceDirectory,
            supportDirectoryURL: supportDirectory
        )
        let imported = try await store.importPlugin(from: pluginFolder)
        let managedFolder = sourceDirectory
            .appendingPathComponent("src/userplugins", isDirectory: true)
            .appendingPathComponent(imported.name, isDirectory: true)
        let outsideFile = root.appendingPathComponent("outside.ts")
        try "outside data".write(to: outsideFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: managedFolder.appendingPathComponent("linked.ts"),
            withDestinationURL: outsideFile
        )

        let listedPlugin = try XCTUnwrap(store.plugins().first)
        XCTAssertEqual(listedPlugin.name, imported.name)
        do {
            _ = try await store.enabledPluginNames()
            XCTFail("Build validation must reject symlinks inside a managed plugin.")
        } catch let error as EquicordUserPluginStoreError {
            guard case .unsafePath = error else {
                XCTFail("Expected unsafePath, received \(error).")
                return
            }
        }
        try await store.remove(listedPlugin)

        XCTAssertEqual(try String(contentsOf: outsideFile, encoding: .utf8), "outside data")
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedFolder.path))
        XCTAssertTrue(try store.plugins().isEmpty)
    }
}

extension EquicordUserPluginStoreTests {
    func testSynchronizerCopiesWatchedSourceAndRemovesBackup() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginSyncSuccessTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceContents = "export const version = \"new\";"
        let managedContents = "export const version = \"old\";"
        let source = try makePlugin(named: "SamplePlugin", contents: sourceContents, in: root.appendingPathComponent("watched"))
        let managedParent = root.appendingPathComponent("managed", isDirectory: true)
        let destination = try makePlugin(named: "SamplePlugin", contents: managedContents, in: managedParent)
        let request = EquicordUserPluginSyncRequest(
            name: "SamplePlugin",
            isEnabled: true,
            sourceURL: source,
            destinationURL: destination,
            expectedSourceSHA256: try EquicordUserPluginScanner.fingerprintPluginFolder(at: source),
            expectedManagedSHA256: try EquicordUserPluginScanner.fingerprintPluginFolder(at: destination)
        )

        let cleanupWarning = try EquicordUserPluginSynchronizer.synchronize(request)

        XCTAssertNil(cleanupWarning)
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("index.tsx"), encoding: .utf8),
            sourceContents
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: managedParent.path), ["SamplePlugin"])
    }

    func testSynchronizerRestoresManagedFolderEditedAfterItMovesToBackup() throws {
        let root = try makeTestRoot(named: "EquicordUserPluginSyncBackupRaceTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceContents = "export const version = \"new\";"
        let initialManagedContents = "export const version = \"old\";"
        let editedManagedContents = "export const version = \"edited during sync\";"
        let source = try makePlugin(
            named: "SamplePlugin",
            contents: sourceContents,
            in: root.appendingPathComponent("watched")
        )
        let managedParent = root.appendingPathComponent("managed", isDirectory: true)
        let destination = try makePlugin(
            named: "SamplePlugin",
            contents: initialManagedContents,
            in: managedParent
        )
        let request = EquicordUserPluginSyncRequest(
            name: "SamplePlugin",
            isEnabled: true,
            sourceURL: source,
            destinationURL: destination,
            expectedSourceSHA256: try EquicordUserPluginScanner.fingerprintPluginFolder(at: source),
            expectedManagedSHA256: try EquicordUserPluginScanner.fingerprintPluginFolder(at: destination)
        )

        XCTAssertThrowsError(try EquicordUserPluginSyncWorker.synchronize(
            request,
            afterManagedFolderMovesToBackup: { backupDescriptor in
                let fileDescriptor = openat(
                    backupDescriptor,
                    "index.tsx",
                    O_WRONLY | O_TRUNC | O_CLOEXEC
                )
                guard fileDescriptor >= 0 else {
                    throw EquicordUserPluginFileSystem.currentPOSIXError()
                }
                defer { close(fileDescriptor) }
                let bytes = Array(editedManagedContents.utf8)
                let written = bytes.withUnsafeBytes { write(fileDescriptor, $0.baseAddress, $0.count) }
                guard written == bytes.count else {
                    throw EquicordUserPluginFileSystem.currentPOSIXError()
                }
            }
        )) { error in
            guard let storeError = error as? EquicordUserPluginStoreError,
                  case .pluginManagedChanged("SamplePlugin") = storeError else {
                XCTFail("Sync must reject a managed copy edited after it moves to backup.")
                return
            }
        }

        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("index.tsx"), encoding: .utf8),
            editedManagedContents
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: managedParent.path), ["SamplePlugin"])
    }
}