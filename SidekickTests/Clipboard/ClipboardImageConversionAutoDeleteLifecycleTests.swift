import AppKit
import XCTest

@MainActor
final class ClipboardImageConversionAutoDeleteLifecycleTests: XCTestCase {
    func testSupersededClipboardDeletesConvertedArtifactWhenAutoDeleteDisabled() async throws {
        let pasteboard = makeTransactionalPasteboard()
        let directory = try temporaryDirectory()
        var convertedURL: URL?
        let cleanup = expectation(description: "Superseded converted artifact cleanup completed")
        let controller = ClipboardImageConversionController(
            pasteboard: pasteboard,
            expirationInterval: nil,
            outputDirectory: directory,
            fileURLReader: InlinePasteboardFileURLReader(),
            payloadReader: InlinePasteboardPayloadReader(),
            onArtifactCleanupComplete: { url in
                guard url == convertedURL else { return }
                cleanup.fulfill()
            },
            onMessage: { _ in }
        )
        defer {
            controller.terminate()
            try? FileManager.default.removeItem(at: directory)
        }

        pasteboard.clearContents()
        pasteboard.setData(try pngData(width: 2, height: 2), forType: .png)
        guard case let .converted(url) = await convert(with: controller) else {
            return XCTFail("Expected converted WebP")
        }
        convertedURL = url

        pasteboard.clearContents()
        pasteboard.setString("new clipboard value", forType: .string)
        await fulfillment(of: [cleanup], timeout: 5)

        XCTAssertEqual(pasteboard.string(forType: .string), "new clipboard value")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFailedReconversionPreservesLeaseAfterPasteboardRollback() async throws {
        let pasteboard = makeTransactionalPasteboard()
        let directory = try temporaryDirectory()
        let payloadReader = DelayedReplacementVerificationPayloadReader(pasteboard: pasteboard)
        var expectedExpiredURL: URL?
        var cleanupSignaled = false
        let cleanup = expectation(description: "Restored artifact expiration completed")
        let controller = ClipboardImageConversionController(
            pasteboard: pasteboard,
            expirationInterval: 60,
            outputDirectory: directory,
            fileURLReader: InlinePasteboardFileURLReader(),
            payloadReader: payloadReader,
            onArtifactCleanupComplete: { url in
                guard url == expectedExpiredURL, !cleanupSignaled else { return }
                cleanupSignaled = true
                cleanup.fulfill()
            },
            onMessage: { _ in }
        )
        defer {
            controller.terminate()
            payloadReader.resumeFailure()
            try? FileManager.default.removeItem(at: directory)
        }

        pasteboard.clearContents()
        pasteboard.setData(try pngData(width: 2, height: 2), forType: .png)
        guard case let .converted(originalURL) = await convert(with: controller) else {
            return XCTFail("Expected initial converted WebP")
        }
        payloadReader.arm(sourceChangeCount: pasteboard.changeCount)

        let reconversion = Task { await convert(with: controller) }
        await fulfillment(of: [payloadReader.replacementVerificationStarted], timeout: 5)
        controller.updateExpirationInterval(nil)
        try await Task.sleep(for: .milliseconds(350))
        controller.cancelPendingConversion()
        payloadReader.resumeFailure()
        let result = await reconversion.value

        XCTAssertEqual(result, .stale)
        XCTAssertEqual(pasteboard.string(forType: .fileURL), originalURL.absoluteString)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))

        expectedExpiredURL = originalURL
        controller.updateExpirationInterval(0.05)
        await fulfillment(of: [cleanup], timeout: 5)

        XCTAssertTrue(pasteboard.pasteboardItems?.isEmpty ?? true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
    }
}

@MainActor
private final class DelayedReplacementVerificationPayloadReader: PasteboardPayloadReading {
    private let pasteboard: PasteboardSnapshotFakePasteboard
    let replacementVerificationStarted = XCTestExpectation(
        description: "Replacement verification reached the new file"
    )
    private var sourceChangeCount: Int?
    private var didBlock = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(pasteboard: PasteboardSnapshotFakePasteboard) {
        self.pasteboard = pasteboard
    }

    func arm(sourceChangeCount: Int) {
        self.sourceChangeCount = sourceChangeCount
    }

    func readData(
        from item: NSPasteboardItem,
        forType type: NSPasteboard.PasteboardType,
        maximumBytes: Int
    ) async -> PasteboardPayloadReader.Result {
        if !didBlock,
           let sourceChangeCount,
           pasteboard.changeCount != sourceChangeCount,
           item.string(forType: .fileURL) != nil {
            didBlock = true
            replacementVerificationStarted.fulfill()
            await withCheckedContinuation { continuation = $0 }
            return .missing
        }
        guard let data = item.data(forType: type) else { return .missing }
        guard data.count <= maximumBytes else {
            return .tooLarge(byteCount: data.count)
        }
        return .data(data)
    }

    func resumeFailure() {
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume()
    }
}
