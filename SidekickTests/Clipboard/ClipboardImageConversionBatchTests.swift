import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
private final class TimedOutPasteboardFileURLReader: PasteboardFileURLReading {
    func readFileURLData(
        from item: NSPasteboardItem,
        maximumBytes: Int,
        timeout: TimeInterval
    ) async -> PasteboardFileURLReadResult {
        guard item.string(forType: .fileURL) == "file:///timeout.png" else {
            return await SystemPasteboardFileURLReader().readFileURLData(
                from: item,
                maximumBytes: maximumBytes,
                timeout: timeout
            )
        }
        return .timedOut
    }
}

@MainActor
private final class RecordingPasteboardPayloadReader: PasteboardPayloadReading {
    private let reader = SystemPasteboardPayloadReader()
    private(set) var maximumBytesPassed: [Int] = []

    func readData(
        from item: NSPasteboardItem,
        forType type: NSPasteboard.PasteboardType,
        maximumBytes: Int
    ) async -> PasteboardPayloadReader.Result {
        maximumBytesPassed.append(maximumBytes)
        return await reader.readData(from: item, forType: type, maximumBytes: maximumBytes)
    }
}

final class ClipboardImageConversionBatchTests: XCTestCase {
    @MainActor
    func testDefaultDependenciesConvertMixedImageBatchInOrder() async throws {
        let pasteboard = makePasteboard()
        let directory = try temporaryDirectory()
        let controller = ClipboardImageConversionController(
            pasteboard: pasteboard,
            outputDirectory: directory,
            onMessage: { _ in }
        )
        defer {
            controller.terminate()
            pasteboard.clearContents()
            try? FileManager.default.removeItem(at: directory)
        }

        let firstPNG = try pngData(width: 4, height: 3)
        let middlePNG = try pngData(width: 5, height: 2)
        let targetWebP = try ClipboardImageEncoder.encode(
            middlePNG,
            format: .webP,
            isCancelled: { false }
        )
        let lastPNG = try pngData(width: 3, height: 4)
        let webPType = NSPasteboard.PasteboardType(ClipboardImageFormat.webP.typeIdentifier)

        let firstItem = NSPasteboardItem()
        let targetItem = NSPasteboardItem()
        let lastItem = NSPasteboardItem()
        XCTAssertTrue(firstItem.setData(firstPNG, forType: .png))
        XCTAssertTrue(targetItem.setData(targetWebP, forType: webPType))
        XCTAssertTrue(lastItem.setData(lastPNG, forType: .png))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([firstItem, targetItem, lastItem]))

        let result = await convert(with: controller)
        guard case let .convertedBatch(urls, skippedImageCount: 0) = result else {
            return XCTFail("Expected three converted clipboard images, got \(result)")
        }
        XCTAssertEqual(urls.count, 3)
        XCTAssertEqual(urls.map(\.pathExtension), ["webp", "webp", "webp"])
        XCTAssertEqual(try Data(contentsOf: urls[1]), targetWebP)

