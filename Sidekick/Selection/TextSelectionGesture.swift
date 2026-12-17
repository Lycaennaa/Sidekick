import AppKit
import CoreGraphics

nonisolated struct TextSelectionGesture: Equatable, Sendable {
    private static let singleLineVerticalTolerance: CGFloat = 26
    private static let defaultAnchorSize: CGFloat = 20

    let startPoint: CGPoint
    let endPoint: CGPoint
    let clickCount: Int
    let didDrag: Bool
    let isShiftExtended: Bool

    var isLikelyTextSelectionGesture: Bool {
        didDrag || clickCount >= 2 || isShiftExtended
    }

    var isSingleLineDrag: Bool {
        didDrag && abs(startPoint.y - endPoint.y) <= Self.singleLineVerticalTolerance
    }

    var anchorRect: CGRect {
        if didDrag {
            let minX = min(startPoint.x, endPoint.x)
            let maxX = max(startPoint.x, endPoint.x)
            let halfAnchor = Self.defaultAnchorSize / 2
            if isSingleLineDrag {
                let midY = (startPoint.y + endPoint.y) / 2
                return CGRect(
                    x: minX,
                    y: midY - halfAnchor,
                    width: max(maxX - minX, Self.defaultAnchorSize),
                    height: Self.defaultAnchorSize
                )
            }
            let minY = min(startPoint.y, endPoint.y) - halfAnchor
            let maxY = max(startPoint.y, endPoint.y) + halfAnchor
            return CGRect(
                x: minX,
                y: minY,
                width: max(maxX - minX, Self.defaultAnchorSize),
                height: max(maxY - minY, Self.defaultAnchorSize)
            )
        }
        return CGRect(
            x: endPoint.x - Self.defaultAnchorSize / 2,
            y: endPoint.y - Self.defaultAnchorSize / 2,
            width: Self.defaultAnchorSize,
            height: Self.defaultAnchorSize
        )
    }

    var samplePoints: [CGPoint] {
        guard didDrag else { return [endPoint] }
        let midpoint = CGPoint(
            x: (startPoint.x + endPoint.x) / 2,
            y: (startPoint.y + endPoint.y) / 2
        )
        return [startPoint, endPoint, midpoint]
    }

    func quartzSamplePoints(primaryScreenFrame: CGRect) -> [CGPoint] {
        samplePoints.map { point in
            CGPoint(
                x: point.x - primaryScreenFrame.minX,
                y: primaryScreenFrame.maxY - point.y
            )
        }
    }
}

nonisolated struct TextSelectionGestureTracker {
    static let dragDistanceThreshold: CGFloat = 4

    private struct ActivePress {
        let startPoint: CGPoint
        let clickCount: Int
        let ignoredModifiers: Bool
        var maxDragDistance: CGFloat = 0
    }

    private var activePress: ActivePress?

    mutating func mouseDown(
        at point: CGPoint,
        clickCount: Int,
        modifiers: NSEvent.ModifierFlags
    ) {
        activePress = ActivePress(
            startPoint: point,
            clickCount: clickCount,
            ignoredModifiers: Self.hasDisqualifyingModifiers(modifiers)
        )
    }

    mutating func mouseDragged(to point: CGPoint) {
        guard var press = activePress else { return }
        let distance = hypot(point.x - press.startPoint.x, point.y - press.startPoint.y)
        press.maxDragDistance = max(press.maxDragDistance, distance)
        activePress = press
    }

    mutating func mouseUp(
        at point: CGPoint,
        clickCount: Int,
        modifiers: NSEvent.ModifierFlags
    ) -> TextSelectionGesture? {
        let press = activePress
        activePress = nil

        if press?.ignoredModifiers == true || Self.hasDisqualifyingModifiers(modifiers) {
            return nil
        }

        let startPoint = press?.startPoint ?? point
        let releaseDistance = hypot(point.x - startPoint.x, point.y - startPoint.y)
        let maxDistance = max(press?.maxDragDistance ?? 0, releaseDistance)
        let didDrag = press != nil && maxDistance >= Self.dragDistanceThreshold
        let resolvedClickCount = max(clickCount, press?.clickCount ?? 1)
        let isShiftExtended = modifiers.contains(.shift)

        let gesture = TextSelectionGesture(
            startPoint: startPoint,
            endPoint: point,
            clickCount: resolvedClickCount,
            didDrag: didDrag,
            isShiftExtended: isShiftExtended
        )
        return gesture.isLikelyTextSelectionGesture ? gesture : nil
    }

    mutating func reset() {
        activePress = nil
    }

    private static func hasDisqualifyingModifiers(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.contains(.command) || modifiers.contains(.control)
    }
}

