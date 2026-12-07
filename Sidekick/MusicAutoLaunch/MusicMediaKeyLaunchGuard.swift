import AppKit
import Darwin
import MediaPlayer

@MainActor
final class MusicMediaKeyLaunchGuard {
    private typealias SetCanBeNowPlayingApplication = @convention(c) (UInt8) -> Void

    private struct CommandTarget {
        let command: MPRemoteCommand
        let target: Any
        let wasEnabled: Bool
    }

    private let commandCenter: MPRemoteCommandCenter
    private let setEligibility: @MainActor (Bool) -> Bool
    private var commandTargets: [CommandTarget] = []
    private var isActive = false

    init(
        commandCenter: MPRemoteCommandCenter = .shared(),
        setEligibility: (@MainActor (Bool) -> Bool)? = nil
    ) {
        self.commandCenter = commandCenter
        self.setEligibility = setEligibility ?? Self.setMediaRemoteEligibility
    }

    @discardableResult
    func start() -> Bool {
        guard !isActive else { return true }

        registerCommandHandlers()
        guard setEligibility(true) else {
            unregisterCommandHandlers()
            return false
        }

        isActive = true
        return true
    }

    func stop() {
        guard isActive else { return }

        _ = setEligibility(false)
        unregisterCommandHandlers()
        isActive = false
    }

    nonisolated static func consumeRemoteCommand() -> MPRemoteCommandHandlerStatus {
        .success
    }

    private func registerCommandHandlers() {
        let commands = [
            commandCenter.playCommand,
            commandCenter.pauseCommand,
            commandCenter.togglePlayPauseCommand,
            commandCenter.stopCommand,
            commandCenter.nextTrackCommand,
            commandCenter.previousTrackCommand,
            commandCenter.skipForwardCommand,
            commandCenter.skipBackwardCommand
        ]

        commandTargets = commands.map { command in
            let wasEnabled = command.isEnabled
            let target = command.addTarget { _ in
                Self.consumeRemoteCommand()
            }
            command.isEnabled = true
            return CommandTarget(command: command, target: target, wasEnabled: wasEnabled)
        }
    }

    private func unregisterCommandHandlers() {
        for registration in commandTargets {
            registration.command.removeTarget(registration.target)
            registration.command.isEnabled = registration.wasEnabled
        }
        commandTargets.removeAll()
    }

    private static func setMediaRemoteEligibility(_ eligible: Bool) -> Bool {
        let frameworkPath = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let framework = dlopen(frameworkPath, RTLD_NOW | RTLD_LOCAL) else {
            return false
        }
        defer { dlclose(framework) }

        guard let symbol = dlsym(framework, "MRMediaRemoteSetCanBeNowPlayingApplication") else {
            return false
        }

        let function = unsafeBitCast(symbol, to: SetCanBeNowPlayingApplication.self)
        function(eligible ? 1 : 0)
        return true
    }
}
