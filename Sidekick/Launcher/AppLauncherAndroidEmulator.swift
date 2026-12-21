import Foundation

nonisolated struct AppLauncherAndroidEmulator: Equatable, Identifiable, Sendable {
    enum Status: Equatable, Sendable {
        case running(serial: String)
        case stopped
        case unavailable

        var displayName: String {
            switch self {
            case .running:
                "Running"
            case .stopped:
                "Stopped"
            case .unavailable:
                "Status unavailable"
            }
        }
    }

    let name: String
    let emulatorURL: URL
    let adbURL: URL?
    let status: Status

    var id: String { name }
}

nonisolated struct AppLauncherAndroidEmulatorCommandResult: Sendable {
    let status: Int32
    let output: String
}

nonisolated struct AppLauncherAndroidEmulatorCommandRunner: Sendable {
    private static let maximumOutputBytes = 1_048_576

    func run(
        executableURL: URL,
        arguments: [String],
        timeout: Duration = .seconds(30)
    ) async throws -> AppLauncherAndroidEmulatorCommandResult {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice

        let outputTask = Task {
            try await Self.readOutput(from: outputPipe.fileHandleForReading)
        }

        do {
            let status = try await withThrowingTaskGroup(of: Int32.self) { group in
                group.addTask {
                    try await withTaskCancellationHandler {
                        try Task.checkCancellation()
                        return try await withCheckedThrowingContinuation { continuation in
                            process.terminationHandler = { terminatedProcess in
                                continuation.resume(returning: terminatedProcess.terminationStatus)
                            }
                            do {
                                try process.run()
                                outputPipe.fileHandleForWriting.closeFile()
                                if Task.isCancelled { process.terminate() }
                            } catch {
                                outputPipe.fileHandleForWriting.closeFile()
                                continuation.resume(throwing: error)
                            }
                        }
                    } onCancel: {
                        if process.isRunning { process.terminate() }
                    }
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw AppLauncherAndroidEmulatorCommandError.commandTimedOut
                }
                guard let status = try await group.next() else { throw CancellationError() }
                group.cancelAll()
                return status
            }
            let output = try await outputTask.value
            try Task.checkCancellation()
            return AppLauncherAndroidEmulatorCommandResult(status: status, output: output)
        } catch {
            outputPipe.fileHandleForWriting.closeFile()
            if process.isRunning { process.terminate() }
            outputPipe.fileHandleForReading.closeFile()
            outputTask.cancel()
            _ = try? await outputTask.value
            throw error
        }
    }


    func launch(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        onTermination: (@Sendable (Int32) -> Void)? = nil
    ) throws -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = environment
        process.terminationHandler = { terminatedProcess in
            onTermination?(terminatedProcess.processIdentifier)
        }
        try process.run()
        return process
    }

    private static func readOutput(from fileHandle: FileHandle) async throws -> String {
        var output = Data()
        output.reserveCapacity(4_096)
        var exceededLimit = false

        for try await byte in fileHandle.bytes {
            guard output.count < maximumOutputBytes else {
                exceededLimit = true
                continue
            }
            output.append(byte)
        }

        guard !exceededLimit else { throw AppLauncherAndroidEmulatorCommandError.outputTooLarge }
        guard let string = String(data: output, encoding: .utf8) else {
            throw AppLauncherAndroidEmulatorCommandError.invalidUTF8
        }
        return string
    }
}

