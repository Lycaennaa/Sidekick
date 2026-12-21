import Foundation
import XCTest

@MainActor
final class AppLauncherAndroidEmulatorTests: XCTestCase {
    func testDefaultRunnerExecutesRealCommandsWithArgumentBoundaries() async throws {
        let runner = AppLauncherAndroidEmulatorCommandRunner()
        let output = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/printf"),
            arguments: ["%s\n", "Pixel 8 API 35"]
        )
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(output.output, "Pixel 8 API 35\n")

        let process = try runner.launch(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: []
        )
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testDefaultRunnerTerminatesTimedOutCommand() async throws {
        let runner = AppLauncherAndroidEmulatorCommandRunner()
        let clock = ContinuousClock()
        let startedAt = clock.now

        do {
            _ = try await runner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["5"],
                timeout: .milliseconds(100)
            )
            XCTFail("A timed-out command should throw")
        } catch let error as AppLauncherAndroidEmulatorCommandError {
            guard case .commandTimedOut = error else {
                XCTFail("Unexpected command error: \(error)")
                return
            }
        }

        XCTAssertLessThan(startedAt.duration(to: clock.now), .seconds(2))
    }

    func testDiscoveryListsAVDsAndMarksOnlyTheMatchingRunningDevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sdk = try makeSDK(
            under: root,
            emulatorScript: """
            #!/bin/sh
            if [ "$1" = "-list-avds" ]; then
              printf 'Tablet API 35\\nPixel 8 API 35\\n'
              exit 0
            fi
            exit 2
            """,
            adbScript: """
            #!/bin/sh
            if [ "$1" = "devices" ]; then
              printf 'List of devices attached\\nemulator-5554\\tdevice\\n'
              exit 0
            fi
            if [ "$1" = "-s" ] && [ "$2" = "emulator-5554" ] && [ "$3" = "emu" ] && [ "$4" = "avd" ] && [ "$5" = "name" ]; then
              printf 'Pixel 8 API 35\\nOK\\n'
              exit 0
            fi
            exit 2
            """
        )
        let manager = AppLauncherAndroidEmulatorManager(environment: [:], homeDirectory: root)

        let discoveredEmulators = await manager.availableEmulators(sdkPath: sdk.path)
        let emulators = try XCTUnwrap(discoveredEmulators)

        XCTAssertEqual(emulators.map(\.name), ["Pixel 8 API 35", "Tablet API 35"])
        XCTAssertEqual(emulators.map(\.status), [.running(serial: "emulator-5554"), .stopped])
    }

    func testShutdownTargetsOnlyTheAVDCurrentlyUsingTheSelectedSerial() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("killed")
        let sdk = try makeSDK(
            under: root,
            emulatorScript: "#!/bin/sh\nexit 0\n",
            adbScript: """
            #!/bin/sh
            if [ "$3" = "emu" ] && [ "$4" = "avd" ] && [ "$5" = "name" ]; then
              printf 'Different AVD\\nOK\\n'
              exit 0
            fi
            if [ "$3" = "emu" ] && [ "$4" = "kill" ]; then
              /usr/bin/touch '\(marker.path)'
              exit 0
            fi
            exit 2
            """
        )
        let emulator = AppLauncherAndroidEmulator(
            name: "Pixel 8 API 35",
            emulatorURL: sdk.appendingPathComponent("emulator/emulator"),
            adbURL: sdk.appendingPathComponent("platform-tools/adb"),
            status: .running(serial: "emulator-5554")
        )
        let manager = AppLauncherAndroidEmulatorManager(environment: [:], homeDirectory: root)

        do {
            try await manager.activate(emulator)
            XCTFail("A serial that now belongs to another AVD must not be shut down")
        } catch let error as AppLauncherAndroidEmulatorCommandError {
            guard case .deviceChanged = error else {
                XCTFail("Unexpected Android emulator error: \(error)")
                return
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testShutdownUsesADBForTheRevalidatedAVD() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("killed")
        let sdk = try makeSDK(
            under: root,
            emulatorScript: "#!/bin/sh\nexit 0\n",
            adbScript: """
            #!/bin/sh
            if [ "$3" = "emu" ] && [ "$4" = "avd" ] && [ "$5" = "name" ]; then
              printf 'Pixel 8 API 35\\nOK\\n'
              exit 0
            fi
            if [ "$3" = "emu" ] && [ "$4" = "kill" ]; then
              /usr/bin/touch '\(marker.path)'
              printf 'OK\\n'
              exit 0
            fi
            exit 2
            """
        )
        let emulator = AppLauncherAndroidEmulator(
            name: "Pixel 8 API 35",
            emulatorURL: sdk.appendingPathComponent("emulator/emulator"),
            adbURL: sdk.appendingPathComponent("platform-tools/adb"),
            status: .running(serial: "emulator-5554")
        )
        let manager = AppLauncherAndroidEmulatorManager(environment: [:], homeDirectory: root)

        try await manager.activate(emulator)

        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }
    func testSearchFindsAllAndroidEmulatorsForAndroidAndAVDAliases() {
        let emulators = [
            AppLauncherAndroidEmulator(
                name: "Tablet API 35",
                emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
                adbURL: nil,
                status: .stopped
            ),
            AppLauncherAndroidEmulator(
                name: "Pixel 8 API 35",
                emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
                adbURL: nil,
                status: .stopped
            )
        ]

        for query in ["android", "  AVD  "] {
            let results = AppLauncherSearch.androidEmulatorResults(for: query, in: emulators)
            XCTAssertEqual(results.map(\.name), ["Pixel 8 API 35", "Tablet API 35"])
        }
    }

    func testAVDMenuListsDevicesWithTheirCurrentStatus() {
        let emulators = [
            AppLauncherAndroidEmulator(
                name: "Pixel 8 API 35",
                emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
                adbURL: nil,
                status: .stopped
            ),
            AppLauncherAndroidEmulator(
                name: "Tablet API 35",
                emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
                adbURL: nil,
                status: .running(serial: "emulator-5554")
            )
        ]
        let avdMenu = AppLauncherAndroidEmulatorMenu(emulators: { emulators }, onActivate: { _ in })

        avdMenu.menuWillOpen(avdMenu.menu)

        XCTAssertEqual(
            avdMenu.menu.items.map(\.title),
            ["Pixel 8 API 35 — Stopped", "Tablet API 35 — Running"]
        )
    }

    func testEnterActivatesTheFirstMatchingAndroidEmulator() throws {
        let controller = AppLauncherPanelController()
        let emulator = AppLauncherAndroidEmulator(
            name: "Pixel 8 API 35",
            emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
            adbURL: nil,
            status: .stopped
        )
        controller.updateApplications([
            AppLauncherApplication(
                url: URL(fileURLWithPath: "/Applications/AVD.app"),
                name: "AVD Studio",
                bundleIdentifier: "com.example.avdstudio"
            )
        ])
        controller.updateAndroidEmulators([emulator])
        controller.searchField.stringValue = "avd"
        controller.updateResults()

        var activatedEmulator: AppLauncherAndroidEmulator?
        controller.onActivateAndroidEmulator = { activatedEmulator = $0 }
        let action = try XCTUnwrap(controller.tableView.doubleAction)
        XCTAssertTrue(controller.tableView.sendAction(action, to: controller.tableView.target))

        XCTAssertEqual(activatedEmulator, emulator)
    }

    func testAVDActivationReportsBootedStopAndFailureMessages() async throws {
        let suiteName = "AppLauncherAVDFeedbackTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/test-temp/AppLauncherAVDFeedback.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let environmentFile = root.appendingPathComponent("emulator-environment.txt")
        let processIDFile = root.appendingPathComponent("emulator-pid.txt")
        defer { cleanupAVDFeedbackTest(root: root, processIDFile: processIDFile) }

        let sdk = try makeAVDFeedbackSDK(
            under: root,
            environmentFile: environmentFile,
            processIDFile: processIDFile
        )

        let settings = AppSettings(defaults: defaults)
        settings.appLauncherEnabled = true
        let manager = AppLauncherAndroidEmulatorManager(environment: [:], homeDirectory: root)
        let feature = AppLauncherFeature(settings: settings, androidEmulatorManager: manager)
        defer { feature.stop() }

        let booted = expectation(description: "AVD boot feedback")
        let stopped = expectation(description: "AVD stop feedback")
        let crashed = expectation(description: "AVD early exit feedback")
        let failed = expectation(description: "AVD launch failure feedback")
        var messages: [String] = []
        feature.onLaunchProgress = { message in
            messages.append(message)
        }
        feature.onLaunchSuccess = { message in
            messages.append(message)
            if message == "Android AVD Pixel 8 API 35 booted." { booted.fulfill() }
            if message == "Shutdown requested for Android AVD Pixel 8 API 35." { stopped.fulfill() }
        }
        feature.onLaunchFailure = { message in
            messages.append(message)
            if message == "Android AVD Crash exited before boot completed (status 7)." {
                crashed.fulfill()
            }
            if message == "Couldn’t start Android AVD Pixel 6 API 35." { failed.fulfill() }
        }

        feature.activateAndroidEmulator(AppLauncherAndroidEmulator(
            name: "Pixel 8 API 35",
            emulatorURL: sdk.appendingPathComponent("emulator/emulator"),
            adbURL: sdk.appendingPathComponent("platform-tools/adb"),
            status: .stopped
        ))
        await fulfillment(of: [booted], timeout: 5)

        let childEnvironment = try String(contentsOf: environmentFile, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
        XCTAssertEqual(Array(childEnvironment.prefix(2)).map(String.init), [sdk.path, sdk.path])
        let childPath = childEnvironment.dropFirst(2).first.map(String.init) ?? ""
        let childPathEntries = childPath.split(separator: ":").map { String($0) }
        XCTAssertTrue(childPathEntries.contains(sdk.appendingPathComponent("emulator").path))
        XCTAssertTrue(childPathEntries.contains(sdk.appendingPathComponent("platform-tools").path))

        feature.activateAndroidEmulator(AppLauncherAndroidEmulator(
            name: "Pixel 8 API 35",
            emulatorURL: sdk.appendingPathComponent("emulator/emulator"),
            adbURL: sdk.appendingPathComponent("platform-tools/adb"),
            status: .running(serial: "emulator-5554")
        ))
        await fulfillment(of: [stopped], timeout: 2)

        feature.activateAndroidEmulator(AppLauncherAndroidEmulator(
            name: "Crash",
            emulatorURL: sdk.appendingPathComponent("emulator/emulator"),
            adbURL: sdk.appendingPathComponent("platform-tools/adb"),
            status: .stopped
        ))
        await fulfillment(of: [crashed], timeout: 2)

        feature.activateAndroidEmulator(AppLauncherAndroidEmulator(
            name: "Pixel 6 API 35",
            emulatorURL: root.appendingPathComponent("missing-emulator"),
            adbURL: nil,
            status: .stopped
        ))
        await fulfillment(of: [failed], timeout: 2)

        XCTAssertEqual(messages, [
            "Starting Android AVD Pixel 8 API 35…",
            "Android AVD Pixel 8 API 35 booted.",
            "Stopping Android AVD Pixel 8 API 35…",
            "Shutdown requested for Android AVD Pixel 8 API 35.",
            "Starting Android AVD Crash…",
            "Android AVD Crash exited before boot completed (status 7).",
            "Starting Android AVD Pixel 6 API 35…",
            "Couldn’t start Android AVD Pixel 6 API 35."
        ])
    }


    func testSearchFindsAndroidEmulatorsByTheirNames() {
        let emulators = [
            AppLauncherAndroidEmulator(
                name: "Pixel 8 API 35",
                emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
                adbURL: nil,
                status: .stopped
            ),
            AppLauncherAndroidEmulator(
                name: "Tablet API 35",
                emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
                adbURL: nil,
                status: .stopped
            )
        ]

        let results = AppLauncherSearch.androidEmulatorResults(for: "pixel 8", in: emulators)

        XCTAssertEqual(results.map(\.name), ["Pixel 8 API 35"])
    }


    func testAndroidSDKPathDefaultsToAutomaticAndPersistsNormalizedPath() throws {
        let suiteName = "AppLauncherAndroidSDKPathTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertNil(settings.appLauncherAndroidSDKPath)
        var changeCount = 0
        settings.onChange = { changeCount += 1 }

        settings.appLauncherAndroidSDKPath = URL(fileURLWithPath: "/Android/sdk/../sdk", isDirectory: true)

        XCTAssertEqual(settings.appLauncherAndroidSDKPath?.path, "/Android/sdk")
        XCTAssertEqual(AppSettings(defaults: defaults).appLauncherAndroidSDKPath?.path, "/Android/sdk")
        XCTAssertEqual(changeCount, 1)

        settings.appLauncherAndroidSDKPath = nil

        XCTAssertNil(AppSettings(defaults: defaults).appLauncherAndroidSDKPath)
        XCTAssertEqual(changeCount, 2)
    }
    func testOlderDiscoveryCannotOverwriteResultsAfterSDKPathChanges() async {
        let gate = AppLauncherAndroidEmulatorDiscoveryGate()
        let catalog = AppLauncherAndroidEmulatorCatalog(
            sdkPath: "old",
            discover: { sdkPath in await gate.discover(sdkPath ?? "") }
        )
        let oldEmulator = AppLauncherAndroidEmulator(
            name: "Old AVD",
            emulatorURL: URL(fileURLWithPath: "/old-sdk/emulator/emulator"),
            adbURL: nil,
            status: .stopped
        )
        let currentEmulator = AppLauncherAndroidEmulator(
            name: "Current AVD",
            emulatorURL: URL(fileURLWithPath: "/new-sdk/emulator/emulator"),
            adbURL: nil,
            status: .stopped
        )

        let oldRefresh = Task { @MainActor in await catalog.refresh() }
        await gate.waitForStart("old")
        catalog.updateSDKPath("new")
        let currentRefresh = Task { @MainActor in await catalog.refresh() }
        await gate.waitForStart("new")
        await gate.complete("new", with: [currentEmulator])
        await currentRefresh.value
        await gate.complete("old", with: [oldEmulator])
        await oldRefresh.value

        XCTAssertEqual(catalog.emulators, [currentEmulator])
    }

    func testSDKPathChangeRestartsAnActiveCatalog() async {
        let oldEmulator = AppLauncherAndroidEmulator(
            name: "Old AVD",
            emulatorURL: URL(fileURLWithPath: "/old-sdk/emulator/emulator"),
            adbURL: nil,
            status: .stopped
        )
        let currentEmulator = AppLauncherAndroidEmulator(
            name: "Current AVD",
            emulatorURL: URL(fileURLWithPath: "/new-sdk/emulator/emulator"),
            adbURL: nil,
            status: .stopped
        )
        let initialResult = expectation(description: "initial AVD discovery")
        let updatedResult = expectation(description: "discovery after SDK path change")
        let catalog = AppLauncherAndroidEmulatorCatalog(
            sdkPath: "old",
            discover: { path in path == "new" ? [currentEmulator] : [oldEmulator] }
        )
        catalog.onEmulatorsChanged = { emulators in
            if emulators == [oldEmulator] { initialResult.fulfill() }
            if emulators == [currentEmulator] { updatedResult.fulfill() }
        }

        catalog.start()
        await fulfillment(of: [initialResult], timeout: 2)
        catalog.updateSDKPath("new")
        await fulfillment(of: [updatedResult], timeout: 2)

        XCTAssertEqual(catalog.emulators, [currentEmulator])
        catalog.stop()
    }

    func testStoppingCatalogFencesLateDiscoveryResults() async {
        let gate = AppLauncherAndroidEmulatorDiscoveryGate()
        let catalog = AppLauncherAndroidEmulatorCatalog(
            sdkPath: "sdk",
            discover: { sdkPath in await gate.discover(sdkPath ?? "") }
        )
        let lateEmulator = AppLauncherAndroidEmulator(
            name: "Late AVD",
            emulatorURL: URL(fileURLWithPath: "/sdk/emulator/emulator"),
            adbURL: nil,
            status: .stopped
        )
        var updates: [[AppLauncherAndroidEmulator]] = []
        catalog.onEmulatorsChanged = { updates.append($0) }

        let refresh = Task { @MainActor in await catalog.refresh() }
        await gate.waitForStart("sdk")
        catalog.stop()
        await gate.complete("sdk", with: [lateEmulator])
        await refresh.value

        XCTAssertEqual(catalog.emulators, [])
        XCTAssertEqual(updates, [[]])
    }


    private func makeAVDFeedbackSDK(
        under root: URL,
        environmentFile: URL,
        processIDFile: URL
    ) throws -> URL {
        try makeSDK(
            under: root,
            emulatorScript: """
            #!/bin/sh
            if [ "$2" = "Crash" ]; then
              exit 7
            fi
            printf '%s\\n%s\\n%s\\n' "$ANDROID_HOME" "$ANDROID_SDK_ROOT" "$PATH" > '\(environmentFile.path)'
            printf '%s\\n' "$$" > '\(processIDFile.path)'
            exec /bin/sleep 1000
            """,
            adbScript: """
            #!/bin/sh
            if [ "$1" = "devices" ]; then
              printf 'List of devices attached\\n'
              if [ -f '\(environmentFile.path)' ]; then
                printf 'emulator-5554\\tdevice\\n'
              fi
              exit 0
            fi
            if [ "$1" = "-s" ] && [ "$2" = "emulator-5554" ]; then
              if [ "$3" = "emu" ] && [ "$4" = "avd" ] && [ "$5" = "name" ]; then
                printf 'Pixel 8 API 35\\nOK\\n'
                exit 0
              fi
              if [ "$3" = "shell" ] && [ "$4" = "getprop" ] && [ "$5" = "sys.boot_completed" ]; then
                printf '1\\n'
                exit 0
              fi
              if [ "$3" = "emu" ] && [ "$4" = "kill" ]; then
                /bin/kill -TERM "$(/bin/cat '\(processIDFile.path)')" 2>/dev/null
                exit 0
              fi
            fi
            exit 2
            """
        )
    }

    private func cleanupAVDFeedbackTest(root: URL, processIDFile: URL) {
        if let processIDText = try? String(contentsOf: processIDFile, encoding: .utf8),
           let processID = Int32(processIDText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            let terminator = Process()
            terminator.executableURL = URL(fileURLWithPath: "/bin/kill")
            terminator.arguments = ["-TERM", String(processID)]
            do {
                try terminator.run()
                terminator.waitUntilExit()
            } catch {}
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func makeSDK(
        under root: URL,
        emulatorScript: String,
        adbScript: String
    ) throws -> URL {
        let emulatorDirectory = root.appendingPathComponent("sdk/emulator", isDirectory: true)
        let platformToolsDirectory = root.appendingPathComponent("sdk/platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: emulatorDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: platformToolsDirectory, withIntermediateDirectories: true)
        try writeExecutable(emulatorScript, to: emulatorDirectory.appendingPathComponent("emulator"))
        try writeExecutable(adbScript, to: platformToolsDirectory.appendingPathComponent("adb"))
        return root.appendingPathComponent("sdk", isDirectory: true)
    }

    private func writeExecutable(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url.path
        )
    }
}
private actor AppLauncherAndroidEmulatorDiscoveryGate {
    private var startedPaths = Set<String>()
    private var pending: [String: CheckedContinuation<[AppLauncherAndroidEmulator], Never>] = [:]
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func discover(_ path: String) async -> [AppLauncherAndroidEmulator] {
        await withCheckedContinuation { continuation in
            pending[path] = continuation
            startedPaths.insert(path)
            let waiters = startWaiters.removeValue(forKey: path) ?? []
            waiters.forEach { $0.resume() }
        }
    }

    func waitForStart(_ path: String) async {
        guard !startedPaths.contains(path) else { return }
        await withCheckedContinuation { continuation in
            startWaiters[path, default: []].append(continuation)
        }
    }

    func complete(_ path: String, with emulators: [AppLauncherAndroidEmulator]) {
        pending.removeValue(forKey: path)?.resume(returning: emulators)
    }
}
