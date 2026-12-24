import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ScreenshotPNGEncoder {
    static func encodeInBackground(_ image: CGImage) async -> Data? {
        // Detached is intentional: synchronous CGImageDestination work
        // with no actor or task-local relationship. Cancellation is
        // not preemptive here — `encode` cannot be interrupted
        // mid-call — so callers revalidate currency instead of relying
        // on cancel. The handle is awaited here; failure surfaces as
        // nil.
        let worker = Task.detached(priority: .userInitiated) {
            Self.encode(image)
        }
        return await worker.value
    }

    private static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
