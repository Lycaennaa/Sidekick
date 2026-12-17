import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics

@MainActor
struct CrossAppTextSelection {
    let id: UUID
    let text: String
    let applicationBundleIdentifier: String?
    let placementBounds: CGRect?
    let selectedRange: AccessibilityTextRange?
    let focusedElement: AccessibilityElementReference?
    let isEditable: Bool
    let accessibilitySelectedTextBounds: CGRect?

    init(
        id: UUID,
        text: String,
        applicationBundleIdentifier: String?,
        placementBounds: CGRect?,
        selectedRange: AccessibilityTextRange?,
        focusedElement: AccessibilityElementReference?,
        isEditable: Bool,
        accessibilitySelectedTextBounds: CGRect? = nil
    ) {
        self.id = id
        self.text = text
        self.applicationBundleIdentifier = applicationBundleIdentifier
        self.placementBounds = placementBounds
        self.selectedRange = selectedRange
        self.focusedElement = focusedElement
        self.isEditable = isEditable
        self.accessibilitySelectedTextBounds = accessibilitySelectedTextBounds
    }

    var canCut: Bool {
        isEditable && selectedRange != nil && focusedElement != nil
    }
}

nonisolated struct TextSelectionPlacementProbe: Equatable, Sendable {
    let text: String
    let range: AccessibilityTextRange
}

@MainActor
final class CrossAppTextSelectionReader {
    private let worker: AccessibilitySelectionWorker
    private let accessibilityTrustCheck: @MainActor () -> Bool

    var isAccessibilityTrusted: Bool {
        accessibilityTrustCheck()
    }

