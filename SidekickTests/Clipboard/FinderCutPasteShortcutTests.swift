import AppKit
import XCTest

@MainActor
final class FinderCutPasteShortcutPolicyTests: XCTestCase {
    func testCutThenPasteRecognizesMultipleFileURLsOnRealPasteboard() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURLs = [
            directory.appendingPathComponent("first.txt"),
            directory.appendingPathComponent("second.txt")
        ]
        for fileURL in fileURLs {
            try Data().write(to: fileURL)
        }

        let pasteboard = NSPasteboard(name: .init("FinderCutPastePolicyTests.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }

        XCTAssertTrue(pasteboard.setString("baseline", forType: .string))
        var policy = FinderCutPasteShortcutPolicy()
        let baselineChangeCount = pasteboard.changeCount
        XCTAssertEqual(
            policy.handleShortcut(
                key: .cut,
                commandOnly: true,
                focus: .other,
                pasteboardChangeCount: baselineChangeCount,
                pasteboardContainsOnlyFileURLs: false,
                now: 1
            ),
            .copy(
                cancelledBaselineChangeCount: nil,
                baselineChangeCount: baselineChangeCount
            )
        )

        pasteboard.clearContents()
        let items = fileURLs.map { fileURL in
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
            return item
        }
        XCTAssertTrue(pasteboard.writeObjects(items))

        let copiedChangeCount = pasteboard.changeCount
        XCTAssertNotEqual(copiedChangeCount, baselineChangeCount)
        let containsOnlyFileURLs = pasteboard.pasteboardItems?.allSatisfy {
            $0.types.contains(.fileURL)
        } ?? false
        XCTAssertTrue(containsOnlyFileURLs)
        XCTAssertEqual(
            policy.observePasteboard(
                changeCount: copiedChangeCount,
                finderIsActive: true,
                containsOnlyFileURLs: true,
                matchesFinderSelection: true,
                now: 1.01
            ),
            .becameReady(changeCount: copiedChangeCount)
        )
        XCTAssertEqual(
            policy.handleShortcut(
                key: .paste,
                commandOnly: true,
                focus: .other,
                pasteboardChangeCount: pasteboard.changeCount,
                pasteboardContainsOnlyFileURLs: containsOnlyFileURLs,
                now: 1.02
            ),
            .move
        )
    }

    func testDifferentFileClipboardDoesNotArmFinderMove() throws {
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteMismatch.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }
        XCTAssertTrue(pasteboard.setString("baseline", forType: .string))
        var policy = FinderCutPasteShortcutPolicy()
        let baselineChangeCount = pasteboard.changeCount
        _ = policy.handleShortcut(
            key: .cut,
            commandOnly: true,
            focus: .other,
            pasteboardChangeCount: baselineChangeCount,
            pasteboardContainsOnlyFileURLs: false,
            now: 1
        )

        pasteboard.clearContents()
        let unrelatedURL = URL(fileURLWithPath: #filePath).appendingPathComponent("unrelated.txt")
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(unrelatedURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        let changedCount = pasteboard.changeCount
        XCTAssertEqual(
            policy.observePasteboard(
                changeCount: changedCount,
                finderIsActive: true,
                containsOnlyFileURLs: true,
                matchesFinderSelection: false,
                now: 1.01
            ),
            .cancelledWaiting(baselineChangeCount: baselineChangeCount)
        )
        XCTAssertEqual(
            policy.handleShortcut(
                key: .paste,
                commandOnly: true,
                focus: .other,
                pasteboardChangeCount: changedCount,
                pasteboardContainsOnlyFileURLs: true,
                now: 1.02
            ),
            .passThrough(cancelledBaselineChangeCount: nil)
        )
    }

    func testCutInFinderTextEntryPassesThroughWithoutArmingMove() {
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteTextFocus.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }

        var policy = FinderCutPasteShortcutPolicy()
        XCTAssertEqual(
            policy.handleShortcut(
                key: .cut,
                commandOnly: true,
                focus: .textEntry,
                pasteboardChangeCount: pasteboard.changeCount,
                pasteboardContainsOnlyFileURLs: false,
                now: 1
            ),
            .passThrough(cancelledBaselineChangeCount: nil)
        )
        XCTAssertFalse(policy.hasPendingCut)
    }

    func testPendingCutExpiresWhenNativeCopyDoesNotChangePasteboard() {
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteExpiry.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }

        var policy = FinderCutPasteShortcutPolicy()
        let baselineChangeCount = pasteboard.changeCount
        _ = policy.handleShortcut(
            key: .cut,
            commandOnly: true,
            focus: .other,
            pasteboardChangeCount: baselineChangeCount,
            pasteboardContainsOnlyFileURLs: false,
            now: 1
        )

        XCTAssertEqual(
            policy.observePasteboard(
                changeCount: baselineChangeCount,
                finderIsActive: true,
                containsOnlyFileURLs: nil,
                matchesFinderSelection: nil,
                now: 3
            ),
            .cancelledWaiting(baselineChangeCount: baselineChangeCount)
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = repositoryRoot
            .appendingPathComponent("build/test-tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

@MainActor
final class FinderCutPasteToastTests: XCTestCase {
    func testLateCutRecognitionUpdatesVisibleFileToast() async throws {
        let suiteName = "FinderCutPasteToastTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteToastTests.\(UUID().uuidString)"))
        let directory = try makeTemporaryDirectory()
        let fileURL = directory.appendingPathComponent("Report.txt")
        try Data().write(to: fileURL)

        let toastPresented = expectation(description: "File copy toast presented")
        let toastUpdated = expectation(description: "Visible file toast updated as a cut")
        var visibleToast: ToastModel?
        let controller = ClipboardToastController(
            settings: AppSettings(defaults: defaults),
            pasteboard: pasteboard,
            sourceApplication: {
                ClipboardSourceApplication(name: "Finder", bundleIdentifier: "com.apple.finder")
            },
            workspaceNotificationCenter: NotificationCenter(),
            onToastChange: { model in
                guard model?.presentationStyle == .files else { return }
                visibleToast = model
                toastPresented.fulfill()
            },
            onToastUpdate: { model in
                visibleToast = model
                if model.summary == "Cut Report.txt" {
                    toastUpdated.fulfill()
                }
            }
        )
        defer {
            controller.terminate()
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("baseline", forType: .string))
        let baselineChangeCount = pasteboard.changeCount
        controller.start()

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        let cutChangeCount = pasteboard.changeCount
        XCTAssertNotEqual(cutChangeCount, baselineChangeCount)

        controller.poll()
        controller.poll()
        await fulfillment(of: [toastPresented], timeout: 5)
        XCTAssertEqual(visibleToast?.summary, "Copied Report.txt")

        controller.markClipboardChangeAsCut(cutChangeCount)
        await fulfillment(of: [toastUpdated], timeout: 2)
        XCTAssertEqual(visibleToast?.summary, "Cut Report.txt")
    }

    private func makeTemporaryDirectory() throws -> URL {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = repositoryRoot
            .appendingPathComponent("build/test-tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
