import Metal

nonisolated enum FinderVoiceIsolationCapability {
    static let isAvailable = supports(device: MTLCreateSystemDefaultDevice())

    static func supports(device: MTLDevice?) -> Bool {
        guard let device else { return false }
        return device.argumentBuffersSupport == .tier2
    }
}