    init(
        worker: AccessibilitySelectionWorker = AccessibilitySelectionWorker(),
        accessibilityTrustCheck: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() }
    ) {
        self.worker = worker
        self.accessibilityTrustCheck = accessibilityTrustCheck
    }

    @discardableResult
    static func requestAccessibilityPermissionPrompt() -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func readSelection(
        from application: NSRunningApplication,
        excluding excludedBundleIdentifiers: Set<String>,
        gesture: TextSelectionGesture? = nil,
        isStillValid: (@MainActor () -> Bool)? = nil
    ) async -> CrossAppTextSelection? {
        guard let request = selectionRequest(
            from: application,
            excluding: excludedBundleIdentifiers,
            gesture: gesture
        ) else {
            return nil
        }

        let outcome = await worker.readSelection(query: request.query)
        guard !Task.isCancelled,
              isAccessibilityTrusted,
              isStillValid?() ?? true else {
            return nil
        }

        switch outcome {
        case let .selection(snapshot):
            return makeAccessibilitySelection(
                from: snapshot,
                primaryScreenFrame: request.primaryScreenFrame,
                gesture: gesture
            )
        case .secureField, .ignoredControl, .none:
            return nil
        }
    }

    func matchesCurrentSelection(
        _ capture: CrossAppTextSelection,
        from application: NSRunningApplication,
        excluding excludedBundleIdentifiers: Set<String>,
        gesture: TextSelectionGesture? = nil,
        isStillValid: (@MainActor () -> Bool)? = nil
    ) async -> Bool {
        guard isStillValid?() ?? true,
              capture.applicationBundleIdentifier == application.bundleIdentifier,
              let expectedFocusedElement = capture.focusedElement,
              let request = selectionRequest(
                from: application,
                excluding: excludedBundleIdentifiers,
                gesture: gesture
              ) else {
            return false
        }

        // Re-read after analysis so both the selection and its placement are still current.
        let snapshot = await worker.selectionMatches(
            query: request.query,
            expectedText: capture.text,
            expectedRange: capture.selectedRange,
            expectedFocusedElement: expectedFocusedElement,
            expectedIsEditable: capture.isEditable
        )
        guard !Task.isCancelled,
              isAccessibilityTrusted,
              isStillValid?() ?? true,
              let snapshot,
              snapshot.applicationBundleIdentifier == capture.applicationBundleIdentifier,
              let refreshedCapture = makeAccessibilitySelection(
                from: snapshot,
                primaryScreenFrame: request.primaryScreenFrame,
                gesture: gesture
              ) else {
            return false
        }
        return snapshot.selectedTextBounds == capture.accessibilitySelectedTextBounds
            && refreshedCapture.placementBounds == capture.placementBounds
    }

    private func selectionRequest(
        from application: NSRunningApplication,
        excluding excludedBundleIdentifiers: Set<String>,
        gesture: TextSelectionGesture?
    ) -> (query: AccessibilitySelectionQuery, primaryScreenFrame: CGRect?)? {
        guard !Task.isCancelled,
              isAccessibilityTrusted,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return nil
        }
        let bundleIdentifier = application.bundleIdentifier
        if let bundleIdentifier, excludedBundleIdentifiers.contains(bundleIdentifier) {
            return nil
        }

        let primaryScreenFrame = NSScreen.screens.first?.frame
        let quartzSamplePoints = primaryScreenFrame.flatMap { frame in
            gesture?.quartzSamplePoints(primaryScreenFrame: frame)
        } ?? []
        let query = AccessibilitySelectionQuery(
            processIdentifier: application.processIdentifier,
            bundleIdentifier: bundleIdentifier,
            excludedBundleIdentifiers: excludedBundleIdentifiers,
            quartzSamplePoints: quartzSamplePoints
        )
        return (query, primaryScreenFrame)
    }

    func deleteSelectedText(
        _ selection: CrossAppTextSelection,
        authorization: AccessibilityDeleteAuthorization
    ) async -> Bool {
        guard selection.canCut,
              isAccessibilityTrusted,
              !selection.text.isEmpty,
              let selectedRange = selection.selectedRange,
              let focusedElement = selection.focusedElement else {
            return false
        }
        return await worker.deleteSelectedText(
            in: focusedElement,
            expectedText: selection.text,
            expectedRange: selectedRange,
            authorization: authorization
        )
    }

    private func makeAccessibilitySelection(
        from snapshot: AccessibilitySelectionSnapshot,
        primaryScreenFrame: CGRect?,
        gesture: TextSelectionGesture?
    ) -> CrossAppTextSelection? {
        guard isAccessibilityTrusted else { return nil }
        let accessibilityBounds = primaryScreenFrame.flatMap { primaryFrame in
            snapshot.selectedTextBounds.flatMap {
                TextSelectionPlacementResolver.appKitBounds(
                    fromAccessibilityPointBounds: $0,
                    primaryScreenFrame: primaryFrame
                )
            }
        }
        let placementBounds = TextSelectionPlacementResolver.resolveAnchorBounds(
            accessibilityBounds: accessibilityBounds,
            gesture: gesture,
            screenFrames: NSScreen.screens.map(\.frame)
        )
        return CrossAppTextSelection(
            id: snapshot.id,
            text: snapshot.text,
            applicationBundleIdentifier: snapshot.applicationBundleIdentifier,
            placementBounds: placementBounds,
            selectedRange: snapshot.selectedRange,
            focusedElement: snapshot.focusedElement,
            isEditable: snapshot.isEditable,
            accessibilitySelectedTextBounds: snapshot.selectedTextBounds
        )
    }

    nonisolated static func placementProbe(in selectedText: String) -> String? {
        placementProbeRange(in: selectedText)?.text
    }

    nonisolated static func placementProbeRange(in selectedText: String) -> TextSelectionPlacementProbe? {
        let characterCount = selectedText.count
        guard characterCount > 0 else { return nil }
        let probeLength = min(characterCount, 24)
        let characterOffset = (characterCount - probeLength) / 2
        let startIndex = selectedText.index(selectedText.startIndex, offsetBy: characterOffset)
        let endIndex = selectedText.index(startIndex, offsetBy: probeLength)
        let probe = selectedText[startIndex..<endIndex]
        return TextSelectionPlacementProbe(
            text: String(probe),
            range: AccessibilityTextRange(
                location: selectedText[..<startIndex].utf16.count,
                length: probe.utf16.count
            )
        )
    }

    nonisolated static func selectedTextProbeRange(
        in value: String,
        for selectedText: String,
        selectedRange: AccessibilityTextRange
    ) -> CFRange? {
        guard let probe = placementProbeRange(in: selectedText),
              selectedRange.location >= 0,
              selectedRange.length > 0,
              selectedRange.length == selectedText.utf16.count,
              probe.range.location >= 0,
              probe.range.length > 0,
              probe.range.location <= selectedRange.length,
              probe.range.length <= selectedRange.length - probe.range.location else {
            return nil
        }

        let value = value as NSString
        guard selectedRange.location <= value.length,
              selectedRange.length <= value.length - selectedRange.location else {
            return nil
        }
        let capturedRange = NSRange(location: selectedRange.location, length: selectedRange.length)
        guard value.substring(with: capturedRange) == selectedText else { return nil }
        return CFRange(
            location: selectedRange.location + probe.range.location,
            length: probe.range.length
        )
    }
}
