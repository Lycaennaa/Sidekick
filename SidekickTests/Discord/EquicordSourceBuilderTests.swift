import Foundation
import XCTest

private actor SourceBuildGate {
    private var continuation: CheckedContinuation<EquicordSourceCommandResult, Never>?
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var started = false

    func waitForCommand() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startContinuation = continuation
        }
    }

    func pauseCommand() async -> EquicordSourceCommandResult {
        started = true
        startContinuation?.resume()
        startContinuation = nil
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resumeCommand() {
        continuation?.resume(returning: EquicordSourceCommandResult(status: 0, output: ""))
        continuation = nil
    }
}

private actor SourceBuildCommandLog {
    private struct Entry: Sendable {
        let executable: String
        let arguments: [String]
        let workingDirectory: String
    }

    private var entries: [Entry] = []

    func append(executable: String, arguments: [String], workingDirectory: String) {
        entries.append(Entry(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory
        ))
    }

    func containsDevBuild() -> Bool {
        entries.contains { $0.arguments.contains("--dev") && $0.arguments.contains("build") }
    }

    func contains(_ command: [String]) -> Bool {
        entries.contains { $0.arguments == command }
    }

    func contains(executable: String, arguments: [String], workingDirectory: String) -> Bool {
        entries.contains {
            $0.executable == executable &&
                $0.arguments == arguments &&
                $0.workingDirectory == workingDirectory
        }
    }
}

@MainActor
// swiftlint:disable:next type_body_length
final class EquicordSourceBuilderTests: XCTestCase {
    func testDefaultRunnerExecutesARealPlatformProcess() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try await EquicordSourceCommandRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: [],
            directory: root,
            operationGeneration: 1
        )

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output, "")
    }

