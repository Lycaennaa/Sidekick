import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

nonisolated enum ClipboardHistoryEnricher {
    static func enrich(_ snapshot: ClipboardHistoryCaptureSnapshot) -> ClipboardHistoryEnrichment {
        let representations = snapshot.payload.items.flatMap(\.representations)
        let textValues = representations.compactMap(textValue)
        let imageRepresentations = representations.filter(isImage)
        // OCR runs whenever an image representation is present, even
        // alongside text: mixed copies (screenshot + text fallback)
        // keep their image text searchable, as before. Text-only
        // copies skip OCR entirely.
        let recognizedText = imageRepresentations
            .map { recognizeText(in: $0.data) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let preview = textValues.first.map(compactPreview)
            ?? (recognizedText.isEmpty ? fallbackPreview(for: snapshot.payload) : compactPreview(recognizedText))
        let thumbnail = imageRepresentations.first.flatMap { makeThumbnail(from: $0.data) }
        let fileURLs = representations
            .filter { $0.typeIdentifier == "public.file-url" }
            .compactMap(fileURLPath)
        let searchableContent = (textValues + [recognizedText] + fileURLs)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let types = Array(Set(representations.map(\.typeIdentifier))).sorted()
        return ClipboardHistoryEnrichment(
            typeIdentifiers: types,
            searchableContent: searchableContent,
            previewText: preview,
            recognizedImageText: recognizedText,
            imagePreviewData: thumbnail,
            fileURLs: fileURLs
        )
    }

    private static func textValue(_ representation: ClipboardHistoryRepresentation) -> String? {
        guard let type = UTType(representation.typeIdentifier),
              type.conforms(to: .text) || type.conforms(to: .url) else {
            return nil
        }
        let data = representation.data
        if type.conforms(to: .url),
           let url = URL(dataRepresentation: data, relativeTo: nil) {
            return url.absoluteString
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .utf16LittleEndian)
            ?? String(data: data, encoding: .utf16BigEndian)
    }

    private static func isImage(_ representation: ClipboardHistoryRepresentation) -> Bool {
        UTType(representation.typeIdentifier)?.conforms(to: .image) == true
    }

    private static func makeThumbnail(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160
                ] as CFDictionary
              ) else {
            return nil
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static func recognizeText(in data: Data) -> String {
        guard CGImageSourceCreateWithData(data as CFData, nil) != nil else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(data: data).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ") ?? ""
        } catch {
            return ""
        }
    }

    private static func fileURLPath(_ representation: ClipboardHistoryRepresentation) -> String? {
        if let url = URL(dataRepresentation: representation.data, relativeTo: nil), url.isFileURL {
            return url.path
        }
        guard let value = String(data: representation.data, encoding: .utf8),
              let url = URL(string: value),
              url.isFileURL else {
            return nil
        }
        return url.path
    }

    private static func compactPreview(_ value: String) -> String {
        let normalized = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard normalized.count > 180 else { return normalized }
        return String(normalized.prefix(177)) + "…"
    }

    private static func fallbackPreview(for payload: ClipboardHistoryPayload) -> String {
        if payload.items.contains(where: { $0.representations.contains(where: isImage) }) {
            return "Image"
        }
        if payload.items.contains(where: {
            $0.representations.contains { $0.typeIdentifier == "public.file-url" }
        }) {
            return "File reference"
        }
        let types = Array(Set(payload.items.flatMap(\.representations).map(\.typeIdentifier))).sorted()
        return types.first.map { "Clipboard item · \($0)" } ?? "Clipboard item"
    }
}
