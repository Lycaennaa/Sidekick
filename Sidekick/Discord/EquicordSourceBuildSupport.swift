import Foundation

struct EquicordSourceTools: Sendable {
    let git: URL
    let node: URL
    let pnpm: URL

    let corepack: URL?

    init(git: URL, node: URL, pnpm: URL, corepack: URL? = nil) {
        self.git = git
        self.node = node
        self.pnpm = pnpm
        self.corepack = corepack
    }

    nonisolated static let fallbackSearchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
}
private enum EquicordPnpmVersionOutput {
    private static let versionPattern =
        #"[vV]?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?"#

    static func version(in output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline).reversed() {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = versionRange(in: line) else { continue }
            var version = String(line[range])
            if version.first == "v" || version.first == "V" {
                version.removeFirst()
            }
            if let buildMetadata = version.firstIndex(of: "+") {
                version = String(version[..<buildMetadata])
            }
            return version
        }
        return nil
    }

    private static func versionRange(in line: String) -> Range<String.Index>? {
        var searchStart = line.startIndex
        while searchStart < line.endIndex,
              let range = line.range(
                of: versionPattern,
                options: .regularExpression,
                range: searchStart..<line.endIndex
              ) {
            let preceding = range.lowerBound == line.startIndex
                ? nil
                : line[line.index(before: range.lowerBound)]
            let following = range.upperBound == line.endIndex ? nil : line[range.upperBound]
            if preceding.map(isASCIIAlphanumeric) != true,
               following.map(isVersionContinuation) != true {
                return range
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return (48...57).contains(scalar.value)
            || (65...90).contains(scalar.value)
            || (97...122).contains(scalar.value)
    }

    private static func isVersionContinuation(_ character: Character) -> Bool {
        character == "." || character == "-" || isASCIIAlphanumeric(character)
    }

    static func clean(_ output: String) -> String {
        var cleaned = String.UnicodeScalarView()
        var inEscapeSequence = false
        var inControlSequence = false
        for scalar in output.unicodeScalars {
            if inEscapeSequence {
                if inControlSequence {
                    if (0x40...0x7E).contains(scalar.value) {
                        inEscapeSequence = false
                        inControlSequence = false
                    }
                } else if scalar == "[" {
                    inControlSequence = true
                } else {
                    inEscapeSequence = false
                }
                continue
            }
            guard scalar.value == 0x1B else {
                cleaned.append(scalar)
                continue
            }
            inEscapeSequence = true
        }
        return String(cleaned)
    }
}

typealias EquicordSourceRunCommand = @MainActor @Sendable (
    URL,
    [String],
    URL,
    UInt64
) async throws -> EquicordSourceCommandResult

enum EquicordSourceBuildError: LocalizedError {
    case missingTool(String)
    case incompatibleTool(String, String, String, String)
    case invalidCheckout
    case sourceUnavailable
    case sourceDestinationExists
    case unsafeRemote
    case unsafeUserPluginDirectory
    case sourceOperationInProgress
    case commandFailed(String, Int32, String, String)
    case buildOutputUnavailable
    case sourceRevisionUnavailable
    case commandLogUnavailable(String)
    case cleanupFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingTool(let tool):
            return """
            Install Git, Node.js 22 or newer, and the pnpm version pinned by Equicord, then restart Sidekick.
            Missing: \(tool).
            Setup: https://git-scm.com/download/mac, https://nodejs.org/en/download, https://pnpm.io/installation
            """
        case .incompatibleTool(let tool, let detected, let required, let setupURL):
            return "\(tool) \(detected) is installed, but Equicord requires \(required). " +
                "Update it using \(setupURL), then retry."
        case .invalidCheckout:
            return "The retained Equicord source is not a recognized upstream checkout. It was left untouched."
        case .sourceUnavailable:
            return "There is no retained Equicord checkout to update. Choose Dev and build it first."
        case .sourceDestinationExists:
            return "The Equicord source folder appeared during cloning. No existing files were overwritten."
        case .unsafeRemote:
            return "The retained checkout's origin is not the official Equicord repository. " +
                "No source update was attempted."
        case .unsafeUserPluginDirectory:
            return "The retained source has a userplugins path that Sidekick cannot safely inspect. No Release install was started."
        case .sourceOperationInProgress:
            return "Wait for the Dev build or source update to finish before managing userplugins."
        case .commandFailed(let command, let status, let output, let logPath):
            let details = output.isEmpty ? "" : "\n\nCommand output:\n\(output)"
            return "\(command) failed with exit status \(status).\(details)\n\nFull command log: \(logPath)"
        case .buildOutputUnavailable:
            return "The source build did not produce a regular dist/desktop.asar archive."
        case .sourceRevisionUnavailable:
            return "Git did not return a valid Equicord source revision and commit date."
        case .commandLogUnavailable(let path):
            return """
            Sidekick could not write the Equicord command log at \(path).
            Check that the Application Support folder is writable.
            """
        case .cleanupFailed(let path):
            return "Sidekick could not clean up its temporary clone at \(path)."
        }
    }
}

nonisolated struct EquicordSourceRevision: Sendable {
    let commit: String
    let date: Date
}

@MainActor
final class EquicordSourceCommandSession {
    private static let maximumLogBytes = 512 * 1024
    private static let maximumErrorOutputCharacters = 2_400

    private let executeCommand: EquicordSourceRunCommand
    private let generation: UInt64
    private let currentGeneration: @MainActor @Sendable () -> UInt64
    private let supportDirectoryURL: URL
    private let sourceDirectoryURL: URL
    let commandLogURL: URL