// swiftlint:disable:next function_body_length
    private func makeSourceBuilder(
        supportDirectory: URL,
        builtArchive: Data,
        commandLog: SourceBuildCommandLog,
        userPluginDisabled: Bool = false,
        userPluginDefaultBeforeName: Bool = false,
        pluginIndentation: String = "    ",
        unrelatedSettingAfterPlugin: String = "",
        remoteURL: String = "https://github.com/Equicord/Equicord.git",
        nodeVersion: String = "v22.0.0",
        pnpmVersion: String = "12.8.1",
        corepackAvailable: Bool = false,
        corepackVersion: String = "12.8.1",
        failedArguments: [String]? = nil
    ) -> EquicordSourceBuilder {
        let explicitDefault = userPluginDisabled ? "\(pluginIndentation)enabledByDefault: false,\n" : ""
        let explicitDefaultBeforeName = userPluginDefaultBeforeName ? explicitDefault : ""
        let explicitDefaultAfterName = userPluginDefaultBeforeName ? "" : explicitDefault
        let fakeCommand: EquicordSourceBuilder.RunCommand = { executable, arguments, directory, _ in
            await commandLog.append(
                executable: executable.lastPathComponent,
                arguments: arguments,
                workingDirectory: directory.path
            )
            if arguments == failedArguments {
                return EquicordSourceCommandResult(status: 127, output: "simulated command failure")
            }
            if executable.lastPathComponent == "git", arguments == ["--version"] {
                return EquicordSourceCommandResult(status: 0, output: "git version 2.50.1\n")
            }
            if executable.lastPathComponent == "node", arguments == ["--version"] {
                return EquicordSourceCommandResult(status: 0, output: "\(nodeVersion)\n")
            }
            if executable.lastPathComponent == "pnpm", arguments == ["--version"] {
                return EquicordSourceCommandResult(status: 0, output: "\(pnpmVersion)\n")
            }

            if executable.lastPathComponent == "corepack", arguments == ["pnpm", "--version"] {
                return EquicordSourceCommandResult(status: 0, output: "\(corepackVersion)\n")
            }
            if executable.lastPathComponent == "git", arguments.first == "remote" {
                return EquicordSourceCommandResult(status: 0, output: "\(remoteURL)\n")
            }
            if executable.lastPathComponent == "git", arguments.first == "show" {
                return EquicordSourceCommandResult(
                    status: 0,
                    output: "\(String(repeating: "a", count: 40))\n2026-12-07T12:00:00+00:00\n"
                )
            }
            if executable.lastPathComponent == "git", arguments.first == "clone",
               let clonePath = arguments.last {
                let checkout = URL(fileURLWithPath: clonePath, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: checkout.appendingPathComponent(".git", isDirectory: true),
                    withIntermediateDirectories: true
                )
                let package = [
                    "name": "equicord",
                    "version": "1.15.10.0",
                    "repository": ["url": "git+https://github.com/Equicord/Equicord.git"],
                    "packageManager": "pnpm@12.8.1"
                ] as [String: Any]
                let packageData = try JSONSerialization.data(withJSONObject: package)
                try packageData.write(to: checkout.appendingPathComponent("package.json"))

                let pluginDirectory = checkout.appendingPathComponent(
                    "src/equicordplugins/userpluginInstaller.dev",
                    isDirectory: true
                )
                try FileManager.default.createDirectory(at: pluginDirectory, withIntermediateDirectories: true)
                let pluginSource = "export default definePlugin({\n" +
                    explicitDefaultBeforeName +
                    "\(pluginIndentation)name: \"UserpluginInstaller\",\n" +
                    explicitDefaultAfterName +
                    "\(pluginIndentation)description: \"test plugin\"\n});\n" +
                    unrelatedSettingAfterPlugin
                try pluginSource.write(
                    to: pluginDirectory.appendingPathComponent("index.tsx"),
                    atomically: true,
                    encoding: .utf8
                )
            }
            let isPnpmBuild = executable.lastPathComponent == "pnpm" && arguments.first == "build"
            let isCorepackBuild = executable.lastPathComponent == "corepack" &&
                arguments == ["pnpm", "build", "--dev"]
            if isPnpmBuild || isCorepackBuild {
                let output = directory.appendingPathComponent("dist/desktop.asar")
                try FileManager.default.createDirectory(
                    at: output.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try builtArchive.write(to: output)
            }
            return EquicordSourceCommandResult(status: 0, output: "")
        }
        return EquicordSourceBuilder(
            supportDirectory: supportDirectory,
            tools: EquicordSourceTools(
                git: URL(fileURLWithPath: "/fake/git"),
                node: URL(fileURLWithPath: "/fake/node"),
                pnpm: URL(fileURLWithPath: "/fake/pnpm"),
                corepack: corepackAvailable ? URL(fileURLWithPath: "/fake/corepack") : nil
            ),
            runCommand: fakeCommand
        )
    }

    func testReleaseWarningNamesPluginsAndReportsRecordedChannel() {
        let devWarning = DiscordInstallerDialogs.releaseUserPluginWarning(
            userPluginNames: ["alphaPlugin", "zetaPlugin"],
            installedChannel: .development
        )
        XCTAssertTrue(devWarning.contains("alphaPlugin, zetaPlugin"))
        XCTAssertTrue(devWarning.contains("included in Dev builds only"))
        XCTAssertTrue(devWarning.contains("will not be included in or work with Release"))
        XCTAssertTrue(devWarning.contains("Current recorded install: Equicord Dev."))

        let releaseWarning = DiscordInstallerDialogs.releaseUserPluginWarning(
            userPluginNames: ["alphaPlugin"],
            installedChannel: .release
        )
        XCTAssertTrue(releaseWarning.contains("Current recorded install: Equicord Release."))
        XCTAssertEqual(
            DiscordInstallerDialogs.releaseUserPluginWarning(userPluginNames: [], installedChannel: nil),
            ""
        )
    }

    func testInstallActionTitlesFollowSelectedAndInstalledBuilds() {
        XCTAssertEqual(
            DiscordInstallerDialogs.actionButtonTitle(for: .release, installedChannel: nil),
            "Install Equicord Release"
        )
        XCTAssertEqual(
            DiscordInstallerDialogs.actionButtonTitle(for: .development, installedChannel: .release),
            "Install Equicord Dev"
        )
        XCTAssertEqual(
            DiscordInstallerDialogs.actionButtonTitle(for: .development, installedChannel: .development),
            "Update Equicord Dev"
        )
        XCTAssertEqual(
            DiscordInstallerDialogs.actionButtonTitle(for: .release, installedChannel: .development),
            "Install Equicord Release"
        )
    }

    func testCorepackUsesPinnedManagerForVersionInstallAndBuild() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("dev build".utf8)
        ])
        let commandLog = SourceBuildCommandLog()
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: archive,
            commandLog: commandLog,
            pnpmVersion: "12.26.0",
            corepackAvailable: true,
            corepackVersion: "\u{001B}[1;32m12.8.1\u{001B}[0m"
        )

        let artifact = try await builder.build(useCorepackPnpm: true, progress: { _ in })
        XCTAssertEqual(artifact.version, "dev-1.15.10.0")
        let checkedGlobalVersion = await commandLog.contains(
            executable: "pnpm",
            arguments: ["--version"],
            workingDirectory: root.appendingPathComponent("Application Support", isDirectory: true).path
        )
        XCTAssertFalse(checkedGlobalVersion)
        let checkedPinnedVersion = await commandLog.contains(
            executable: "corepack",
            arguments: ["pnpm", "--version"],
            workingDirectory: builder.sourceDirectoryURL.path
        )
        let installedDependenciesWithPin = await commandLog.contains(
            executable: "corepack",
            arguments: ["pnpm", "install", "--frozen-lockfile", "--prefer-offline"],
            workingDirectory: builder.sourceDirectoryURL.path
        )
        let builtWithPin = await commandLog.contains(
            executable: "corepack",
            arguments: ["pnpm", "build", "--dev"],
            workingDirectory: builder.sourceDirectoryURL.path
        )
        XCTAssertTrue(checkedPinnedVersion)
        XCTAssertTrue(installedDependenciesWithPin)
        XCTAssertTrue(builtWithPin)
    }

    func testRetainedUserPluginNamesListsDirectoriesAndSkipsFilesAndSymlinks() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("dev build".utf8)
        ])
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: archive,
            commandLog: SourceBuildCommandLog()
        )
        _ = try await builder.build(progress: { _ in })

        let pluginDirectory = builder.sourceDirectoryURL.appendingPathComponent("src/userplugins", isDirectory: true)
        let alphaDirectory = pluginDirectory.appendingPathComponent("alphaPlugin", isDirectory: true)
        let zetaDirectory = pluginDirectory.appendingPathComponent("zetaPlugin", isDirectory: true)
        try FileManager.default.createDirectory(at: alphaDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zetaDirectory, withIntermediateDirectories: true)
        try Data("export default {};".utf8).write(to: alphaDirectory.appendingPathComponent("index.ts"))
        try Data("export default {};".utf8).write(to: zetaDirectory.appendingPathComponent("index.tsx"))
        try Data("not a plugin folder".utf8).write(to: pluginDirectory.appendingPathComponent("README.md"))
        try FileManager.default.createSymbolicLink(
            atPath: pluginDirectory.appendingPathComponent("linkedPlugin").path,
            withDestinationPath: alphaDirectory.path
        )

        XCTAssertEqual(try builder.retainedUserPluginNames(), ["alphaPlugin", "zetaPlugin"])
    }

    func testRetainedUserPluginNamesRejectsSymlinkedRoot() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("dev build".utf8)
        ])
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: archive,
            commandLog: SourceBuildCommandLog()
        )
        _ = try await builder.build(progress: { _ in })

        let userPluginDirectory = builder.sourceDirectoryURL.appendingPathComponent(
            "src/userplugins",
            isDirectory: true
        )
        let outsideDirectory = root.appendingPathComponent("outside-userplugins", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: userPluginDirectory.path,
            withDestinationPath: outsideDirectory.path
        )

        do {
            _ = try builder.retainedUserPluginNames()
            XCTFail("A symlinked plugin root must not be inspected as part of the retained source.")
        } catch EquicordSourceBuildError.unsafeUserPluginDirectory {
        }
    }

    func testDevBuildRetainsSourceAndBuiltArchiveAfterDiscordInstall() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let supportDirectory = root.appendingPathComponent("Application Support", isDirectory: true)
        let builtArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'equicord dev';".utf8)
        ])
        let commandLog = SourceBuildCommandLog()
        let builder = makeSourceBuilder(
            supportDirectory: supportDirectory,
            builtArchive: builtArchive,
            commandLog: commandLog
        )

        let artifact = try await builder.build(progress: { _ in })
        let target = try DiscordTestFixture.makeApplication(
            at: root,
            originalArchive: try EquicordAsarArchive.makeArchive(files: [
                "index.js": Data("module.exports = 'stock';".utf8)
            ])
        )

        try DiscordAppPatcher.install(target: target, artifact: artifact)

        XCTAssertEqual(artifact.lifetime, .retainedSource)
        let builtWithDevFlag = await commandLog.containsDevBuild()
        XCTAssertTrue(builtWithDevFlag)
        XCTAssertEqual(try Data(contentsOf: artifact.fileURL), builtArchive)
        let userPluginSourceURL = builder.sourceDirectoryURL
            .appendingPathComponent("src/equicordplugins/userpluginInstaller.dev/index.tsx")
        let userPluginSource = try String(contentsOf: userPluginSourceURL, encoding: .utf8)
        XCTAssertFalse(userPluginSource.contains("enabledByDefault: true"))
        let gitDirectoryURL = builder.sourceDirectoryURL.appendingPathComponent(".git")
        XCTAssertTrue(FileManager.default.fileExists(atPath: gitDirectoryURL.path))
        try DiscordAppPatcher.uninstall(target: target)
        XCTAssertEqual(try Data(contentsOf: artifact.fileURL), builtArchive)
    }

    func testDevelopmentChannelBuildsAndInstallsRetainedSource() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let supportDirectory = root.appendingPathComponent("Application Support", isDirectory: true)
        let originalArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'stock';".utf8)
        ])
        let target = try DiscordTestFixture.makeApplication(at: root, originalArchive: originalArchive)
        let builtArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'equicord dev';".utf8)
        ])
        let builder = makeSourceBuilder(
            supportDirectory: supportDirectory,
            builtArchive: builtArchive,
            commandLog: SourceBuildCommandLog()
        )
        let suiteName = "EquicordSourceBuilderTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let coordinator = DiscordInstallerCoordinator(
            downloadLatest: { throw EquicordSourceBuildError.invalidCheckout },
            sourceBuilder: builder,
            userDefaults: userDefaults
        )

        let version = try await coordinator.install(target: target, channel: .development)

        XCTAssertEqual(version, "dev-1.15.10.0")
        XCTAssertEqual(DiscordAppPatcher.state(for: target), .installed)
        XCTAssertEqual(try Data(contentsOf: target.backupURL), originalArchive)
        XCTAssertEqual(try Data(contentsOf: target.payloadURL), builtArchive)
        XCTAssertEqual(
            try Data(contentsOf: builder.sourceDirectoryURL.appendingPathComponent("dist/desktop.asar")),
            builtArchive
        )
        let record = try XCTUnwrap(coordinator.installationRecord(for: target))
        XCTAssertEqual(record.channel, .development)
        XCTAssertEqual(record.version, "dev-1.15.10.0")
        XCTAssertNotNil(record.installedAt)
        XCTAssertEqual(record.sourceCommit, String(repeating: "a", count: 40))
        XCTAssertEqual(record.sourceCommitDate, ISO8601DateFormatter().date(from: "2026-12-07T12:00:00+00:00"))
        XCTAssertNil(record.releasePublishedAt)
        XCTAssertNil(record.verifiedSHA256)

        try await coordinator.uninstall(target: target)
        XCTAssertNil(coordinator.installationRecord(for: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.installationMetadataURL.path))
    }

    func testPullLatestSourceUsesOfficialRemoteAndFastForwardOnly() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let builtArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'dev';".utf8)
        ])
        let commandLog = SourceBuildCommandLog()
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: builtArchive,
            commandLog: commandLog
        )
        _ = try await builder.build(progress: { _ in })

        let revision = try await builder.pullLatestSource(progress: { _ in })

        XCTAssertEqual(revision.commit, String(repeating: "a", count: 40))
        XCTAssertEqual(revision.date, ISO8601DateFormatter().date(from: "2026-12-07T12:00:00+00:00"))
        let didFastForwardPull = await commandLog.contains(["pull", "--ff-only", "origin", "main"])
        XCTAssertTrue(didFastForwardPull)
        let log = try String(contentsOf: builder.commandLogURL, encoding: .utf8)
        XCTAssertTrue(log.contains("git pull --ff-only origin main"))
    }

    func testPullLatestSourceRejectsNonOfficialOrigin() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let builtArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'dev';".utf8)
        ])
        let commandLog = SourceBuildCommandLog()
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: builtArchive,
            commandLog: commandLog,
            remoteURL: "https://github.com/attacker/Equicord.git"
        )
        _ = try await builder.build(progress: { _ in })

        do {
            _ = try await builder.pullLatestSource(progress: { _ in })
            XCTFail("A nonofficial origin must not be updated.")
        } catch EquicordSourceBuildError.unsafeRemote {
        }
        let didPull = await commandLog.contains(["pull", "--ff-only", "origin", "main"])
        XCTAssertFalse(didPull)
    }

    func testFailedSourceCommandShowsCapturedOutputAndLogPath() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'dev';".utf8)
        ])
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: archive,
            commandLog: SourceBuildCommandLog(),
            failedArguments: ["install", "--frozen-lockfile", "--prefer-offline"]
        )

        do {
            _ = try await builder.build(progress: { _ in })
            XCTFail("A failing dependency install must report its captured output.")
        } catch EquicordSourceBuildError.commandFailed(_, 127, let output, let logPath) {
            XCTAssertTrue(output.contains("simulated command failure"))
            XCTAssertEqual(logPath, builder.commandLogURL.path)
            let log = try String(contentsOf: builder.commandLogURL, encoding: .utf8)
            XCTAssertTrue(log.contains("simulated command failure"))
        }
    }

    func testNodeVersionPreflightProvidesSetupGuidance() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'dev';".utf8)
        ])
        let commandLog = SourceBuildCommandLog()
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: archive,
            commandLog: commandLog,
            nodeVersion: "v20.10.0"
        )

        do {
            _ = try await builder.build(progress: { _ in })
            XCTFail("Node.js 20 must fail the preflight.")
        } catch EquicordSourceBuildError.incompatibleTool(let tool, let detected, let required, let setupURL) {
            XCTAssertEqual(tool, "Node.js")
            XCTAssertEqual(detected, "v20.10.0")
            XCTAssertEqual(required, "22 or newer")
            XCTAssertTrue(setupURL.contains("nodejs.org"))
        }
    }

    func testSourceBuildPreservesExplicitUserPluginInstallerOptOut() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let supportDirectory = root.appendingPathComponent("Application Support", isDirectory: true)
        let archive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'equicord dev';".utf8)
        ])
        let builder = makeSourceBuilder(
            supportDirectory: supportDirectory,
            builtArchive: archive,
            commandLog: SourceBuildCommandLog(),
            userPluginDisabled: true
        )

        _ = try await builder.build(progress: { _ in })

        let pluginURL = builder.sourceDirectoryURL
            .appendingPathComponent("src/equicordplugins/userpluginInstaller.dev/index.tsx")
        let pluginSource = try String(contentsOf: pluginURL, encoding: .utf8)
        XCTAssertTrue(pluginSource.contains("enabledByDefault: false"))
        XCTAssertFalse(pluginSource.contains("enabledByDefault: true"))
    }

    func testSourceBuildPreservesOptOutBeforeNameWithWhitespaceIndentation() async throws {
        for indentation in ["  ", "\t"] {
            let root = try DiscordTestFixture.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let archive = try EquicordAsarArchive.makeArchive(files: [
                "index.js": Data("module.exports = 'equicord dev';".utf8)
            ])
            let builder = makeSourceBuilder(
                supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
                builtArchive: archive,
                commandLog: SourceBuildCommandLog(),
                userPluginDisabled: true,
                userPluginDefaultBeforeName: true,
                pluginIndentation: indentation
            )

            _ = try await builder.build(progress: { _ in })

            let pluginURL = builder.sourceDirectoryURL
                .appendingPathComponent("src/equicordplugins/userpluginInstaller.dev/index.tsx")
            let pluginSource = try String(contentsOf: pluginURL, encoding: .utf8)
            XCTAssertEqual(pluginSource.components(separatedBy: "enabledByDefault:").count - 1, 1)
            XCTAssertTrue(pluginSource.contains("\(indentation)enabledByDefault: false"))
            XCTAssertFalse(pluginSource.contains("enabledByDefault: true"))
        }
    }

    func testSourceBuildIgnoresUnrelatedDefaultAfterUserPluginDeclaration() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'equicord dev';".utf8)
        ])
        let builder = makeSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            builtArchive: archive,
            commandLog: SourceBuildCommandLog(),
            unrelatedSettingAfterPlugin: "const anotherPlugin = { enabledByDefault: false };\n"
        )

        _ = try await builder.build(progress: { _ in })

        let pluginURL = builder.sourceDirectoryURL
            .appendingPathComponent("src/equicordplugins/userpluginInstaller.dev/index.tsx")
        let pluginSource = try String(contentsOf: pluginURL, encoding: .utf8)
        XCTAssertTrue(pluginSource.contains("name: \"UserpluginInstaller\",\n    description: \"test plugin\""))
        XCTAssertTrue(pluginSource.contains("const anotherPlugin = { enabledByDefault: false };"))
    }

    func testCancellationDuringCloneDoesNotPromotePartialSource() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let supportDirectory = root.appendingPathComponent("Application Support", isDirectory: true)
        let gate = SourceBuildGate()
        let builder = EquicordSourceBuilder(
            supportDirectory: supportDirectory,
            tools: EquicordSourceTools(
                git: URL(fileURLWithPath: "/fake/git"),
                node: URL(fileURLWithPath: "/fake/node"),
                pnpm: URL(fileURLWithPath: "/fake/pnpm")
            ),
            runCommand: { executable, arguments, _, _ in
                if executable.lastPathComponent == "git", arguments == ["--version"] {
                    return EquicordSourceCommandResult(status: 0, output: "git version 2.50.1\n")
                }
                if executable.lastPathComponent == "node" {
                    return EquicordSourceCommandResult(status: 0, output: "v22.0.0\n")
                }
                if arguments.first == "clone" {
                    return await gate.pauseCommand()
                }
                return EquicordSourceCommandResult(status: 0, output: "")
            }
        )

        let operation = Task {
            try await builder.build(progress: { _ in })
        }
        await gate.waitForCommand()
        builder.cancel()
        await gate.resumeCommand()

        do {
            _ = try await operation.value
            XCTFail("A cancelled clone must not be promoted into the retained source folder.")
        } catch is CancellationError {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: builder.sourceDirectoryURL.path))
        let retainedItems = try FileManager.default.contentsOfDirectory(atPath: supportDirectory.path)
        XCTAssertEqual(retainedItems, ["EquicordSource.log"])
    }
}