nonisolated enum TextSelectionCaretPlacement: Equatable, Sendable {
    case below
    case above
    case none
}

nonisolated struct TextSelectionPopupLayoutSpec: Equatable, Sendable {
    let panelSize: CGSize
    let bodyCornerRadius: CGFloat
    let caretHalfWidth: CGFloat
    let selectionGap: CGFloat
    var screenEdgeInset: CGFloat = 6
}

nonisolated struct TextSelectionPopupPlacement: Equatable, Sendable {
    let origin: CGPoint
    let caretPlacement: TextSelectionCaretPlacement
    let caretOffsetX: CGFloat
}

nonisolated enum TextSelectionPlacementResolver {
    private static let horizontalProximityTolerance: CGFloat = 140
    private static let verticalProximityTolerance: CGFloat = 96
    private static let singleLineHorizontalSnapTolerance: CGFloat = 48
    private static let singleLineMaximumHeight: CGFloat = 64
    private static let multiLineVerticalDriftTolerance: CGFloat = 80
    private static let doubleClickMaximumWidth: CGFloat = 450

    static func appKitBounds(
        fromAccessibilityPointBounds bounds: CGRect,
        primaryScreenFrame: CGRect
    ) -> CGRect? {
        guard isUsableRect(bounds), isUsableRect(primaryScreenFrame) else { return nil }
        let converted = CGRect(
            x: primaryScreenFrame.minX + bounds.minX,
            y: primaryScreenFrame.maxY - bounds.maxY,
            width: bounds.width,
            height: bounds.height
        )
        return isUsableRect(converted) ? converted : nil
    }

    static func resolveAnchorBounds(
        accessibilityBounds: CGRect?,
        gesture: TextSelectionGesture?,
        screenFrames: [CGRect]
    ) -> CGRect? {
        guard let visibleBounds = visibleAccessibilityBounds(
            accessibilityBounds,
            screenFrames: screenFrames
        ) else {
            return gesture?.anchorRect
        }
        guard let gesture else { return visibleBounds }

        let gestureBounds = gesture.anchorRect
        let proximityFrame = visibleBounds.insetBy(
            dx: -horizontalProximityTolerance,
            dy: -verticalProximityTolerance
        )
        guard proximityFrame.intersects(gestureBounds) else {
            return gestureBounds
        }

        if gesture.isSingleLineDrag {
            return resolveSingleLineDragBounds(visibleBounds, gesture: gesture, gestureBounds: gestureBounds)
        }
        if gesture.didDrag {
            let topAligned = visibleBounds.maxY <= gestureBounds.maxY + multiLineVerticalDriftTolerance
            let bottomAligned = visibleBounds.minY >= gestureBounds.minY - multiLineVerticalDriftTolerance
            return (topAligned && bottomAligned) ? visibleBounds : gestureBounds
        }
        if gesture.clickCount == 2,
           !gesture.isShiftExtended,
           visibleBounds.width > doubleClickMaximumWidth || visibleBounds.height > singleLineMaximumHeight {
            return gestureBounds
        }
        return visibleBounds
    }

    private static func visibleAccessibilityBounds(
        _ accessibilityBounds: CGRect?,
        screenFrames: [CGRect]
    ) -> CGRect? {
        guard let accessibilityBounds, isUsableRect(accessibilityBounds) else { return nil }
        guard !screenFrames.isEmpty else { return accessibilityBounds }
        guard let intersectingScreen = screenFrames.first(where: { $0.intersects(accessibilityBounds) }) else {
            return nil
        }
        let clamped = accessibilityBounds.intersection(intersectingScreen)
        return isUsableRect(clamped) ? clamped : nil
    }

    private static func resolveSingleLineDragBounds(
        _ accessibilityBounds: CGRect,
        gesture: TextSelectionGesture,
        gestureBounds: CGRect
    ) -> CGRect {
        let verticallyAligned = accessibilityBounds.height <= singleLineMaximumHeight
            && gestureBounds.midY >= accessibilityBounds.minY - 24
            && gestureBounds.midY <= accessibilityBounds.maxY + 24
        guard verticallyAligned else {
            return gestureBounds
        }

        let snap = singleLineHorizontalSnapTolerance
        let coversStart = gesture.startPoint.x >= accessibilityBounds.minX - snap
            && gesture.startPoint.x <= accessibilityBounds.maxX + snap
        let coversEnd = gesture.endPoint.x >= accessibilityBounds.minX - snap
            && gesture.endPoint.x <= accessibilityBounds.maxX + snap
        let dragWidth = abs(gesture.endPoint.x - gesture.startPoint.x)
        let widthIsPlausible = accessibilityBounds.width <= max(dragWidth + 140, dragWidth * 1.6)
        guard coversStart, coversEnd, widthIsPlausible else {
            return CGRect(
                x: gestureBounds.minX,
                y: accessibilityBounds.minY,
                width: gestureBounds.width,
                height: accessibilityBounds.height
            )
        }
        return accessibilityBounds
    }

    static func popupPlacement(
        for selectionBounds: CGRect?,
        layout: TextSelectionPopupLayoutSpec,
        visibleFrame: CGRect
    ) -> TextSelectionPopupPlacement {
        guard let selectionBounds else {
            return fallbackPlacement(layout: layout, visibleFrame: visibleFrame)
        }

        let panelSize = layout.panelSize
        let edgeInset = layout.screenEdgeInset
        let minOriginX = visibleFrame.minX + edgeInset
        let maxOriginX = visibleFrame.maxX - panelSize.width - edgeInset
        let clampedOriginX: CGFloat
        if minOriginX <= maxOriginX {
            clampedOriginX = min(max(selectionBounds.midX - panelSize.width / 2, minOriginX), maxOriginX)
        } else {
            clampedOriginX = visibleFrame.minX
        }

        let (originY, caretPlacement) = verticalPlacement(
            for: selectionBounds,
            layout: layout,
            visibleFrame: visibleFrame
        )

        let caretMargin = layout.bodyCornerRadius + layout.caretHalfWidth + 4
        let idealCaretX = selectionBounds.midX - clampedOriginX
        let caretOffsetX: CGFloat
        if panelSize.width > caretMargin * 2 {
            caretOffsetX = min(max(idealCaretX, caretMargin), panelSize.width - caretMargin)
        } else {
            caretOffsetX = panelSize.width / 2
        }

        return TextSelectionPopupPlacement(
            origin: CGPoint(x: clampedOriginX, y: originY),
            caretPlacement: caretPlacement,
            caretOffsetX: caretOffsetX
        )
    }

    private static func verticalPlacement(
        for selectionBounds: CGRect,
        layout: TextSelectionPopupLayoutSpec,
        visibleFrame: CGRect
    ) -> (CGFloat, TextSelectionCaretPlacement) {
        let panelHeight = layout.panelSize.height
        let edgeInset = layout.screenEdgeInset
        let aboveY = selectionBounds.maxY + layout.selectionGap
        let belowY = selectionBounds.minY - panelHeight - layout.selectionGap

        if aboveY + panelHeight <= visibleFrame.maxY - edgeInset {
            return (max(aboveY, visibleFrame.minY + edgeInset), .below)
        }
        if belowY >= visibleFrame.minY + edgeInset {
            return (min(belowY, visibleFrame.maxY - panelHeight - edgeInset), .above)
        }
        let spaceAbove = visibleFrame.maxY - selectionBounds.maxY
        let spaceBelow = selectionBounds.minY - visibleFrame.minY
        if spaceAbove >= spaceBelow {
            return (min(max(aboveY, visibleFrame.minY), visibleFrame.maxY - panelHeight), .below)
        }
        return (min(max(belowY, visibleFrame.minY), visibleFrame.maxY - panelHeight), .above)
    }

    private static func fallbackPlacement(
        layout: TextSelectionPopupLayoutSpec,
        visibleFrame: CGRect
    ) -> TextSelectionPopupPlacement {
        let panelSize = layout.panelSize
        let originX = min(
            max(visibleFrame.midX - panelSize.width / 2, visibleFrame.minX),
            visibleFrame.maxX - panelSize.width
        )
        let originY = min(
            max(visibleFrame.maxY - panelSize.height - layout.selectionGap, visibleFrame.minY),
            visibleFrame.maxY - panelSize.height
        )
        return TextSelectionPopupPlacement(
            origin: CGPoint(x: originX, y: originY),
            caretPlacement: .none,
            caretOffsetX: panelSize.width / 2
        )
    }

    static func isUsableRect(_ rect: CGRect) -> Bool {
        !rect.isNull
            && !rect.isInfinite
            && !rect.isEmpty
            && rect.minX.isFinite
            && rect.minY.isFinite
            && rect.width.isFinite
            && rect.height.isFinite
    }
}
