import CoreAudio

nonisolated enum AutoQuitCoreAudioInspector {
    nonisolated enum ProcessRead: Sendable {
        case processIdentifierUnavailable
        case playbackStateUnavailable(pid_t)
        case playbackState(pid_t, isActive: Bool)
    }

    nonisolated enum ProcessListRead: Sendable {
        case unavailable
        case available([ProcessRead])
    }

    nonisolated struct Inspection: Sendable {
        let activeProcessIdentifiers: Set<pid_t>
        let unavailableProcessIdentifiers: Set<pid_t>
        let isEnumerationComplete: Bool

        func isPlaybackStateKnown(for processIdentifier: pid_t) -> Bool {
            isEnumerationComplete && !unavailableProcessIdentifiers.contains(processIdentifier)
        }
    }

    static func inspect() -> Inspection {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var listSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &listSize
        ) == noErr else {
            return classify(.unavailable)
        }
        guard listSize > 0 else { return classify(.available([])) }

        let objectSize = MemoryLayout<AudioObjectID>.size
        guard Int(listSize) % objectSize == 0 else { return classify(.unavailable) }
        let count = Int(listSize) / objectSize
        var objects = [AudioObjectID](repeating: 0, count: count)
        let status = objects.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let baseAddress = bytes.baseAddress else {
                return kAudioHardwareIllegalOperationError
            }
            return AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &listSize,
                baseAddress
            )
        }
        guard status == noErr else { return classify(.unavailable) }
        return classify(.available(objects.map(readProcess)))
    }

    static func classify(_ processList: ProcessListRead) -> Inspection {
        let processReads: [ProcessRead]
        var isEnumerationComplete: Bool
        switch processList {
        case .unavailable:
            processReads = []
            isEnumerationComplete = false
        case let .available(reads):
            processReads = reads
            isEnumerationComplete = true
        }

        var activeProcessIdentifiers = Set<pid_t>()
        var unavailableProcessIdentifiers = Set<pid_t>()
        for read in processReads {
            switch read {
            case .processIdentifierUnavailable:
                isEnumerationComplete = false
            case let .playbackStateUnavailable(processIdentifier):
                unavailableProcessIdentifiers.insert(processIdentifier)
            case let .playbackState(processIdentifier, isActive):
                if isActive { activeProcessIdentifiers.insert(processIdentifier) }
            }
        }
        return Inspection(
            activeProcessIdentifiers: activeProcessIdentifiers,
            unavailableProcessIdentifiers: unavailableProcessIdentifiers,
            isEnumerationComplete: isEnumerationComplete
        )
    }

    private static func readProcess(_ object: AudioObjectID) -> ProcessRead {
        var pidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var processIdentifier: pid_t = 0
        var pidSize = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(
            object, &pidAddress, 0, nil, &pidSize, &processIdentifier
        ) == noErr else { return .processIdentifierUnavailable }

        var outputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var output: UInt32 = 0
        var outputSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(
            object, &outputAddress, 0, nil, &outputSize, &output
        ) == noErr else {
            return .playbackStateUnavailable(processIdentifier)
        }
        return .playbackState(processIdentifier, isActive: output != 0)
    }
}
