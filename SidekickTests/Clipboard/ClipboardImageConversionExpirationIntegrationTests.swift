import AppKit
import XCTest

final class ClipboardImageConversionExpirationIntegrationTests: XCTestCase {
    @MainActor
    func testDefaultControllerExpiresConvertedClipboardAfterDelayChanges() async throws {
        let pasteboard = makePasteboard()
        let outputDirectory = try temporaryDirectory()
        let cleanup = expectation(description: "Converted clipboard artifact expired")
        var expectedURL: URL?
        var cleanupSignaled = false
        let controller = ClipboardImageConversionController(
            pasteboard: pasteboard,
            expirationInterval: nil,
            outputDirectory: outputDirectory,
            onArtifactCleanupComplete: { url in
                guard url == expectedURL, !cleanupSignaled else { return }
                cleanupSignaled = true
                cleanup.fulfill()
            },
            onMessage: { _ in }
        )
        defer {
            controller.terminate()
            pasteboard.clearContents()
            try? FileManager.default.removeItem(at: outputDirectory)
        }

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setData(try pngData(width: 4, height: 3), forType: .png))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        guard case let .converted(url) = await convert(with: controller) else {
            return XCTFail("Expected a converted clipboard image")
        }
        expectedURL = url

        controller.updateExpirationInterval(0.05)
        await fulfillment(of: [cleanup], timeout: 5)

        XCTAssertTrue(pasteboard.pasteboardItems?.isEmpty ?? true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