    init(
        executeCommand: @escaping EquicordSourceRunCommand,
        generation: UInt64,
        currentGeneration: @escaping @MainActor @Sendable () -> UInt64,
        supportDirectoryURL: URL,
        sourceDirectoryURL: URL,
        commandLogURL: URL
    ) {
        self.executeCommand = executeCommand
        self.generation = generation
        self.currentGeneration = currentGeneration
        self.supportDirectoryURL = supportDirectoryURL
        self.sourceDirectoryURL = sourceDirectoryURL
        self.commandLogURL = commandLogURL
    }

    func checkGeneration() throws {
        try Task.checkCancellation()
        guard generation == currentGeneration() else { throw CancellationError() }
    }

    func beginCommandLog(_ operation: String) throws {
        let header = "\(operation) started \(ISO8601DateFormatter().string(from: Date()))\n\n"
        do {
            try Data(header.utf8).write(to: commandLogURL, options: .atomic)
        } catch {
            throw EquicordSourceBuildError.commandLogUnavailable(commandLogURL.path)
        }
    }

    func runCommand(
        _ executable: URL,
        _ arguments: [String],
        _ directory: URL
    ) async throws -> EquicordSourceCommandResult {
        try checkGeneration()
        let result: EquicordSourceCommandResult
        do {
            result = try await executeCommand(executable, arguments, directory, generation)
        } catch {
            try checkGeneration()
            try appendCommandLog(
                executable: executable,
                arguments: arguments,
                directory: directory,
                result: "Command runner error: \(error.localizedDescription)"
            )
            throw error
        }
        try checkGeneration()
        try appendCommandLog(
            executable: executable,
            arguments: arguments,
            directory: directory,
            result: "\(result.output)\n[exit status: \(result.status)]"
        )
        guard result.status == 0 else {
            let excerpt = String(result.output.suffix(Self.maximumErrorOutputCharacters))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw EquicordSourceBuildError.commandFailed(
                "\(executable.lastPathComponent) \(arguments.joined(separator: " "))",
                result.status,
                excerpt,
                commandLogURL.path
            )
        }
        return result
    }

    func checkGitAndNodeVersions(_ tools: EquicordSourceTools) async throws {
        try await checkGitVersion(tools.git)
        let result = try await runCommand(tools.node, ["--version"], supportDirectoryURL)
        let detected = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = detected.hasPrefix("v") ? String(detected.dropFirst()) : detected
        let major = version.split(separator: ".").first.flatMap { Int($0) }
        guard let major, major >= 22 else {
            throw EquicordSourceBuildError.incompatibleTool(
                "Node.js",
                detected.isEmpty ? "an unknown version" : detected,
                "22 or newer",
                "https://nodejs.org/en/download"
            )
        }
    }

    func checkGitVersion(_ git: URL) async throws {
        let result = try await runCommand(git, ["--version"], supportDirectoryURL)
        let detected = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard detected.hasPrefix("git version ") else {
            throw EquicordSourceBuildError.incompatibleTool(
                "Git",
                detected.isEmpty ? "an unknown version" : detected,
                "a working Git installation",
                "https://git-scm.com/download/mac"
            )
        }
    }

    func checkPnpmVersion(
        _ executable: URL,
        required: String,
        arguments: [String] = [],
        directory: URL? = nil
    ) async throws {
        let result = try await runCommand(
            executable,
            arguments + ["--version"],
            directory ?? supportDirectoryURL
        )
        let detectedOutput = EquicordPnpmVersionOutput.clean(result.output)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detectedVersion = EquicordPnpmVersionOutput.version(in: detectedOutput)
        let requiredVersion = EquicordPnpmVersionOutput.version(in: required)
        guard let detectedVersion,
              let requiredVersion,
              detectedVersion == requiredVersion else {
            throw EquicordSourceBuildError.incompatibleTool(
                "pnpm",
                detectedVersion ?? (detectedOutput.isEmpty ? "an unknown version" : detectedOutput),
                requiredVersion ?? required,
                "https://pnpm.io/installation"
            )
        }
    }

    func sourceRevision(using git: URL) async throws -> EquicordSourceRevision {
        let result = try await runCommand(
            git,
            ["show", "-s", "--format=%H%n%cI", "HEAD"],
            sourceDirectoryURL
        )
        let values = result.output.split(whereSeparator: \.isNewline)
        guard values.count == 2,
              values[0].count == 40 || values[0].count == 64,
              values[0].allSatisfy(\.isHexDigit),
              let date = ISO8601DateFormatter().date(from: String(values[1])) else {
            throw EquicordSourceBuildError.sourceRevisionUnavailable
        }
        return EquicordSourceRevision(commit: String(values[0]).lowercased(), date: date)
    }

    static func isOfficialEquicordRemote(_ output: String) -> Bool {
        let remote = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = [
            "https://github.com/equicord/equicord",
            "ssh://git@github.com/equicord/equicord",
            "git@github.com:equicord/equicord"
        ]
        return allowed.contains { remote == $0 || remote == "\($0).git" }
    }

    private func appendCommandLog(
        executable: URL,
        arguments: [String],
        directory: URL,
        result: String
    ) throws {
        let command = ([executable.path] + arguments).joined(separator: " ")
        var entry = Data("$ \(command)\n# directory: \(directory.path)\n".utf8)
        if !result.isEmpty {
            entry.append(Data(result.utf8))
            if !result.hasSuffix("\n") { entry.append(0x0a) }
        }
        entry.append(0x0a)
        do {
            var log = (try? Data(contentsOf: commandLogURL)) ?? Data()
            log.append(entry)
            if log.count > Self.maximumLogBytes {
                log.removeFirst(log.count - Self.maximumLogBytes)
            }
            try log.write(to: commandLogURL, options: .atomic)
        } catch {
            throw EquicordSourceBuildError.commandLogUnavailable(commandLogURL.path)
        }
    }
}
