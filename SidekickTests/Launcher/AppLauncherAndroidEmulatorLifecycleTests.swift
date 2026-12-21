import Foundation
import XCTest

@MainActor
final class AppLauncherAndroidEmulatorLifecycleTests: XCTestCase {
    func testRelaunchesAVDAfterItsPreviousProcessExits() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/test-temp/AppLauncherAndroidRelaunch.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let attemptFile = root.appendingPathComponent("failed-once")
        let avdNameFile = root.appendingPathComponent("avd-name")
        let processIDFile = root.appendingPathComponent("emulator-pid")
        let liveLaunchFile = root.appendingPathComponent("live-launch-started")
        defer {
            terminateProcess(at: processIDFile)
            try? FileManager.default.removeItem(at: root)
        }

        let sdk = try makeSDK(
            under: root,
            emulatorScript: """
            #!/bin/sh
            if [ "$2" = "CrashOnce" ] && [ ! -f '\(attemptFile.path)' ]; then
              /usr/bin/touch '\(attemptFile.path)'
              exit 7
            fi
            if [ -f '\(liveLaunchFile.path)' ]; then
              exit 8
            fi
            /usr/bin/touch '\(liveLaunchFile.path)'
            printf '%s\\n' "$2" > '\(avdNameFile.path)'
            printf '%s\\n' "$$" > '\(processIDFile.path)'
            exec /bin/sleep 1000
            """,
            adbScript: """
            #!/bin/sh
            if [ "$1" = "devices" ]; then
              printf 'List of devices attached\\n'
              if [ -f '\(avdNameFile.path)' ]; then
                printf 'emulator-5554\\tdevice\\n'
              fi
              exit 0
            fi
            if [ "$1" = "-s" ] && [ "$2" = "emulator-5554" ]; then
              if [ "$3" = "emu" ] && [ "$4" = "avd" ] && [ "$5" = "name" ]; then
                printf '%s\\nOK\\n' "$(/bin/cat '\(avdNameFile.path)')"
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
        let manager = AppLauncherAndroidEmulatorManager(environment: [:], homeDirectory: root)
        let emulator = AppLauncherAndroidEmulator(
            name: "CrashOnce",
            emulatorURL: sdk.appendingPathComponent("emulator/emulator"),
            adbURL: sdk.appendingPathComponent("platform-tools/adb"),
            status: .stopped
        )

        do {
            try await manager.activate(emulator)
            XCTFail("The first emulator process should exit before booting")
            return
        } catch let error as AppLauncherAndroidEmulatorCommandError {
            guard case .emulatorExited(let status) = error else {
                XCTFail("Unexpected emulator activation error: \(error)")
                return
            }
            XCTAssertEqual(status, 7)
        }

        try await manager.activate(emulator)
        XCTAssertEqual(try String(contentsOf: avdNameFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "CrashOnce")

        do {
            try await manager.activate(emulator)
        } catch {
            XCTFail("Reactivation with a stale stopped status should reuse the live emulator: \(error)")
        }

        try await manager.activate(AppLauncherAndroidEmulator(
            name: "CrashOnce",
            emulatorURL: emulator.emulatorURL,
            adbURL: emulator.adbURL,
            status: .running(serial: "emulator-5554")
        ))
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
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func terminateProcess(at processIDFile: URL) {
        guard let processIDText = try? String(contentsOf: processIDFile, encoding: .utf8),
              let processID = Int32(processIDText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return
        }
        let terminator = Process()
        terminator.executableURL = URL(fileURLWithPath: "/bin/kill")
        terminator.arguments = ["-TERM", String(processID)]
        do {
            try terminator.run()
            terminator.waitUntilExit()
        } catch {}
    }
}
