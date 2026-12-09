import Darwin
import Foundation

nonisolated struct EquicordSourceCommandResult: Sendable {
    let status: Int32
    let output: String
}

actor EquicordSourceCommandRunner {
    private let inheritedEnvironment: [String: String]
    private let additionalSearchDirectories: [String]

    init(
        inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        additionalSearchDirectories: [String] = EquicordSourceTools.fallbackSearchDirectories
    ) {
        self.inheritedEnvironment = inheritedEnvironment
        self.additionalSearchDirectories = additionalSearchDirectories
    }

    private var activeProcessGroup: pid_t?
    private var activeRunID: UUID?
    private var activeOperationGeneration: UInt64?
    private var cancelledThroughGeneration: UInt64?

    func run(
        executable: URL,
        arguments: [String],
        directory: URL,
        operationGeneration: UInt64
    ) async throws -> EquicordSourceCommandResult {
        try checkCanStart(operationGeneration: operationGeneration)
        let (processGroup, outputDescriptor) = try Self.spawn(
            executable: executable,
            arguments: arguments,
            directory: directory,
            inheritedEnvironment: inheritedEnvironment,
            additionalSearchDirectories: additionalSearchDirectories
        )
        let runID = UUID()
        activeProcessGroup = processGroup
        activeRunID = runID
        activeOperationGeneration = operationGeneration
        defer {
            if activeRunID == runID,
               activeProcessGroup == processGroup,
               activeOperationGeneration == operationGeneration {
                activeProcessGroup = nil
                activeRunID = nil
                activeOperationGeneration = nil
            }
        }
        let outputTask = Task.detached(priority: .utility) {
            try Self.captureOutput(outputDescriptor)
        }

        let status: Int32
        do {
            status = try await withTaskCancellationHandler {
                try await Task.detached(priority: .utility) {
                    try Self.waitForProcess(processGroup)
                }.value
            } onCancel: {
                Task.detached(priority: .utility) {
                    Self.terminateProcessGroup(processGroup)
                }
            }
        } catch {
            await Task.detached(priority: .utility) {
                Self.terminateProcessGroup(processGroup)
            }.value
            _ = try? await outputTask.value
            guard activeRunID == runID,
                  activeProcessGroup == processGroup,
                  activeOperationGeneration == operationGeneration else {
                throw CancellationError()
            }
            activeProcessGroup = nil
            activeRunID = nil
            activeOperationGeneration = nil
            throw error
        }

        if Self.processGroupExists(processGroup) {
            await Task.detached(priority: .utility) {
                Self.terminateProcessGroup(processGroup)
            }.value
        }
        let output = try await outputTask.value
        try Task.checkCancellation()
        guard activeRunID == runID,
              activeProcessGroup == processGroup,
              activeOperationGeneration == operationGeneration else {
            throw CancellationError()
        }
        activeProcessGroup = nil
        activeRunID = nil
        activeOperationGeneration = nil
        return EquicordSourceCommandResult(status: status, output: output)
    }

    private func checkCanStart(operationGeneration: UInt64) throws {
        try Task.checkCancellation()
        if let cancelledThroughGeneration, operationGeneration <= cancelledThroughGeneration {
            throw CancellationError()
        }
    }

    func cancelCurrent(operationGeneration: UInt64) {
        if cancelledThroughGeneration.map({ operationGeneration > $0 }) ?? true {
            cancelledThroughGeneration = operationGeneration
        }
        guard activeOperationGeneration == operationGeneration,
              let activeProcessGroup else {
            return
        }
        Self.terminateProcessGroup(activeProcessGroup)
    }

    private nonisolated static func spawn(
        executable: URL,
        arguments: [String],
        directory: URL,
        inheritedEnvironment: [String: String],
        additionalSearchDirectories: [String]
    ) throws -> (pid_t, Int32) {
        var outputDescriptors: [Int32] = [0, 0]
        guard pipe(&outputDescriptors) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let outputRead = outputDescriptors[0]
        let outputWrite = outputDescriptors[1]
        var retainReadDescriptor = false
        defer {
            _ = close(outputWrite)
            if !retainReadDescriptor { _ = close(outputRead) }
        }
        _ = fcntl(outputRead, F_SETFD, FD_CLOEXEC)
        _ = fcntl(outputWrite, F_SETFD, FD_CLOEXEC)

        var actions = try makeFileActions(
            directory: directory,
            outputRead: outputRead,
            outputWrite: outputWrite
        )
        defer { posix_spawn_file_actions_destroy(&actions) }

        var attributes: posix_spawnattr_t?
        let attributesResult = posix_spawnattr_init(&attributes)
        guard attributesResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: attributesResult) ?? .EIO)
        }
        defer { posix_spawnattr_destroy(&attributes) }
        let groupResult = posix_spawnattr_setpgroup(&attributes, 0)
        let flagsResult = posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        guard groupResult == 0, flagsResult == 0 else {
            let code = groupResult != 0 ? groupResult : flagsResult
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }

        let argumentPointers = try makeCStringPointers([executable.path] + arguments)
        defer { freeCStringPointers(argumentPointers) }
        let environmentPointers = try makeEnvironmentPointers(
            inherited: inheritedEnvironment,
            additionalSearchDirectories: additionalSearchDirectories
        )
        defer { freeCStringPointers(environmentPointers) }

        var processID: pid_t = 0
        let spawnResult = argumentPointers.withUnsafeBufferPointer { argv in
            environmentPointers.withUnsafeBufferPointer { envp in
                executable.path.withCString {
                    posix_spawn(&processID, $0, &actions, &attributes, argv.baseAddress, envp.baseAddress)
                }
            }
        }
        guard spawnResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: spawnResult) ?? .EIO)
        }
        retainReadDescriptor = true
        return (processID, outputRead)
    }

    private nonisolated static func makeFileActions(
        directory: URL,
        outputRead: Int32,
        outputWrite: Int32
    ) throws -> posix_spawn_file_actions_t? {
        var actions: posix_spawn_file_actions_t?
        let initializationResult = posix_spawn_file_actions_init(&actions)
        guard initializationResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: initializationResult) ?? .EIO)
        }
        let directoryResult = directory.path.withCString {
            posix_spawn_file_actions_addchdir_np(&actions, $0)
        }
        let stdoutResult = posix_spawn_file_actions_adddup2(&actions, outputWrite, STDOUT_FILENO)
        let stderrResult = posix_spawn_file_actions_adddup2(&actions, outputWrite, STDERR_FILENO)
        let readCloseResult = posix_spawn_file_actions_addclose(&actions, outputRead)
        let writeCloseResult = posix_spawn_file_actions_addclose(&actions, outputWrite)
        let results = [directoryResult, stdoutResult, stderrResult, readCloseResult, writeCloseResult]
        guard results.allSatisfy({ $0 == 0 }) else {
            let code: Int32 = results.compactMap(\.self)
                .compactMap(\.self)
                .first(where: { $0 != 0 })
                ?? POSIXErrorCode.EIO.rawValue
            posix_spawn_file_actions_destroy(&actions)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return actions
    }

    private nonisolated static func makeEnvironmentPointers(
        inherited: [String: String],
        additionalSearchDirectories: [String]
    ) throws -> [UnsafeMutablePointer<CChar>?] {
        var environment = inherited
        var searchDirectories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        searchDirectories.append(contentsOf: additionalSearchDirectories)
        var seenSearchDirectories = Set<String>()
        environment["PATH"] = searchDirectories
            .filter { !$0.isEmpty && seenSearchDirectories.insert($0).inserted }
            .joined(separator: ":")
        let values = environment.map { "\($0.key)=\($0.value)" }.sorted()
        return try makeCStringPointers(values)
    }

    private nonisolated static func captureOutput(_ descriptor: Int32) throws -> String {
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        let maximumBytes = 64 * 1024
        var tail = Data()
        while let chunk = try handle.read(upToCount: 16 * 1024), !chunk.isEmpty {
            tail.append(chunk)
            if tail.count > maximumBytes {
                tail.removeFirst(tail.count - maximumBytes)
            }
        }
        return String(bytes: tail, encoding: .utf8) ?? ""
    }

    private nonisolated static func makeCStringPointers(_ values: [String]) throws -> [UnsafeMutablePointer<CChar>?] {
        var pointers: [UnsafeMutablePointer<CChar>?] = []
        for value in values {
            guard let pointer = strdup(value) else {
                freeCStringPointers(pointers)
                throw POSIXError(.ENOMEM)
            }
            pointers.append(pointer)
        }
        pointers.append(nil)
        return pointers
    }

    private nonisolated static func freeCStringPointers(_ pointers: [UnsafeMutablePointer<CChar>?]) {
        for pointer in pointers {
            if let pointer { free(pointer) }
        }
    }

    private nonisolated static func waitForProcess(_ processID: pid_t) throws -> Int32 {
        var waitStatus: Int32 = 0
        while true {
            let result = waitpid(processID, &waitStatus, 0)
            if result == processID {
                return (waitStatus & 0x7f) == 0 ? (waitStatus >> 8) & 0xff : 128 + (waitStatus & 0x7f)
            }
            if result == -1, errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private nonisolated static func processGroupExists(_ processGroup: pid_t) -> Bool {
        if kill(-processGroup, 0) == 0 { return true }
        return errno == EPERM
    }

    // Keep inherited descendants from overlapping the next source-build command.
    private nonisolated static func terminateProcessGroup(_ processGroup: pid_t) {
        guard processGroupExists(processGroup) else { return }
        _ = kill(-processGroup, SIGTERM)
        let graceDeadline = DispatchTime.now() + .milliseconds(500)
        while processGroupExists(processGroup), DispatchTime.now() < graceDeadline {
            usleep(10_000)
        }
        if processGroupExists(processGroup) {
            _ = kill(-processGroup, SIGKILL)
        }
        while processGroupExists(processGroup) {
            usleep(10_000)
        }
    }
}
