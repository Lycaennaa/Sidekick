import CoreAudio

@MainActor
final class TemporaryVolumeFeature {
    let menu: TemporaryVolumeMenu

    private let controller: TemporaryVolumeController
    private let isEnabled: () -> Bool
    private var previousIsEnabled: Bool

    init(
        isEnabled: @escaping () -> Bool,
        onStateChange: @escaping () -> Void,
        onFailure: @escaping (TemporaryVolumeError) -> Void,
        onEvent: @escaping (TemporaryVolumeEvent) -> Void
    ) {
        let controller = TemporaryVolumeController()
        self.controller = controller
        self.isEnabled = isEnabled
        previousIsEnabled = isEnabled()
        menu = TemporaryVolumeMenu(
            isEnabled: isEnabled,
            devices: { controller.outputDevices() },
            isActive: { controller.hasActiveTimer(for: $0) },
            isPending: { controller.hasPendingTimer(for: $0) },
            onMute: { deviceID, duration in
                _ = controller.mute(deviceID: deviceID, for: duration)
            },
            onSchedule: { deviceID, startDelay, duration in
                _ = controller.scheduleMute(
                    deviceID: deviceID,
                    startDelay: startDelay,
                    duration: duration
                )
            },
            onRestore: { deviceID in
                controller.restoreNow(deviceID: deviceID)
            }
        )
        controller.onStateChange = onStateChange
        controller.onFailure = onFailure
        controller.onEvent = onEvent
    }

    func applySettings() {
        let enabled = isEnabled()
        let wasEnabled = previousIsEnabled
        previousIsEnabled = enabled
        if wasEnabled && !enabled {
            controller.stop()
        }
        menu.refresh()
    }

    func refresh() {
        menu.refresh()
    }

    func hasActiveTimers() -> Bool {
        controller.hasActiveTimers()
    }

    func restoreAll() {
        guard isEnabled() else { return }
        controller.restoreAll()
    }

    func stop() {
        controller.stop()
    }
}
