import AppKit
import Foundation

enum FinderRunningApplicationLookup {
    nonisolated static func isApplicationBundle(_ url: URL) -> Bool {
        guard url.isFileURL,
              url.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true,
              values.isPackage == true,
              Bundle(url: url)?.executableURL != nil else {
            return false
        }
        return true
    }

    static func applications(at bundleURL: URL) -> [NSRunningApplication] {
        guard bundleURL.isFileURL else { return [] }
        let targetPath = normalizedPath(bundleURL)
        return NSWorkspace.shared.runningApplications.filter { application in
            guard !application.isTerminated,
                  let runningBundleURL = application.bundleURL else {
                return false
            }
            return normalizedPath(runningBundleURL) == targetPath
        }
    }

    static func normalizedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
