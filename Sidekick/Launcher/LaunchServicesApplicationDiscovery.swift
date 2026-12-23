import AppKit
import CoreFoundation
import Darwin

actor LaunchServicesApplicationDiscovery {
    static let shared = LaunchServicesApplicationDiscovery()
    private typealias CopyAllApplicationURLsFunction = @convention(c) (
        UnsafeMutablePointer<Unmanaged<CFArray>?>
    ) -> Int32

    private static let supportedOSMajorVersions = 15...26
    private static let launchServicesFrameworkPath =
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices"

    private var launchServicesFrameworkHandle: UnsafeMutableRawPointer?
    private var copyAllApplicationURLs: CopyAllApplicationURLsFunction?
    private var didResolvePrivateAPI = false
    private enum ApplicationCacheEntry {
        case materialized(AppLauncherApplication, signature: String)
        case excluded
        case failed(signature: String)
    }

    private var cachedApplicationsByPath: [String: ApplicationCacheEntry] = [:]

    func applications() -> [AppLauncherApplication]? {
        let registeredURLs = registeredApplicationURLs()
        let installedURLs = installedApplicationURLs()
        guard let urls = Self.combinedApplicationURLs(
            registered: registeredURLs,
            installed: installedURLs
        ) else {
            return nil
        }

        return refreshApplications(for: urls)
    }

    nonisolated static func combinedApplicationURLs(
        registered: [URL]?,
        installed: [URL]?
    ) -> [URL]? {
        guard registered != nil || installed != nil else { return nil }
        return (registered ?? []) + (installed ?? [])
    }

    func refreshApplications(for urls: [URL]) -> [AppLauncherApplication] {
        var currentURLsByPath: [String: URL] = [:]
        for url in urls {
            let standardizedURL = url.standardizedFileURL
            currentURLsByPath[standardizedURL.path] = standardizedURL
        }

        let removedPaths = cachedApplicationsByPath.keys.filter { currentURLsByPath[$0] == nil }
        for path in removedPaths {
            cachedApplicationsByPath.removeValue(forKey: path)
        }

        for (path, url) in currentURLsByPath {
            switch cachedApplicationsByPath[path] {
            case let .some(.materialized(_, previousSignature)):
                let signature = Self.bundleContentSignature(at: url)
                if signature != previousSignature {
                    cachedApplicationsByPath[path] = applicationCacheEntry(at: url, signature: signature)
                }
            case .some(.excluded):
                continue
            case let .some(.failed(previousSignature)):
                let signature = Self.bundleContentSignature(at: url)
                if signature != previousSignature {
                    cachedApplicationsByPath[path] = applicationCacheEntry(at: url, signature: signature)
                }
            case .none:
                if Self.shouldExcludeDevelopmentBuildApplication(at: url)
                    || Self.shouldExcludeHelperPath(at: url) {
                    cachedApplicationsByPath[path] = .excluded
                    continue
                }

                let signature = Self.bundleContentSignature(at: url)
                cachedApplicationsByPath[path] = applicationCacheEntry(at: url, signature: signature)
            }
        }

        let applications = cachedApplicationsByPath.values.compactMap { entry -> AppLauncherApplication? in
            guard case let .materialized(application, _) = entry else { return nil }
            return application
        }
        return sortedUnique(applications)
    }

    private func applicationCacheEntry(
        at url: URL,
        signature: String
    ) -> ApplicationCacheEntry {
        if let application = application(at: url) {
            return .materialized(application, signature: signature)
        }
        return .failed(signature: signature)
    }

    nonisolated static func shouldExcludeDevelopmentBuildApplication(at url: URL) -> Bool {
        let pathComponents = url.standardizedFileURL.pathComponents.map { $0.lowercased() }
        if pathComponents.contains("deriveddata") {
            return true
        }

        return zip(pathComponents, pathComponents.dropFirst()).contains {
            $0.0 == ".t3" && $0.1 == "worktrees"
        }
    }

    nonisolated static func shouldExcludeHelperApplication(
        at url: URL,
        names: [String],
        isBackgroundOnly: Bool
    ) -> Bool {
        guard !isBackgroundOnly else { return true }
        return shouldExcludeHelperPath(at: url) || names.contains(where: isElectronHelperName)
    }

    private nonisolated static func shouldExcludeHelperPath(at url: URL) -> Bool {
        let path = url.standardizedFileURL.path.lowercased()
        let helperLocations = [
            "/contents/frameworks/",
            "/contents/helpers/",
            "/contents/xpcservices/",
            "/contents/library/loginitems/",
            "/library/privilegedhelpertools/"
        ]
        return helperLocations.contains(where: { path.contains($0) })
    }

    private nonisolated static func isElectronHelperName(_ name: String) -> Bool {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedName == "electron helper" || normalizedName.hasPrefix("electron helper (") {
            return true
        }

        let helperProcessSuffixes = [
            " helper (gpu)",
            " helper (renderer)",
            " helper (plugin)",
            " helper (utility)"
        ]
        return helperProcessSuffixes.contains(where: { normalizedName.hasSuffix($0) })
    }

    private nonisolated static func infoValueIsTrue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber {
            return number.boolValue
        }
        if let string = value as? String {
            return ["1", "YES"].contains(string.uppercased())
        }
        return false
    }

    private func resolvePrivateAPIIfNeeded() {
        guard !didResolvePrivateAPI else { return }
        didResolvePrivateAPI = true

        let majorVersion = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        guard Self.supportedOSMajorVersions.contains(majorVersion),
              let handle = dlopen(Self.launchServicesFrameworkPath, RTLD_NOW | RTLD_LOCAL) else {
            return
        }
        launchServicesFrameworkHandle = handle

        guard let symbol = dlsym(handle, "_LSCopyAllApplicationURLs") else {
            return
        }

        // Tourbillon documents this private C ABI as:
        // OSStatus _LSCopyAllApplicationURLs(CFArrayRef *outURLs).
        // Keep the bridge within the supported OS range above; later major releases use the
        // directory fallback until the symbol ABI and ownership behavior are revalidated.
        copyAllApplicationURLs = unsafeBitCast(symbol, to: CopyAllApplicationURLsFunction.self)
    }

    private func registeredApplicationURLs() -> [URL]? {
        resolvePrivateAPIIfNeeded()
        guard let copyAllApplicationURLs else { return nil }

        var unmanagedArray: Unmanaged<CFArray>?
        let status = copyAllApplicationURLs(&unmanagedArray)
        guard status == 0, let unmanagedArray else { return nil }

        // The private function name and Tourbillon contract follow Core Foundation Copy Rule,
        // so this consumes the returned +1 array. Each CFURL inside the array is borrowed and
        // remains valid while the array is retained in this scope.
        let array = unmanagedArray.takeRetainedValue()
        return (0..<CFArrayGetCount(array)).compactMap { index in
            guard let address = CFArrayGetValueAtIndex(array, index) else { return nil }
            let applicationURL = Unmanaged<CFURL>.fromOpaque(address).takeUnretainedValue()
            return applicationURL as URL
        }
    }

    private func installedApplicationURLs() -> [URL]? {
        let installRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Applications", isDirectory: true)
        ]
        return installedApplicationURLs(under: installRoots)
    }

    func installedApplicationURLs(under roots: [URL]) -> [URL]? {
        var didReadDirectory = false
        var foundURLs: [URL] = []

        for root in roots {
            guard let urls = applicationURLs(under: root) else { continue }
            didReadDirectory = true
            foundURLs.append(contentsOf: urls)
        }

        guard didReadDirectory else { return nil }
        return foundURLs
    }

    private func applicationURLs(under directory: URL) -> [URL]? {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles],
            errorHandler: nil
        ) else {
            return nil
        }

        var applicationURLs: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                  values.isDirectory == true else {
                continue
            }

            if url.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                let applicationURL = url.standardizedFileURL
                applicationURLs.append(applicationURL)
                enumerator.skipDescendants()
                applicationURLs.append(contentsOf: nestedApplicationURLs(inside: applicationURL))
            } else if values.isPackage == true {
                enumerator.skipDescendants()
            }
        }
        return applicationURLs
    }

    private func nestedApplicationURLs(inside appURL: URL) -> [URL] {
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let applicationDirectories = [
            contentsURL.appendingPathComponent("Applications", isDirectory: true),
            contentsURL.appendingPathComponent("Developer", isDirectory: true)
                .appendingPathComponent("Applications", isDirectory: true)
        ]
        return applicationDirectories.flatMap { applicationURLs(under: $0) ?? [] }
    }
    private nonisolated static func bundleContentSignature(at url: URL) -> String {
        let bundleURL = url.standardizedFileURL
        let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist")
        let executableDirectoryURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let fixedURLs = [bundleURL, contentsURL, infoPlistURL, executableDirectoryURL]
        // One directory read that returns attributes inline, instead of a
        // plain listing plus a separate stat per executable entry.
        let executableEntries = (try? FileManager.default.contentsOfDirectory(
            at: executableDirectoryURL,
            includingPropertiesForKeys: Self.signatureResourceKeys,
            options: []
        )) ?? []
        let executableSignatures = executableEntries.map { entry -> String in
            fileEntrySignature(at: entry, resourceValues: try? entry.resourceValues(forKeys: Set(Self.signatureResourceKeys)))
        }

        return (fixedURLs.map(fileEntrySignature(at:)) + executableSignatures)
            .sorted()
            .joined(separator: "\n")
    }

    private static let signatureResourceKeys: [URLResourceKey] = [
        .volumeIdentifierKey, .fileIdentifierKey, .fileSizeKey,
        .contentModificationDateKey
    ]

    private nonisolated static func fileEntrySignature(at url: URL) -> String {
        fileEntrySignature(at: url, resourceValues: nil)
    }

    private nonisolated static func fileEntrySignature(
        at url: URL,
        resourceValues: URLResourceValues?
    ) -> String {
        let standardizedURL = url.standardizedFileURL
        let path = standardizedURL.path
        let pathIdentity = "\(path.utf8.count):\(path)"
        if let values = resourceValues {
            return signature(
                pathIdentity: pathIdentity,
                volumeIdentifier: values.volumeIdentifier.map { "\($0)" },
                fileIdentifier: values.fileIdentifier.map(String.init),
                size: values.fileSize,
                permissions: nil,
                modificationDate: values.contentModificationDate
            )
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            return "\(pathIdentity)|missing"
        }
        return signature(
            pathIdentity: pathIdentity,
            volumeIdentifier: (attributes[.systemNumber] as? NSNumber)?.stringValue,
            fileIdentifier: (attributes[.systemFileNumber] as? NSNumber)?.stringValue,
            size: (attributes[.size] as? NSNumber)?.intValue,
            permissions: (attributes[.posixPermissions] as? NSNumber)?.intValue,
            modificationDate: attributes[.modificationDate] as? Date
        )
    }

    private nonisolated static func signature(
        pathIdentity: String,
        volumeIdentifier: String?,
        fileIdentifier: String?,
        size: Int?,
        permissions: Int?,
        modificationDate: Date?
    ) -> String {
        [
            pathIdentity,
            volumeIdentifier ?? "-",
            fileIdentifier ?? "-",
            size.map(String.init) ?? "-",
            permissions.map(String.init) ?? "-",
            modificationDate.map { String($0.timeIntervalSince1970.bitPattern, radix: 16) } ?? "-"
        ].joined(separator: "|")
    }
    private func application(at url: URL) -> AppLauncherApplication? {
        let standardizedURL = url.standardizedFileURL
        guard !Self.shouldExcludeDevelopmentBuildApplication(at: standardizedURL),
              standardizedURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              (try? standardizedURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            return nil
        }

        let infoPlistURL = standardizedURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let propertyList = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
              ),
              let infoDictionary = propertyList as? [String: Any],
              let bundleIdentifier = infoDictionary["CFBundleIdentifier"] as? String,
              !bundleIdentifier.isEmpty,
              let executableName = infoDictionary["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              URL(fileURLWithPath: executableName).lastPathComponent == executableName,
              executableName != ".",
              executableName != ".." else {
            return nil
        }

        let displayName = infoDictionary["CFBundleDisplayName"] as? String
        let bundleName = infoDictionary["CFBundleName"] as? String
        let names = [displayName, bundleName, executableName].compactMap { $0 }
        guard !Self.shouldExcludeHelperApplication(
            at: standardizedURL,
            names: names,
            isBackgroundOnly: Self.infoValueIsTrue(infoDictionary["LSBackgroundOnly"])
        ) else {
            return nil
        }

        let executableURL = standardizedURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent(executableName)
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            return nil
        }

        let name = displayName
            ?? bundleName
            ?? standardizedURL.deletingPathExtension().lastPathComponent
        return AppLauncherApplication(
            url: standardizedURL,
            name: name,
            bundleIdentifier: bundleIdentifier
        )
    }

    private func sortedUnique(
        _ applications: [AppLauncherApplication]
    ) -> [AppLauncherApplication] {
        var applicationsByPath: [String: AppLauncherApplication] = [:]
        for application in applications {
            applicationsByPath[application.url.path] = application
        }

        return applicationsByPath.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }
}