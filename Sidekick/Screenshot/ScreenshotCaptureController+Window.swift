import AppKit
import CoreGraphics

extension ScreenshotCaptureController {
    func captureSelectedWindow(_ request: RequestState, mode: ScreenshotCaptureMode) async {
        guard hasWindowCaptureAccess() else {
            activeRequestID = nil
            onFailure(.capture)
            return
        }
        let selection = WindowScreenshotSelection.Session(defaultMode: mode)
        defer { selection.close() }
        do {
            for attempt in 1...Self.windowInventoryAttemptLimit {
                let inventory = try await windowInventory()
                guard isWindowCaptureRequestActive(request) else { return }
                guard !selection.isCancelled else {
                    cancelWindowCaptureRequest(request)
                    return
                }
                guard !inventory.windows.isEmpty else {
                    guard attempt == Self.windowInventoryAttemptLimit else { continue }
                    selection.close()
                    activeRequestID = nil
                    onFailure(.noCapturableWindow)
                    return
                }
                selection.update(windows: inventory.windows)
                guard let choice = await selection.waitForSelection() else {
                    cancelWindowCaptureRequest(request)
                    return
                }
                guard isWindowCaptureRequestActive(request) else { return }
                selection.close()
                let windowTitle = inventory.windows.first(where: { $0.id == choice.windowID })?.title ?? ""
                let image = try await WindowScreenshotCapture.capture(
                    windowID: choice.windowID,
                    from: inventory,
                    showsCursor: request.showsCursor
                )
                guard isWindowCaptureRequestActive(request) else { return }
                request.windowTitle = windowTitle
                await copyWindowImage(image, mode: choice.mode, request: request)
                return
            }
        } catch {
            handleWindowCaptureFailure(selection: selection, request: request)
        }
    }
}

private extension ScreenshotCaptureController {
    func handleWindowCaptureFailure(
        selection: WindowScreenshotSelection.Session,
        request: RequestState
    ) {
        if selection.isCancelled {
            cancelWindowCaptureRequest(request)
        } else {
            failWindowCapture(request)
        }
    }
}

private extension ScreenshotCaptureController {
    func isWindowCaptureRequestActive(_ request: RequestState) -> Bool {
        guard activeRequestID == request.id else { return false }
        guard isRequestCurrent(request), !Task.isCancelled else {
            activeRequestID = nil
            return false
        }
        return true
    }

    func cancelWindowCaptureRequest(_ request: RequestState) {
        if activeRequestID == request.id { activeRequestID = nil }
    }

    func failWindowCapture(_ request: RequestState) {
        guard activeRequestID == request.id else { return }
        guard isRequestCurrent(request), !Task.isCancelled else {
            activeRequestID = nil
            return
        }
        activeRequestID = nil
        onFailure(.capture)
    }
}
