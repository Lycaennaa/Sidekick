import AppKit
import XCTest

actor FinderCutPasteScenarioAuthorizationGate {
    private var hasStarted = false
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var authorizationContinuation: CheckedContinuation<FinderCutPasteSelectionReader.AuthorizationStatus, Never>?

    func request() async -> FinderCutPasteSelectionReader.AuthorizationStatus {
        await withCheckedContinuation { continuation in
            authorizationContinuation = continuation
            hasStarted = true
            startedContinuation?.resume()
            startedContinuation = nil
        }
    }

    func waitUntilStarted() async {
        guard !hasStarted else { return }
        await withCheckedContinuation { startedContinuation = $0 }
    }

    func allow() -> Bool {
        guard let authorizationContinuation else { return false }
        self.authorizationContinuation = nil
        authorizationContinuation.resume(returning: .allowed)
        return true
    }
}

@MainActor
final class FinderCutPasteControllerScenario {
    typealias SelectionReader = @MainActor (
        pid_t?,
        inout FinderAccessibilityMessageBudget
    ) -> FinderCutPasteSelectionReader.Result

    let directory: URL
    let fileURLsByName: [String: URL]
    let selectedURLs: Set<URL>
    let pasteboard: NSPasteboard
    let baselineChangeCount: Int
    let finderApplication: NSRunningApplication
    let authorizationGate = FinderCutPasteScenarioAuthorizationGate()
    let postedEvents = FinderCutPastePostedEventRecorder()
    let selectionBox: FinderCutPasteSelectionBox
    let destinationBox: FinderCutPasteDestinationBox
    let focusBox: FinderCutPasteFocusDispositionBox
    let trustBox: FinderCutPasteAccessibilityTrustBox
    let controller: FinderCutPasteShortcutController

    init(
        pasteboardName: String,
        fileNames: [String] = ["selected.txt"],
        selectedFileNames: [String]? = nil,
        destinationURL: URL = URL(fileURLWithPath: "/destination"),
        focusDisposition: FinderCutPasteShortcutPolicy.FocusDisposition = .other,
        isAccessibilityTrusted: Bool = true,
        onCutStarted: @escaping (Int) -> Void = { _ in },
        onCutPasteboardReady: @escaping (Int) -> Void = { _ in },
        onCutCancelled: @escaping (Int) -> Void = { _ in },
        onAccessibilityUnavailable: @escaping () -> Void = {},
        onAutomationUnavailable: @escaping () -> Void = {},
        finderSelectionReader: SelectionReader? = nil
    ) throws {
        _ = NSApplication.shared

        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = repositoryRoot
            .appendingPathComponent("build/test-tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        self.directory = directory

        let fileURLsByName = Dictionary(
            uniqueKeysWithValues: fileNames.map { name in
                (name, directory.appendingPathComponent(name))
            }
        )
        for fileURL in fileURLsByName.values {
            try Data().write(to: fileURL)
        }
        self.fileURLsByName = fileURLsByName

        let selectedNames = selectedFileNames ?? fileNames
        self.selectedURLs = Set(selectedNames.compactMap { fileURLsByName[$0] })
        XCTAssertEqual(self.selectedURLs.count, selectedNames.count)

        let pasteboard = NSPasteboard(name: .init("\(pasteboardName).\(UUID().uuidString)"))
        self.pasteboard = pasteboard
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("baseline", forType: .string))
        self.baselineChangeCount = pasteboard.changeCount

        self.finderApplication = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        )

        let selectionBox = FinderCutPasteSelectionBox(currentSelection: self.selectedURLs)
        let destinationBox = FinderCutPasteDestinationBox(
            currentContext: FinderCutPasteDestinationContext(
                windowURL: destinationURL,
                focusedItemURL: nil
            )
        )
        let focusBox = FinderCutPasteFocusDispositionBox(currentDisposition: focusDisposition)
        let trustBox = FinderCutPasteAccessibilityTrustBox(isTrusted: isAccessibilityTrusted)
        self.selectionBox = selectionBox
        self.destinationBox = destinationBox
        self.focusBox = focusBox
        self.trustBox = trustBox


        let finderApplication = self.finderApplication
        let authorizationGate = self.authorizationGate
        let postedEvents = self.postedEvents
        self.controller = FinderCutPasteShortcutController(
            onCutStarted: onCutStarted,
            onCutPasteboardReady: onCutPasteboardReady,
            onCutCancelled: onCutCancelled,
            onAccessibilityUnavailable: onAccessibilityUnavailable,
            onAutomationUnavailable: onAutomationUnavailable,
            pasteboard: pasteboard,
            frontmostApplication: { finderApplication },
            isAccessibilityTrusted: { trustBox.isTrusted },
            focusDispositionReader: { _, _ in focusBox.currentDisposition },
            finderSelectionReader: finderSelectionReader ?? { _, _ in
                .selected(selectionBox.currentSelection)
            },
            destinationContextReader: { _, _ in destinationBox.readContext() },
            finderAutomationAuthorizationReader: { await authorizationGate.request() },
            pendingPasteEventPoster: { event, processIdentifier in
                postedEvents.record(event, processIdentifier: processIdentifier)
            }
        )
    }

    func fileURL(named name: String) -> URL {
        guard let fileURL = fileURLsByName[name] else {
            preconditionFailure("No scenario file named \(name)")
        }
        return fileURL
    }

    func writeFileURLs(_ fileURLs: [URL]) {
        pasteboard.clearContents()
        let items = fileURLs.map { fileURL in
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
            return item
        }
        XCTAssertTrue(pasteboard.writeObjects(items))
    }

    func cleanup() {
        controller.stop()
        pasteboard.clearContents()
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }
}
