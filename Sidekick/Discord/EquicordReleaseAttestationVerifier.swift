import Foundation

nonisolated enum EquicordReleaseAttestationStatus: String, Codable, Equatable, Sendable {
    case verified
    case notPublished
}

nonisolated enum EquicordReleaseAttestationError: LocalizedError {
    case lookupFailed
    case githubCLIUnavailable
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .lookupFailed:
            return "Sidekick could not check GitHub for an Equicord artifact attestation. Try again."
        case .githubCLIUnavailable:
            return """
            This release has an artifact attestation, but Sidekick cannot verify it because
            GitHub CLI (gh) is missing. Install it from https://cli.github.com and retry.
            """
        case .verificationFailed(let output):
            let details = output.isEmpty ? "" : "\n\nVerifier output:\n\(output)"
            return "The Equicord artifact attestation did not verify. The release was not installed.\(details)"
        }
    }
}

// This verifier treats an absent attestation as SHA-256-only, but rejects unverifiable published claims.
nonisolated struct EquicordReleaseAttestationVerifier: Sendable {
    typealias LookupAttestations = @Sendable (URL) async throws -> Bool
    typealias RunCommand = @Sendable (URL, [String], URL) async throws -> EquicordSourceCommandResult
    typealias ResolveGitHubCLI = @Sendable () -> URL?

    private static let repository = "Equicord/Equicord"
    private static let signerWorkflow = "Equicord/Equicord/.github/workflows/build.yml"
    private static let maximumLookupResponseBytes = 1024 * 1024

    private let lookupAttestations: LookupAttestations
    private let runCommand: RunCommand
    private let resolveGitHubCLI: ResolveGitHubCLI

    init(
        session: URLSession = .shared,
        lookupAttestations: LookupAttestations? = nil,
        runCommand: RunCommand? = nil,
        resolveGitHubCLI: @escaping ResolveGitHubCLI = Self.resolveGitHubCLI
    ) {
        if let lookupAttestations {
            self.lookupAttestations = lookupAttestations
        } else {
            self.lookupAttestations = { url in
                var request = URLRequest(url: url)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("Sidekick Discord installer", forHTTPHeaderField: "User-Agent")
                request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
                request.timeoutInterval = 20

                let (data, response): (Data, URLResponse)
                do {
                    (data, response) = try await session.data(for: request)
                } catch {
                    throw EquicordReleaseAttestationError.lookupFailed
                }
                guard let httpResponse = response as? HTTPURLResponse,
                      httpResponse.url?.scheme?.lowercased() == "https",
                      httpResponse.url?.host?.lowercased() == "api.github.com",
                      data.count <= Self.maximumLookupResponseBytes else {
                    throw EquicordReleaseAttestationError.lookupFailed
                }
                if httpResponse.statusCode == 404 { return false }
                guard httpResponse.statusCode == 200 else {
                    throw EquicordReleaseAttestationError.lookupFailed
                }
                do {
                    let index = try JSONDecoder().decode(EquicordAttestationIndex.self, from: data)
                    return !index.attestations.isEmpty
                } catch {
                    throw EquicordReleaseAttestationError.lookupFailed
                }
            }
        }

        if let runCommand {
            self.runCommand = runCommand
        } else {
            let commandRunner = EquicordSourceCommandRunner()
            self.runCommand = { executable, arguments, directory in
                try await commandRunner.run(
                    executable: executable,
                    arguments: arguments,
                    directory: directory,
                    operationGeneration: 1
                )
            }
        }
        self.resolveGitHubCLI = resolveGitHubCLI
    }

    func verifyIfPublished(sha256: String, artifactURL: URL) async throws -> EquicordReleaseAttestationStatus {
        guard let indexURL = Self.attestationsURL(for: sha256) else {
            throw EquicordReleaseAttestationError.lookupFailed
        }
        guard try await lookupAttestations(indexURL) else { return .notPublished }
        guard let executable = resolveGitHubCLI() else {
            throw EquicordReleaseAttestationError.githubCLIUnavailable
        }

        let arguments = [
            "attestation", "verify", artifactURL.path,
            "--repo", Self.repository,
            "--signer-workflow", Self.signerWorkflow,
            "--source-ref", "refs/heads/main",
            "--predicate-type", "https://slsa.dev/provenance/v1",
            "--format", "json"
        ]
        let result = try await runCommand(executable, arguments, artifactURL.deletingLastPathComponent())
        guard result.status == 0 else {
            let output = String(result.output.suffix(2_400)).trimmingCharacters(in: .whitespacesAndNewlines)
            throw EquicordReleaseAttestationError.verificationFailed(output)
        }
        return .verified
    }

    private static func attestationsURL(for sha256: String) -> URL? {
        guard sha256.count == 64, sha256.allSatisfy(\.isHexDigit) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/Equicord/Equicord/attestations/sha256:\(sha256.lowercased())"
        components.queryItems = [URLQueryItem(name: "per_page", value: "1")]
        return components.url
    }

    private static func resolveGitHubCLI() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let pathDirectories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let fallbackDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        var seen = Set<String>()
        for directory in pathDirectories + fallbackDirectories where seen.insert(directory).inserted {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("gh")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

private struct EquicordAttestationIndex: Decodable {
    let attestations: [EquicordAttestation]
}

private struct EquicordAttestation: Decodable {
    let bundleURL: URL

    enum CodingKeys: String, CodingKey {
        case bundleURL = "bundle_url"
    }
}