actor AppLauncherAndroidEmulatorManager {
    private enum RunningDeviceLookup {
        case unavailable
        case available(serialByName: [String: String], hasUnidentifiedEmulator: Bool)
    }
    private struct LaunchedEmulatorProcess {
        let process: Process
        let token: UUID
    }

    private let commandRunner = AppLauncherAndroidEmulatorCommandRunner()
    private let environment: [String: String]
    private let homeDirectory: URL
    private var launchedProcesses: [String: LaunchedEmulatorProcess] = [:]

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    func availableEmulators(sdkPath: String?) async -> [AppLauncherAndroidEmulator]? {
        guard let emulatorURL = AppLauncherAndroidSDKLocator.executableURL(
            named: "emulator",
            sdkPath: sdkPath,
            environment: environment,
            homeDirectory: homeDirectory
        ) else {
            return nil
        }

        let avdList: AppLauncherAndroidEmulatorCommandResult
        do {
            avdList = try await commandRunner.run(executableURL: emulatorURL, arguments: ["-list-avds"])
        } catch {
            return nil
        }
        guard avdList.status == 0 else { return nil }
        let names = Self.avdNames(in: avdList.output)
        guard !names.isEmpty else { return [] }

        let adbURL = AppLauncherAndroidSDKLocator.executableURL(
            named: "adb",
            sdkPath: sdkPath,
            environment: environment,
            homeDirectory: homeDirectory
        )
        let runningDevices: RunningDeviceLookup
        if let adbURL {
            runningDevices = await runningDeviceLookup(
                adbURL: adbURL,
                knownNames: Set(names),
                deadline: ContinuousClock().now.advanced(by: Self.adbCommandTimeout)
            )
        } else {
            runningDevices = .unavailable
        }

        return names.map { name in
            let status: AppLauncherAndroidEmulator.Status
            switch runningDevices {
            case .unavailable:
                status = .unavailable
            case .available(let serialByName, let hasUnidentifiedEmulator):
                if let serial = serialByName[name] {
                    status = .running(serial: serial)
                } else if hasUnidentifiedEmulator {
                    status = .unavailable
                } else {
                    status = .stopped
                }
            }
            return AppLauncherAndroidEmulator(
                name: name,
                emulatorURL: emulatorURL,
                adbURL: adbURL,
                status: status
            )
        }
    }

    func activate(_ emulator: AppLauncherAndroidEmulator) async throws {
        try Task.checkCancellation()
        switch emulator.status {
        case .running(let serial):
            guard let adbURL = emulator.adbURL else {
                throw AppLauncherAndroidEmulatorCommandError.adbUnavailable
            }
            let currentAVD = try await commandRunner.run(
                executableURL: adbURL,
                arguments: ["-s", serial, "emu", "avd", "name"]
            )
            guard currentAVD.status == 0,
                  Self.avdName(in: currentAVD.output) == emulator.name else {
                throw AppLauncherAndroidEmulatorCommandError.deviceChanged
            }
            try Task.checkCancellation()
            let stopResult = try await commandRunner.run(
                executableURL: adbURL,
                arguments: ["-s", serial, "emu", "kill"]
            )
            guard stopResult.status == 0 else {
                throw AppLauncherAndroidEmulatorCommandError.commandFailed("adb", stopResult.status)
            }
        case .stopped, .unavailable:
            let process: Process
            if let launchedProcess = launchedProcesses[emulator.id],
               launchedProcess.process.isRunning {
                process = launchedProcess.process
            } else {
                let identifier = emulator.id
                let token = UUID()
                let newProcess = try commandRunner.launch(
                    executableURL: emulator.emulatorURL,
                    arguments: ["-avd", emulator.name, "-no-snapshot-load"],
                    environment: AppLauncherAndroidSDKLocator.environmentForEmulator(
                        executableURL: emulator.emulatorURL,
                        baseEnvironment: environment
                    ),
                    onTermination: { [weak self] _ in
                        Task { await self?.forgetLaunchedProcess(identifier, token: token) }
                    }
                )
                process = newProcess
                launchedProcesses[identifier] = LaunchedEmulatorProcess(process: newProcess, token: token)
            }
            if let adbURL = emulator.adbURL {
                try await waitForBoot(emulator, adbURL: adbURL, process: process)
            }
        }
    }

    private func waitForBoot(
        _ emulator: AppLauncherAndroidEmulator,
        adbURL: URL,
        process: Process
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.bootConfirmationResultDeadline)
        while clock.now < deadline {
            try Task.checkCancellation()
            guard process.isRunning else {
                throw AppLauncherAndroidEmulatorCommandError.emulatorExited(process.terminationStatus)
            }

            let lookup = await runningDeviceLookup(
                adbURL: adbURL,
                knownNames: [emulator.name],
                deadline: deadline
            )
            try Task.checkCancellation()
            guard clock.now < deadline else { break }
            let remainingTime = deadline - clock.now
            guard remainingTime > .zero else { break }
            if case .available(let serialByName, _) = lookup,
               let serial = serialByName[emulator.name] {
                let bootResult = try await commandRunner.run(
                    executableURL: adbURL,
                    arguments: ["-s", serial, "shell", "getprop", "sys.boot_completed"],
                    timeout: min(Self.adbCommandTimeout, remainingTime)
                )
                try Task.checkCancellation()
                guard clock.now < deadline else { break }
                guard process.isRunning else {
                    throw AppLauncherAndroidEmulatorCommandError.emulatorExited(process.terminationStatus)
                }
                if bootResult.status == 0,
                   bootResult.output.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                    return
                }
            }

            guard process.isRunning else {
                throw AppLauncherAndroidEmulatorCommandError.emulatorExited(process.terminationStatus)
            }
            try await Task.sleep(for: Self.bootConfirmationPollInterval)
        }
        throw AppLauncherAndroidEmulatorCommandError.bootConfirmationTimedOut
    }

    private static let bootConfirmationPollInterval = Duration.seconds(1)
    private static let bootConfirmationResultDeadline = Duration.seconds(180)
    private static let adbCommandTimeout = Duration.seconds(30)

    private func runningDeviceLookup(
        adbURL: URL,
        knownNames: Set<String>,
        deadline: ContinuousClock.Instant
    ) async -> RunningDeviceLookup {
        let clock = ContinuousClock()
        func nextCommandTimeout() -> Duration? {
            let remaining = deadline - clock.now
            guard remaining > .zero else { return nil }
            return min(Self.adbCommandTimeout, remaining)
        }

        guard let timeout = nextCommandTimeout() else { return .unavailable }
        let devicesResult: AppLauncherAndroidEmulatorCommandResult
        do {
            devicesResult = try await commandRunner.run(
                executableURL: adbURL,
                arguments: ["devices"],
                timeout: timeout
            )
        } catch {
            return .unavailable
        }
        guard devicesResult.status == 0 else { return .unavailable }

        var serialByName: [String: String] = [:]
        var hasUnidentifiedEmulator = false
        for line in devicesResult.output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { continue }
            let serial = String(fields[0])
            guard serial.hasPrefix("emulator-") else { continue }
            guard !serial.contains("\0"), fields[1] == "device" else {
                hasUnidentifiedEmulator = true
                continue
            }

            let avdResult: AppLauncherAndroidEmulatorCommandResult
            do {
                guard let timeout = nextCommandTimeout() else { return .unavailable }
                avdResult = try await commandRunner.run(
                    executableURL: adbURL,
                    arguments: ["-s", serial, "emu", "avd", "name"],
                    timeout: timeout
                )
            } catch {
                hasUnidentifiedEmulator = true
                continue
            }
            guard avdResult.status == 0,
                  let name = Self.avdName(in: avdResult.output),
                  knownNames.contains(name) else {
                hasUnidentifiedEmulator = true
                continue
            }
            serialByName[name] = serial
        }

        return .available(
            serialByName: serialByName,
            hasUnidentifiedEmulator: hasUnidentifiedEmulator
        )
    }

    private func forgetLaunchedProcess(_ name: String, token: UUID) {
        guard launchedProcesses[name]?.token == token else { return }
        launchedProcesses.removeValue(forKey: name)
    }

    private static func avdNames(in output: String) -> [String] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline)
            .compactMap { line in
                let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty,
                      !name.contains("\0"),
                      seen.insert(name).inserted else {
                    return nil
                }
                return name
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func avdName(in output: String) -> String? {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0.caseInsensitiveCompare("OK") != .orderedSame }
    }
}

nonisolated enum AppLauncherAndroidEmulatorCommandError: LocalizedError {
    case outputTooLarge
    case invalidUTF8
    case adbUnavailable
    case deviceChanged
    case commandFailed(String, Int32)
    case commandTimedOut
    case bootConfirmationTimedOut
    case emulatorExited(Int32)

    var errorDescription: String? {
        switch self {
        case .outputTooLarge:
            "Android emulator command output exceeded the accepted size."
        case .invalidUTF8:
            "Android emulator command returned invalid text."
        case .adbUnavailable:
            "Android Debug Bridge is unavailable."
        case .deviceChanged:
            "The Android emulator changed before the requested action."
        case .commandFailed(let command, let status):
            "\(command) exited with status \(status)."
        case .commandTimedOut:
            "Android SDK command did not complete before its timeout."
        case .bootConfirmationTimedOut:
            "Android emulator did not report a completed boot before the confirmation deadline."
        case .emulatorExited(let status):
            "Android emulator exited before boot completed with status \(status)."
        }
    }
}

