import Foundation
import UniformTypeIdentifiers

enum FinderImageBackgroundRemovalOutput {
    nonisolated static func isRegularImageFile(_ url: URL) -> Bool {
        guard FinderImageBackgroundRemovalRequestURL.isImageURL(url),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey]) else {
            return false
        }
        return values.isRegularFile == true
    }

    nonisolated static func url(for inputURL: URL, collisionNumber: Int = 1) -> URL {
        let collisionSuffix = collisionNumber == 1 ? "" : " \(collisionNumber)"
        let outputSuffix = "-background-removed\(collisionSuffix).png"
        let maxStemByteCount = max(1, 255 - outputSuffix.utf8.count)
        var stem = inputURL.deletingPathExtension().lastPathComponent
        if stem.isEmpty {
            stem = "Image"
        }
        while stem.utf8.count > maxStemByteCount {
            stem.removeLast()
        }
        let filename = "\(stem)\(outputSuffix)"
        return inputURL.deletingLastPathComponent().appendingPathComponent(filename)
    }

    nonisolated static func commitTemporaryOutput(at temporaryURL: URL, for inputURL: URL) throws -> URL {
        var collisionNumber = 1
        while true {
            let outputURL = url(for: inputURL, collisionNumber: collisionNumber)
            if FileManager.default.fileExists(atPath: outputURL.path) {
                collisionNumber += 1
                continue
            }
            do {
                try FileManager.default.moveItem(at: temporaryURL, to: outputURL)
                return outputURL
            } catch {
                guard FileManager.default.fileExists(atPath: outputURL.path) else {
                    throw error
                }
                collisionNumber += 1
            }
        }
    }
}