        let outputItems = try XCTUnwrap(pasteboard.pasteboardItems)
        XCTAssertEqual(outputItems.count, 3)
        for item in outputItems {
            let data = try XCTUnwrap(item.data(forType: webPType))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier)
        }
        let installedURLs = await PasteboardSnapshot.exactFileURLs(
            from: pasteboard,
            maximumItems: PasteboardSnapshotPolicy.maximumItems,
            maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem,
            expectedChangeCount: pasteboard.changeCount
        )
        XCTAssertEqual(installedURLs, urls.map(\.standardizedFileURL))

        controller.terminate()
        await controller.waitForTerminationCleanup()
    }

    @MainActor
    func testBatchKeepsValidOutputWhenAnotherClipboardImageIsInvalid() async throws {
        let pasteboard = makePasteboard()
        let directory = try temporaryDirectory()
        let controller = ClipboardImageConversionController(
            pasteboard: pasteboard,
            outputDirectory: directory,
            onMessage: { _ in }
        )
        defer {
            controller.terminate()
            pasteboard.clearContents()
            try? FileManager.default.removeItem(at: directory)
        }

        let invalidItem = NSPasteboardItem()
        let validItem = NSPasteboardItem()
        XCTAssertTrue(invalidItem.setData(Data("bad image".utf8), forType: .png))
        XCTAssertTrue(validItem.setData(try pngData(width: 4, height: 3), forType: .png))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([invalidItem, validItem]))

        let result = await convert(with: controller)
        guard case let .convertedBatch(urls, skippedImageCount: 1) = result else {
            return XCTFail("Expected one successful output and one skipped image, got \(result)")
        }
        XCTAssertEqual(urls.count, 1)
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[0].path))

        controller.terminate()
        await controller.waitForTerminationCleanup()
    }
    @MainActor
    func testTimedOutFileURLKeepsValidSiblingImage() async throws {
        let pasteboard = makePasteboard()
        let directory = try temporaryDirectory()
        let fileURLReader = TimedOutPasteboardFileURLReader()
        let controller = ClipboardImageConversionController(
            pasteboard: pasteboard,
            outputDirectory: directory,
            fileURLReader: fileURLReader,
            onMessage: { _ in }
        )
        defer {
            controller.terminate()
            pasteboard.clearContents()
            try? FileManager.default.removeItem(at: directory)
        }

        let timedOutItem = NSPasteboardItem()
        let validItem = NSPasteboardItem()
        XCTAssertTrue(timedOutItem.setData(Data("file:///timeout.png".utf8), forType: .fileURL))
        XCTAssertTrue(validItem.setData(try pngData(width: 4, height: 3), forType: .png))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([timedOutItem, validItem]))

        let result = await convert(with: controller)
        guard case let .convertedBatch(urls, skippedImageCount: 1) = result else {
            return XCTFail("Expected the valid sibling to survive a file URL timeout, got \(result)")
        }
        XCTAssertEqual(urls.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[0].path))

        controller.terminate()
        await controller.waitForTerminationCleanup()
    }

    @MainActor
    func testTimedOutFileURLFallsBackToImageDataOnSameItem() async throws {
        let pasteboard = makePasteboard()
        let directory = try temporaryDirectory()
        let fileURLReader = TimedOutPasteboardFileURLReader()
        let controller = ClipboardImageConversionController(
            pasteboard: pasteboard,
            outputDirectory: directory,
            fileURLReader: fileURLReader,
            onMessage: { _ in }
        )
        defer {
            controller.terminate()
            pasteboard.clearContents()
            try? FileManager.default.removeItem(at: directory)
        }

        let item = NSPasteboardItem()
        XCTAssertTrue(item.setData(Data("file:///timeout.png".utf8), forType: .fileURL))
        XCTAssertTrue(item.setData(try pngData(width: 4, height: 3), forType: .png))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([item]))

        let result = await convert(with: controller)
        guard case let .converted(url) = result else {
            return XCTFail("Expected inline image data to survive a file URL timeout, got \(result)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        controller.terminate()
        await controller.waitForTerminationCleanup()
    }
    @MainActor
    func testMalformedPayloadsConsumeAggregateSourceBudget() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.clearContents() }
        let first = NSPasteboardItem()
        let second = NSPasteboardItem()
        XCTAssertTrue(first.setData(Data("bad001".utf8), forType: .png))
        XCTAssertTrue(second.setData(Data("bad002".utf8), forType: .png))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([first, second]))
        let items = try XCTUnwrap(pasteboard.pasteboardItems)
        let payloadReader = RecordingPasteboardPayloadReader()
        let request = ClipboardImageConversionPasteboardCapture.CaptureRequest(
            pasteboard: pasteboard,
            items: items,
            sourceChangeCount: pasteboard.changeCount,
            fileURLReader: SystemPasteboardFileURLReader(),
            payloadReader: payloadReader,
            requireImageFileContents: false
        )
        let scannedFiles = ClipboardImageConversionFileCapture.ScannedFiles(
            files: [],
            materializedRepresentations: [],
            excludedImageItemIndexes: [],
            skippedItemReasons: [:]
        )

        let result = await ClipboardImageConversionPasteboardCapture.captureItems(
            scannedFiles,
            request: request,
            outputFormat: .webP,
            maximumAggregateSourceBytes: 8
        )

        guard case let .outcomes(outcomes) = result, outcomes.count == 2 else {
            return XCTFail("Expected outcomes for both malformed image items")
        }
        guard case let .skipped(.invalidImage, _, firstByteCount) = outcomes[0] else {
            return XCTFail("Expected the first malformed image to be classified")
        }
        guard case let .skipped(.failed, _, secondByteCount) = outcomes[1] else {
            return XCTFail("Expected the second image read to exceed the remaining budget")
        }
        XCTAssertEqual(firstByteCount, 6)
        XCTAssertEqual(secondByteCount, 6)
        XCTAssertEqual(payloadReader.maximumBytesPassed, [8, 2])
    }

    @MainActor
    func testUnreadableRepresentationRollsBackUsingOriginalPasteboardItem() async {
        let original = NSPasteboardItem()
        XCTAssertTrue(original.setData(Data("file:///timeout.png".utf8), forType: .fileURL))
        XCTAssertTrue(original.setString("original", forType: .string))
        let pasteboard = PasteboardSnapshotFakePasteboard(items: [original])
        let expectedChangeCount = pasteboard.changeCount
        let capture = await PasteboardSnapshot.capture(
            from: pasteboard,
            expectedChangeCount: expectedChangeCount,
            limits: PasteboardSnapshot.Limits(
                maximumBytes: 1_024,
                maximumItems: PasteboardSnapshotPolicy.maximumItems,
                maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem
            ),
            sourceItems: [original],
            materializedRepresentations: [
                .init(itemIndex: 0, type: .fileURL, data: nil)
            ],
            fileURLReader: TimedOutPasteboardFileURLReader(),
            payloadReader: InlinePasteboardPayloadReader(),
            unreadableRepresentationPolicy: .preserveOriginalItemForRollback
        )
        guard case let .captured(snapshot) = capture else {
            return XCTFail("Expected a rollback snapshot with the original item retained")
        }

        pasteboard.writeResults = [false, true]
        let result = await snapshot.replace(
            pasteboard: pasteboard,
            expectedChangeCount: expectedChangeCount,
            with: [makePasteboardSnapshotItem(text: "replacement")],
            maximumBytes: 1_024,
            fileURLReader: TimedOutPasteboardFileURLReader(),
            payloadReader: InlinePasteboardPayloadReader()
        )

        guard case let .failed(restoredChangeCount) = result else {
            return XCTFail("Expected failed installation to restore the original item")
        }
        XCTAssertEqual(restoredChangeCount, pasteboard.changeCount)
        XCTAssertTrue(pasteboard.items.first === original)
        XCTAssertTrue(pasteboard.items.first?.types.contains(.fileURL) == true)
        XCTAssertEqual(pasteboard.items.first?.string(forType: .string), "original")
    }
}
