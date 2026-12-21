import Foundation

nonisolated enum AppLauncherAndroidSDKLocator {
    private static let sdkToolDirectories = ["platform-tools", "emulator", "tools", "tools/bin"]

    static func executableURL(
        named toolName: String,
        sdkPath: String?,
        environment: [String: String],
        homeDirectory: URL
    ) -> URL? {
        var rawRoots = [sdkPath, environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]]
            .compactMap { $0 }
        rawRoots.append(homeDirectory.appendingPathComponent("Library/Android/sdk").path)
        rawRoots.append(homeDirectory.appendingPathComponent("Android/Sdk").path)

        var seenRoots = Set<String>()
        let roots = rawRoots.compactMap { rawPath -> URL? in
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return nil }
            let expandedPath = NSString(string: path).expandingTildeInPath
            let url = URL(fileURLWithPath: expandedPath, isDirectory: true).standardizedFileURL
            guard seenRoots.insert(url.path).inserted else { return nil }
            return url
        }

        let sdkCandidates = roots.flatMap { root in
            sdkToolDirectories.map { directory in
                root.appendingPathComponent(directory, isDirectory: true)
                    .appendingPathComponent(toolName, isDirectory: false)
            }
        }
        let pathDirectories = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        let directDirectories = ["/usr/local/bin", "/opt/homebrew/bin"] + pathDirectories
        let directCandidates = directDirectories.map { directory in
            URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(toolName, isDirectory: false)
        }

        return (sdkCandidates + directCandidates).first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    static func environmentForEmulator(
        executableURL: URL,
        baseEnvironment: [String: String]
    ) -> [String: String] {
        guard let sdkRoot = sdkRootURL(forExecutableURL: executableURL) else {
            return baseEnvironment
        }

        var environment = baseEnvironment
        environment["ANDROID_HOME"] = sdkRoot.path
        environment["ANDROID_SDK_ROOT"] = sdkRoot.path
        var pathDirectories = sdkToolDirectories.map {
            sdkRoot.appendingPathComponent($0, isDirectory: true).path
        }
        if let existingPath = baseEnvironment["PATH"], !existingPath.isEmpty {
            pathDirectories.append(existingPath)
        }
        environment["PATH"] = pathDirectories.joined(separator: ":")
        return environment
    }

    private static func sdkRootURL(forExecutableURL executableURL: URL) -> URL? {
        let executableDirectory = executableURL.deletingLastPathComponent().standardizedFileURL
        switch executableDirectory.lastPathComponent {
        case "emulator", "platform-tools", "tools":
            return executableDirectory.deletingLastPathComponent().standardizedFileURL
        case "bin":
            let toolsDirectory = executableDirectory.deletingLastPathComponent()
            guard toolsDirectory.lastPathComponent == "tools" else { return nil }
            return toolsDirectory.deletingLastPathComponent().standardizedFileURL
        default:
            return nil
        }
    }
}
