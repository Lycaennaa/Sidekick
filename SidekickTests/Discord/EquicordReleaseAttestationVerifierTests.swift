import Foundation
import XCTest

private actor EquicordAttestationVerifierProbe {
    private var requestedURL: URL?
    private var commandArguments: [String]?

    func recordLookup(_ url: URL) {
        requestedURL = url
    }

    func recordCommand(_ arguments: [String]) {
        commandArguments = arguments
    }

    func snapshot() -> (URL?, [String]?) {
        (requestedURL, commandArguments)
    }
}

@MainActor
final class EquicordReleaseAttestationVerifierTests: XCTestCase {
    func testMissingAttestationIsNonfatalAndUsesAssetDigest() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactURL = try makeArtifact(in: root)
        let probe = EquicordAttestationVerifierProbe()
        let digest = String(repeating: "a", count: 64)
        let verifier = EquicordReleaseAttestationVerifier(
            lookupAttestations: { url in
                await probe.recordLookup(url)
                return false
            },
            runCommand: { _, arguments, _ in
                await probe.recordCommand(arguments)
                return EquicordSourceCommandResult(status: 0, output: "")
            },
            resolveGitHubCLI: { nil }
        )

        let status = try await verifier.verifyIfPublished(sha256: digest, artifactURL: artifactURL)

        XCTAssertEqual(status, .notPublished)
        let snapshot = await probe.snapshot()
        XCTAssertEqual(snapshot.0?.host, "api.github.com")
        XCTAssertTrue(snapshot.0?.path.hasSuffix("/attestations/sha256:\(digest)") == true)
        XCTAssertNil(snapshot.1)
    }

    func testPublishedAttestationUsesPinnedRepositoryAndWorkflow() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactURL = try makeArtifact(in: root)
        let probe = EquicordAttestationVerifierProbe()
        let verifier = EquicordReleaseAttestationVerifier(
            lookupAttestations: { _ in true },
            runCommand: { _, arguments, _ in
                await probe.recordCommand(arguments)
                return EquicordSourceCommandResult(status: 0, output: "verified")
            },
            resolveGitHubCLI: { URL(fileURLWithPath: "/fake/gh") }
        )

        let status = try await verifier.verifyIfPublished(
            sha256: String(repeating: "b", count: 64),
            artifactURL: artifactURL
        )

        XCTAssertEqual(status, .verified)
        let arguments = await probe.snapshot().1
        XCTAssertEqual(arguments?.prefix(3), ["attestation", "verify", artifactURL.path])
        XCTAssertTrue(arguments?.contains("Equicord/Equicord") == true)
        XCTAssertTrue(arguments?.contains("Equicord/Equicord/.github/workflows/build.yml") == true)
        XCTAssertTrue(arguments?.contains("refs/heads/main") == true)
        XCTAssertTrue(arguments?.contains("https://slsa.dev/provenance/v1") == true)
    }

    func testDefaultCommandRunnerExecutesVerifierProcess() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactURL = try makeArtifact(in: root)
        let verifier = EquicordReleaseAttestationVerifier(
            lookupAttestations: { _ in true },
            resolveGitHubCLI: { URL(fileURLWithPath: "/usr/bin/true") }
        )

        let status = try await verifier.verifyIfPublished(
            sha256: String(repeating: "c", count: 64),
            artifactURL: artifactURL
        )

        XCTAssertEqual(status, .verified)
    }

    func testInvalidPublishedAttestationFailsClosed() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactURL = try makeArtifact(in: root)
        let verifier = EquicordReleaseAttestationVerifier(
            lookupAttestations: { _ in true },
            runCommand: { _, _, _ in
                EquicordSourceCommandResult(status: 1, output: "signature verification failed")
            },
            resolveGitHubCLI: { URL(fileURLWithPath: "/fake/gh") }
        )

        do {
            _ = try await verifier.verifyIfPublished(
                sha256: String(repeating: "d", count: 64),
                artifactURL: artifactURL
            )
            XCTFail("An invalid published attestation must block installation.")
        } catch EquicordReleaseAttestationError.verificationFailed(let output) {
            XCTAssertTrue(output.contains("signature verification failed"))
        }
    }

    func testAttestationLookupFailureIsNotTreatedAsMissing() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactURL = try makeArtifact(in: root)
        let verifier = EquicordReleaseAttestationVerifier(
            lookupAttestations: { _ in throw EquicordReleaseAttestationError.lookupFailed },
            runCommand: { _, _, _ in EquicordSourceCommandResult(status: 0, output: "") },
            resolveGitHubCLI: { URL(fileURLWithPath: "/fake/gh") }
        )

        do {
            _ = try await verifier.verifyIfPublished(
                sha256: String(repeating: "e", count: 64),
                artifactURL: artifactURL
            )
            XCTFail("An unavailable attestation lookup must not be treated as no attestation.")
        } catch EquicordReleaseAttestationError.lookupFailed {
        }
    }

    func testPublishedAttestationWithoutGitHubCLIFailsClosed() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactURL = try makeArtifact(in: root)
        let verifier = EquicordReleaseAttestationVerifier(
            lookupAttestations: { _ in true },
            resolveGitHubCLI: { nil }
        )

        do {
            _ = try await verifier.verifyIfPublished(
                sha256: String(repeating: "f", count: 64),
                artifactURL: artifactURL
            )
            XCTFail("Sidekick must not skip verification when an attestation is published.")
        } catch EquicordReleaseAttestationError.githubCLIUnavailable {
        }
    }

    private func makeArtifact(in directory: URL) throws -> URL {
        let artifactURL = directory.appendingPathComponent("desktop.asar")
        try Data("test artifact".utf8).write(to: artifactURL)
        return artifactURL
    }
}
