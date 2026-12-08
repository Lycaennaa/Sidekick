import Foundation
import XCTest

@MainActor
final class EquicordReleaseDownloaderTests: XCTestCase {
    func testDefaultDownloaderFetchesAndValidatesRealReleaseArtifact() async throws {
        guard ProcessInfo.processInfo.environment["SIDEKICK_RUN_NETWORK_TESTS"] == "1" else {
            throw XCTSkip("Run just test-equicord-release-network for this live GitHub check.")
        }
        let artifact = try await EquicordReleaseDownloader().downloadLatest()
        defer { try? FileManager.default.removeItem(at: artifact.fileURL) }

        XCTAssertEqual(artifact.lifetime, .temporary)
        XCTAssertFalse(artifact.version.isEmpty)
        XCTAssertNotNil(artifact.releasePublishedAt)
        XCTAssertNotNil(artifact.verifiedSHA256)
        XCTAssertNotNil(artifact.attestationStatus)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.fileURL.path))

        let attributes = try FileManager.default.attributesOfItem(atPath: artifact.fileURL.path)
        let byteCount = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThan(byteCount, 0)
    }

    func testStreamedGitHubDigestMatchesFileContents() throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let asset = root.appendingPathComponent("asset.asar")
        try Data("abc".utf8).write(to: asset)
        let expected = try EquicordReleaseDigest.expectedSHA256(
            from: "sha256:BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD"
        )

        XCTAssertEqual(try EquicordReleaseDigest.sha256(fileAt: asset), expected)
        XCTAssertEqual(expected, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testMissingOrMalformedGitHubDigestFailsClosed() {
        XCTAssertThrowsError(try EquicordReleaseDigest.expectedSHA256(from: nil))
        XCTAssertThrowsError(try EquicordReleaseDigest.expectedSHA256(from: "sha256:1234"))
        XCTAssertThrowsError(try EquicordReleaseDigest.expectedSHA256(from: "md5:"))
    }
}
