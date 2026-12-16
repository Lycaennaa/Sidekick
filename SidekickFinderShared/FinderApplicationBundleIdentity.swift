import Foundation

nonisolated struct FinderApplicationBundleIdentity: Equatable, Sendable {
    let volumeNumber: UInt64
    let fileNumber: UInt64

    static func capture(at url: URL) -> FinderApplicationBundleIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let volumeNumber = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else {
            return nil
        }
        return FinderApplicationBundleIdentity(
            volumeNumber: volumeNumber,
            fileNumber: fileNumber
        )
    }
}