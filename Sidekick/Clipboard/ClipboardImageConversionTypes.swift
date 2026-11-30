import Foundation

@MainActor
struct ClipboardImageConversionCapturedSource {
    let images: [ClipboardImageConversionImage]
    let skippedImageCount: Int
    let changeCount: Int
    let snapshot: PasteboardSnapshot
}

@MainActor
enum ClipboardImageConversionCapture {
    case source(ClipboardImageConversionCapturedSource)
    case alreadyOutputFormat
    case noImage
    case unavailable
    case failed
    case stale
}

enum ClipboardImageConversionSkipReason {
    case invalidImage
    case failed
    case unavailable
}

struct ClipboardImageConversionImage: Sendable {
    let source: ClipboardImageSource
    let preserveOriginalEncoding: Bool
}
enum ClipboardImageSource: Sendable {
    case data(Data)
    case files([URL], fallback: Data?)
}
