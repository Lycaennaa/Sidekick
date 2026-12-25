import CryptoKit
import Foundation

nonisolated enum EquicordArtifactLifetime: Equatable, Sendable {
    case temporary
    case retainedSource
}

nonisolated
struct EquicordReleaseArtifact: Sendable {
    let fileURL: URL
    let version: String
    let lifetime: EquicordArtifactLifetime
    let releasePublishedAt: Date?
    let verifiedSHA256: String?
    let attestationStatus: EquicordReleaseAttestationStatus?
    let sourceCommit: String?
    let sourceCommitDate: Date?

    nonisolated init(
        fileURL: URL,
        version: String,
        lifetime: EquicordArtifactLifetime = .temporary,
        releasePublishedAt: Date? = nil,
        verifiedSHA256: String? = nil,
        attestationStatus: EquicordReleaseAttestationStatus? = nil,
        sourceCommit: String? = nil,
        sourceCommitDate: Date? = nil
    ) throws {
        let normalizedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._+-"))
        guard !normalizedVersion.isEmpty,
              normalizedVersion.count <= 128,
              normalizedVersion.unicodeScalars.allSatisfy(allowedCharacters.contains) else {
            throw EquicordReleaseError.invalidRelease
        }
        _ = try EquicordAsarArchive.inspect(
            fileAt: fileURL,
            maximumAcceptedBytes: 512 * 1024 * 1024
        )
        self.fileURL = fileURL
        self.version = normalizedVersion
        self.lifetime = lifetime
        self.releasePublishedAt = releasePublishedAt
        self.verifiedSHA256 = verifiedSHA256
        self.attestationStatus = attestationStatus
        self.sourceCommit = sourceCommit
        self.sourceCommitDate = sourceCommitDate
    }
}

nonisolated
enum EquicordReleaseError: LocalizedError {
    case invalidRelease
    case unavailableAsset
    case missingAssetDigest
    case assetDigestMismatch(expected: String, actual: String)
    case unexpectedResponse
    case temporaryFileCleanupFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidRelease:
            "GitHub returned an invalid Equicord release or ASAR file."
        case .unavailableAsset:
            "The latest Equicord release does not contain desktop.asar."
        case .missingAssetDigest:
            "GitHub did not provide a valid SHA-256 digest for desktop.asar. The release was not installed."
        case .assetDigestMismatch(let expected, let actual):
            "The Equicord release digest did not match. Expected \(expected), " +
                "received \(actual). The release was not installed."
        case .unexpectedResponse:
            "GitHub returned an unexpected response while downloading Equicord."
        case .temporaryFileCleanupFailed(let path):
            "The temporary Equicord download remains at \(path)."
        }
    }
}

nonisolated
enum EquicordReleaseDigest {
    static func expectedSHA256(from value: String?) throws -> String {
        guard let value, value.hasPrefix("sha256:") else {
            throw EquicordReleaseError.missingAssetDigest
        }
        let digest = String(value.dropFirst("sha256:".count)).lowercased()
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
            throw EquicordReleaseError.missingAssetDigest
        }
        return digest
    }

    static func sha256(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated
private struct EquicordReleaseAsset: Decodable {
    let name: String
    let browserDownloadURL: URL
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case digest
    }
}

nonisolated
private struct EquicordRelease: Decodable {
    let tagName: String
    let publishedAt: String
    let assets: [EquicordReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case publishedAt = "published_at"
        case assets
    }
}

actor EquicordReleaseDownloader {
    private let session: URLSession
    private let attestationVerifier: EquicordReleaseAttestationVerifier
    private let releaseURL = URL(string: "https://api.github.com/repos/Equicord/Equicord/releases/latest")!

    init(
        session: URLSession = .shared,
        attestationVerifier: EquicordReleaseAttestationVerifier? = nil
    ) {
        self.session = session
        self.attestationVerifier = attestationVerifier ?? EquicordReleaseAttestationVerifier(session: session)
    }

    func downloadLatest() async throws -> EquicordReleaseArtifact {
        let release = try await fetchLatestRelease()
        guard let asset = release.assets.first(where: { $0.name == "desktop.asar" }) else {
            throw EquicordReleaseError.unavailableAsset
        }
        let expectedDigest = try EquicordReleaseDigest.expectedSHA256(from: asset.digest)
        guard let publishedAt = ISO8601DateFormatter().date(from: release.publishedAt) else {
            throw EquicordReleaseError.invalidRelease
        }
        let assetURL = asset.browserDownloadURL
        guard assetURL.scheme?.lowercased() == "https",
              assetURL.host?.lowercased() == "github.com",
              assetURL.user == nil,
              assetURL.password == nil,
              assetURL.port == nil,
              assetURL.query == nil,
              assetURL.fragment == nil,
              assetURL.path.hasPrefix("/Equicord/Equicord/releases/download/"),
              assetURL.path.hasSuffix("/desktop.asar") else {
            throw EquicordReleaseError.unavailableAsset
        }

        var assetRequest = URLRequest(url: assetURL)
        assetRequest.setValue("Sidekick Discord installer", forHTTPHeaderField: "User-Agent")
        assetRequest.timeoutInterval = 120
        let (downloadURL, assetResponse) = try await session.download(for: assetRequest)
        guard let httpResponse = assetResponse as? HTTPURLResponse,
              httpResponse.statusCode == 200,
              httpResponse.url?.scheme?.lowercased() == "https",
              let finalHost = httpResponse.url?.host?.lowercased(),
              ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(finalHost) else {
            try removeTemporaryDownload(at: downloadURL)
            throw EquicordReleaseError.unexpectedResponse
        }

        do {
            let actualDigest = try EquicordReleaseDigest.sha256(fileAt: downloadURL)
            guard actualDigest == expectedDigest else {
                throw EquicordReleaseError.assetDigestMismatch(expected: expectedDigest, actual: actualDigest)
            }
            let attestationStatus = try await attestationVerifier.verifyIfPublished(
                sha256: actualDigest,
                artifactURL: downloadURL
            )
            return try EquicordReleaseArtifact(
                fileURL: downloadURL,
                version: release.tagName,
                releasePublishedAt: publishedAt,
                verifiedSHA256: actualDigest,
                attestationStatus: attestationStatus,
            )
        } catch {
            try? removeTemporaryDownload(at: downloadURL)
            throw error
        }
    }

    private func fetchLatestRelease() async throws -> EquicordRelease {
        var request = URLRequest(url: releaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Sidekick Discord installer", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200,
              httpResponse.url?.scheme?.lowercased() == "https",
              httpResponse.url?.host?.lowercased() == "api.github.com",
              data.count <= 2 * 1024 * 1024 else {
            throw EquicordReleaseError.unexpectedResponse
        }
        return try JSONDecoder().decode(EquicordRelease.self, from: data)
    }

    private func removeTemporaryDownload(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw EquicordReleaseError.temporaryFileCleanupFailed(url.path)
        }
    }
}
