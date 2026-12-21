import AppKit

@MainActor
final class AppLauncherAndroidEmulatorMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu()

    private let emulators: () -> [AppLauncherAndroidEmulator]
    private let onActivate: (AppLauncherAndroidEmulator) -> Void

    init(
        emulators: @escaping () -> [AppLauncherAndroidEmulator],
        onActivate: @escaping (AppLauncherAndroidEmulator) -> Void
    ) {
        self.emulators = emulators
        self.onActivate = onActivate
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menu.removeAllItems()

        let currentEmulators = emulators()
        guard !currentEmulators.isEmpty else {
            let item = NSMenuItem(title: "No AVDs Found", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }

        for emulator in currentEmulators {
            let item = NSMenuItem(
                title: "\(emulator.name) — \(emulator.status.displayName)",
                action: #selector(activateEmulator(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = emulator
            menu.addItem(item)
        }
    }

    @objc private func activateEmulator(_ sender: NSMenuItem) {
        guard let emulator = sender.representedObject as? AppLauncherAndroidEmulator else { return }
        onActivate(emulator)
    }
}
