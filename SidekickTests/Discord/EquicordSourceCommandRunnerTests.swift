import Darwin
import Foundation
import XCTest

@MainActor
final class EquicordSourceCommandRunnerTests: XCTestCase {
    func testPnpmShebangFindsNodeInResolvedToolSearchPath() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let binDirectory = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        let nodeURL = binDirectory.appendingPathComponent("node")
        try FileManager.default.createSymbolicLink(
            at: nodeURL,
            withDestinationURL: URL(fileURLWithPath: "/bin/sh")
        )
        let pnpmURL = binDirectory.appendingPathComponent("pnpm")
        try "#!/usr/bin/env node\nexit 0\n".write(to: pnpmURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pnpmURL.path)

        let runner = EquicordSourceCommandRunner(
            inheritedEnvironment: ["PATH": "/usr/bin:/bin"],
            additionalSearchDirectories: [binDirectory.path]
        )
        let result = try await runner.run(
            executable: pnpmURL,
            arguments: [],
            directory: root,
            operationGeneration: 1
        )

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output, "")
    }

    func testCapturesCombinedOutputAndExitStatus() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try await EquicordSourceCommandRunner().run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf stdout-message; printf stderr-message >&2; exit 7"],
            directory: root,
            operationGeneration: 1
        )
        XCTAssertEqual(result.status, 7)
        XCTAssertTrue(result.output.contains("stdout-message"))
        XCTAssertTrue(result.output.contains("stderr-message"))
    }

    func testCommandOutputRetainsOnlyBoundedTail() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = #"i=0; while [ "$i" -lt 10000 ]; do printf abcdefghij; i=$((i + 1)); done"#
        let result = try await EquicordSourceCommandRunner().run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            directory: root,
            operationGeneration: 1
        )
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output.utf8.count, 64 * 1024)
        XCTAssertFalse(result.output.hasPrefix("abcdefghij"))
    }

    func testTaskCancellationTerminatesDescendantsBeforeReturning() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let startedPipe = root.appendingPathComponent("child-started")
        let releasePipe = root.appendingPathComponent("child-release")
        let lateWrite = root.appendingPathComponent("child-late-write")
        XCTAssertEqual(mkfifo(startedPipe.path, mode_t(S_IRUSR | S_IWUSR)), 0)
        XCTAssertEqual(mkfifo(releasePipe.path, mode_t(S_IRUSR | S_IWUSR)), 0)

        let releaseDescriptor = open(releasePipe.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard releaseDescriptor >= 0 else {
            XCTFail("Could not keep the descendant release pipe open.")
            return
        }
        defer { close(releaseDescriptor) }

        let script = #"""
            /bin/sh -c 'printf "%s\n" "$$" > "$1"; IFS= read -r _ < "$2"; printf late > "$3"' child "$1" "$2" "$3" &
            wait
            """#
        let runner = EquicordSourceCommandRunner()
        let started = expectation(description: "descendant entered its blocking operation")
        let pidReader = Task.detached {
            let handle = try FileHandle(forReadingFrom: startedPipe)
            defer { try? handle.close() }
            let data = try handle.readToEnd() ?? Data()
            started.fulfill()
            guard let text = String(data: data, encoding: .utf8) else { throw POSIXError(.EILSEQ) }
            return text
        }
        let operation = Task {
            try await runner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", script, "runner", startedPipe.path, releasePipe.path, lateWrite.path],
                directory: root,
                operationGeneration: 1
            )
        }

        await fulfillment(of: [started], timeout: 5)
        let unblockReader = open(startedPipe.path, O_WRONLY | O_NONBLOCK)
        if unblockReader >= 0 { close(unblockReader) }
        let childPIDText = try await pidReader.value
        guard let childPID = pid_t(childPIDText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            _ = try? await operation.value
            XCTFail("The descendant did not report its process ID.")
            return
        }

        operation.cancel()
        do {
            _ = try await operation.value
            XCTFail("A cancelled command task must throw after its process group exits.")
        } catch is CancellationError {
        }

        let childResult = kill(childPID, 0)
        let childError = errno
        XCTAssertEqual(childResult, -1)
        XCTAssertEqual(childError, ESRCH)
        let releaseMessage = "continue\n"
        _ = releaseMessage.withCString { write(releaseDescriptor, $0, releaseMessage.utf8.count) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: lateWrite.path))
    }

    func testCancelledGenerationCannotSpawnAfterCancelWinsActorRace() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("stale-command-ran")
        let runner = EquicordSourceCommandRunner()
        await runner.cancelCurrent(operationGeneration: 1)

        do {
            _ = try await runner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "printf stale > \"$1\"", "runner", marker.path],
                directory: root,
                operationGeneration: 1
            )
            XCTFail("A command from a cancelled generation must not spawn.")
        } catch is CancellationError {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        let status = try await runner.run(
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: [],
            directory: root,
            operationGeneration: 2
        )
        XCTAssertEqual(status.status, 0)
    }
}
