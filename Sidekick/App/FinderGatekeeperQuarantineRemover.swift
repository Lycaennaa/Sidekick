import Foundation

nonisolated struct FinderGatekeeperQuarantineRemover: Sendable {
    enum RemovalError: LocalizedError, Sendable {
        case applicationChanged
        case commandFailed

        var errorDescription: String? {
            switch self {
            case .applicationChanged:
                "The selected app changed. Sidekick did not open it."
            case .commandFailed:
                "Sidekick could not remove the app’s quarantine flag. Nothing was opened."
            }
        }
    }

    func removeQuarantine(
        from applicationURL: URL,
        expecting identity: FinderApplicationBundleIdentity
    ) throws {
        guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL),
              FinderApplicationBundleIdentity.capture(at: applicationURL) == identity else {
            throw RemovalError.applicationChanged
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-r", "-d", "com.apple.quarantine", applicationURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw RemovalError.commandFailed
        }
        guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL),
              FinderApplicationBundleIdentity.capture(at: applicationURL) == identity else {
            throw RemovalError.applicationChanged
        }
    }
}