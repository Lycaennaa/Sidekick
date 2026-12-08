import AppKit
import CoreGraphics
@preconcurrency import ApplicationServices

@MainActor
struct CrossAppTextSelection {
    let id: UUID
    let text: String
    let applicationBundleIdentifier: String?
    let placementBounds: CGRect?
    let selectedRange: AccessibilityTextRange?
    let focusedElement: AccessibilityElementReference
    let isEditable: Bool
    var canCut: Bool { isEditable && selectedRange != nil }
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
        excluding excludedBundleIdentifiers: Set<String>
    ) async -> CrossAppTextSelection? {
        guard isAccessibilityTrusted,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bundleIdentifier = application.bundleIdentifier,
              !excludedBundleIdentifiers.contains(bundleIdentifier) else {
            return nil
        }

        let snapshot = await worker.readSelection(
            processIdentifier: application.processIdentifier,
            bundleIdentifier: bundleIdentifier,
            excluding: excludedBundleIdentifiers
        )
        guard isAccessibilityTrusted, let snapshot else { return nil }

        let focusedElementAppKitBounds = snapshot.focusedElementBounds
            .flatMap { Self.appKitBounds(fromAccessibilityPointBounds: $0) }
        let placementScreen = focusedElementAppKitBounds.flatMap { Self.screen(containing: $0) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let convertPixelBounds: (CGRect) -> CGRect? = { bounds in
            guard let placementScreen,
                  let mainScreen = NSScreen.screens.first else {
                return nil
            }
            return Self.appKitBounds(
                fromAccessibilityPixelBounds: bounds,
                screenFrame: placementScreen.frame,
                backingScaleFactor: placementScreen.backingScaleFactor,
                mainScreenFrame: mainScreen.frame,
                mainScreenBackingScaleFactor: mainScreen.backingScaleFactor
            )
        }
        let placementBounds = snapshot.selectedRangeBounds
            .flatMap(convertPixelBounds)
            ?? snapshot.selectedTextBounds.flatMap(convertPixelBounds)
            ?? focusedElementAppKitBounds

        return CrossAppTextSelection(
            id: snapshot.id,
            text: snapshot.text,
            applicationBundleIdentifier: snapshot.applicationBundleIdentifier,
            placementBounds: placementBounds,
            selectedRange: snapshot.selectedRange,
            focusedElement: snapshot.focusedElement,
            isEditable: snapshot.isEditable
        )
    }

    func deleteSelectedText(
        _ selection: CrossAppTextSelection,
        authorization: AccessibilityDeleteAuthorization
    ) async -> Bool {
        guard selection.canCut,
              isAccessibilityTrusted,
              !selection.text.isEmpty,
              let selectedRange = selection.selectedRange else {
            return false
        }
        return await worker.deleteSelectedText(
            in: selection.focusedElement,
            expectedText: selection.text,
            expectedRange: selectedRange,
            authorization: authorization
        )
    }

    static func appKitBounds(
        fromAccessibilityPixelBounds bounds: CGRect,
        screenFrame: CGRect,
        backingScaleFactor: CGFloat,
        mainScreenFrame: CGRect,
        mainScreenBackingScaleFactor: CGFloat
    ) -> CGRect? {
        guard isUsableScreenRect(bounds),
              isUsableScreenRect(screenFrame),
              isUsableScreenRect(mainScreenFrame),
              backingScaleFactor.isFinite,
              backingScaleFactor > 0,
              mainScreenBackingScaleFactor.isFinite,
              mainScreenBackingScaleFactor > 0 else {
            return nil
        }

        // Translate global AX pixels to the target display before converting them to AppKit points.
        let accessibilityScreenOrigin = CGPoint(
            x: (screenFrame.minX - mainScreenFrame.minX) * mainScreenBackingScaleFactor,
            y: (mainScreenFrame.maxY - screenFrame.maxY) * mainScreenBackingScaleFactor
        )
        let localPixelBounds = CGRect(
            x: bounds.minX - accessibilityScreenOrigin.x,
            y: bounds.minY - accessibilityScreenOrigin.y,
            width: bounds.width,
            height: bounds.height
        )
        let convertedBounds = CGRect(
            x: screenFrame.minX + localPixelBounds.minX / backingScaleFactor,
            y: screenFrame.maxY - localPixelBounds.maxY / backingScaleFactor,
            width: localPixelBounds.width / backingScaleFactor,
            height: localPixelBounds.height / backingScaleFactor
        )
        return isUsableScreenRect(convertedBounds) ? convertedBounds : nil
    }

    private static func appKitBounds(fromAccessibilityPointBounds bounds: CGRect) -> CGRect? {
        guard let mainScreenFrame = NSScreen.screens.first?.frame,
              isUsableScreenRect(bounds) else {
            return nil
        }
        let convertedBounds = CGRect(
            x: mainScreenFrame.minX + bounds.minX,
            y: mainScreenFrame.maxY - bounds.maxY,
            width: bounds.width,
            height: bounds.height
        )
        return isUsableScreenRect(convertedBounds) ? convertedBounds : nil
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

    private static func screen(containing bounds: CGRect) -> NSScreen? {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(bounds) })
    }

    private static func isUsableScreenRect(_ rect: CGRect) -> Bool {
        !rect.isNull
            && !rect.isInfinite
            && !rect.isEmpty
            && rect.minX.isFinite
            && rect.minY.isFinite
            && rect.width.isFinite
            && rect.height.isFinite
    }
}