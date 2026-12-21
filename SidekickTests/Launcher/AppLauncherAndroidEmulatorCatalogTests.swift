import Foundation
import XCTest

@MainActor
final class AppLauncherAndroidEmulatorCatalogTests: XCTestCase {
    func testUnavailableDiscoveryIsDistinctFromAnEmptyAVDList() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/test-temp/AppLauncherAndroidCatalog.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let emptySDK = try makeSDK(under: root)
        let missingSDKPath = root.appendingPathComponent("missing-sdk", isDirectory: true).path
        let manager = AppLauncherAndroidEmulatorManager(environment: [:], homeDirectory: root)
        let unavailable = await manager.availableEmulators(sdkPath: missingSDKPath)
        let empty = await manager.availableEmulators(sdkPath: emptySDK.path)

        XCTAssertNil(unavailable)
        XCTAssertEqual(empty, [])

        let catalog = AppLauncherAndroidEmulatorCatalog(
            sdkPath: missingSDKPath,
            discover: { sdkPath in await manager.availableEmulators(sdkPath: sdkPath) }
        )
        var unavailableCount = 0
        var updates: [[AppLauncherAndroidEmulator]] = []
        catalog.onUnavailable = { unavailableCount += 1 }
        catalog.onEmulatorsChanged = { updates.append($0) }

        await catalog.refresh()
        await catalog.refresh()
        XCTAssertEqual(unavailableCount, 1)
        XCTAssertEqual(updates, [])

        catalog.updateSDKPath(emptySDK.path)
        await catalog.refresh()
        XCTAssertEqual(unavailableCount, 1)
        XCTAssertEqual(updates, [])

        catalog.updateSDKPath(missingSDKPath)
        await catalog.refresh()
        XCTAssertEqual(unavailableCount, 2)
    }

    private func makeSDK(under root: URL) throws -> URL {
        let emulatorDirectory = root.appendingPathComponent("sdk/emulator", isDirectory: true)
        let platformToolsDirectory = root.appendingPathComponent("sdk/platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: emulatorDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: platformToolsDirectory, withIntermediateDirectories: true)
        try writeExecutable("#!/bin/sh\nexit 0\n", to: emulatorDirectory.appendingPathComponent("emulator"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: platformToolsDirectory.appendingPathComponent("adb"))
        return root.appendingPathComponent("sdk", isDirectory: true)
    }

    private func writeExecutable(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
