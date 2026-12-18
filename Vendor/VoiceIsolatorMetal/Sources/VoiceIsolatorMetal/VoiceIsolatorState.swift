import Foundation
import Metal

/// Fine-grained lazily paged KV cache (16-frame pages, combined K+V buffer per page).
/// Cuts worst-case physical page slack from 128 frames down to 16 frames (~-17 MiB/stream!).
final class PagedLayerKVCache {
    static let pageFrames = 16

    let device: MTLDevice
    let rows: Int
    let kvPrecision: KVCachePrecision
    let virtualPages: Int
    let pageTableBuffer: MTLBuffer
    private let bytesPerHalf: Int
    private var kvPages: [MTLBuffer?]
    private var freePool: [MTLBuffer] = []
    private(set) var activeResources: [MTLResource] = []

    init(device: MTLDevice, rows: Int, virtualPages: Int, kvPrecision: KVCachePrecision) throws {
        self.device = device
        self.rows = rows
        self.kvPrecision = kvPrecision
        self.virtualPages = virtualPages
        // 64-byte aligned half size so both K and V halves are naturally aligned inside one MTLBuffer
        let rawHalf = rows * Self.pageFrames * kvPrecision.bytesPerHead
        self.bytesPerHalf = (rawHalf + 63) & ~63
        guard let table = device.makeBuffer(length: max(1, virtualPages) * 16, options: .storageModeShared) else {
            throw VoiceIsolatorError.metalUnavailable("Failed to allocate KV page table")
        }
        memset(table.contents(), 0, table.length)
        self.pageTableBuffer = table
        self.kvPages = Array(repeating: nil, count: virtualPages)
    }

    var allocatedBytes: Int {
        let active = activeResources.reduce(0) { $0 + (($1 as? MTLBuffer)?.length ?? 0) }
        let pooled = freePool.reduce(0) { $0 + $1.length }
        return active + pooled
    }

    /// Reclaims any virtual pages outside `activePages` into `freePool`, then maps all pages in `activePages`.
    func prepareActivePages(_ activePages: Set<Int>) throws {
        let addrs = pageTableBuffer.contents().bindMemory(to: UInt64.self, capacity: virtualPages * 2)
        var changed = false

        for vp in 0..<virtualPages where !activePages.contains(vp) {
            if let buf = kvPages[vp] {
                freePool.append(buf)
                kvPages[vp] = nil
                addrs[vp * 2] = 0
                addrs[vp * 2 + 1] = 0
                changed = true
            }
        }

        let totalPageBytes = bytesPerHalf * 2
        for vp in activePages {
            if kvPages[vp] != nil { continue }
            let buf: MTLBuffer
            if let reused = freePool.popLast() {
                buf = reused
            } else {
                guard let newBuf = device.makeBuffer(length: totalPageBytes, options: .storageModePrivate) else {
                    throw VoiceIsolatorError.metalUnavailable("Failed to allocate KV cache page \(vp)")
                }
                buf = newBuf
            }
            kvPages[vp] = buf
            let baseAddr = buf.gpuAddress
            addrs[vp * 2] = baseAddr
            addrs[vp * 2 + 1] = baseAddr + UInt64(bytesPerHalf)
            changed = true
        }

        if changed {
            activeResources.removeAll(keepingCapacity: true)
            for vp in 0..<virtualPages {
                if let buf = kvPages[vp] {
                    activeResources.append(buf)
                }
            }
        }
    }

    func releasePages() {
        for i in 0..<virtualPages {
            kvPages[i]?.setPurgeableState(.empty)
            kvPages[i] = nil
        }
        for buf in freePool {
            buf.setPurgeableState(.empty)
        }
        freePool.removeAll(keepingCapacity: false)
        activeResources.removeAll(keepingCapacity: false)
        memset(pageTableBuffer.contents(), 0, pageTableBuffer.length)
    }

    deinit {
        releasePages()
        pageTableBuffer.setPurgeableState(.empty)
    }
}

/// Recurrent + KV cache state for one causal streaming lane.
final class VoiceIsolatorLaneState {
    static let maxWindowFrames = 16_384
    static let maxFrameEndPos = Int(UInt32.max) - 64

    let model: VoiceIsolatorModel
    let windowFrames: Int
    let capacity: Int // power of 2 >= windowFrames + maxBlockFrames
    let kvPrecision: KVCachePrecision
    let kvCaches: [PagedLayerKVCache]
    let mambaConvStates: [MTLBuffer] // [bands, 3, inner] FP16 coalesced
    let mambaSsmStates: [MTLBuffer]  // [bands, 16, inner] FP16 coalesced (FP32 internal scan!)
    var framePos: Int = 0

    init(model: VoiceIsolatorModel, windowFrames: Int, maxBlockFrames: Int, kvPrecision: KVCachePrecision) throws {
        guard windowFrames >= 1, windowFrames <= Self.maxWindowFrames else {
            throw VoiceIsolatorError.invalidArgument(
                "windowFrames \(windowFrames) outside 1...\(Self.maxWindowFrames)"
            )
        }
        guard maxBlockFrames >= 1, maxBlockFrames <= 64 else {
            throw VoiceIsolatorError.invalidArgument("maxBlockFrames \(maxBlockFrames) outside 1...64")
        }
        self.model = model
        self.windowFrames = windowFrames
        let pageFrames = PagedLayerKVCache.pageFrames
        let (minCap, capOv) = windowFrames.addingReportingOverflow(max(8, maxBlockFrames))
        guard !capOv else {
            throw VoiceIsolatorError.invalidArgument("KV cache capacity overflow")
        }
        var cap = pageFrames
        while cap < minCap {
            guard cap <= Int.max >> 1 else {
                throw VoiceIsolatorError.invalidArgument("KV cache capacity overflow")
            }
            cap <<= 1
        }
        self.capacity = cap
        self.kvPrecision = kvPrecision
        let rows = model.layout.bandCount * model.config.numHeads
        let vPages = cap / pageFrames
        var caches: [PagedLayerKVCache] = []
        caches.reserveCapacity(model.attentionLayerCount)
        for _ in 0..<model.attentionLayerCount {
            caches.append(try PagedLayerKVCache(
                device: model.device,
                rows: rows,
                virtualPages: vPages,
                kvPrecision: kvPrecision
            ))
        }
        self.kvCaches = caches

        let convBytes = model.layout.bandCount * (model.config.mambaConv - 1) * model.config.mambaInner * MemoryLayout<UInt16>.stride
        let ssmBytes = model.layout.bandCount * model.config.mambaState * model.config.mambaInner * MemoryLayout<UInt16>.stride
        var convs: [MTLBuffer] = []
        var ssms: [MTLBuffer] = []
        for _ in 0..<model.mambaLayerCount {
            guard let cBuf = model.device.makeBuffer(length: convBytes, options: .storageModeShared),
                  let sBuf = model.device.makeBuffer(length: ssmBytes, options: .storageModeShared) else {
                throw VoiceIsolatorError.metalUnavailable("Failed to allocate Mamba state")
            }
            memset(cBuf.contents(), 0, convBytes)
            memset(sBuf.contents(), 0, ssmBytes)
            convs.append(cBuf)
            ssms.append(sBuf)
        }
        self.mambaConvStates = convs
        self.mambaSsmStates = ssms
    }

    func ensureActiveWindowPages(startPos: Int, count: Int) throws {
        guard startPos >= 0, count > 0 else {
            throw VoiceIsolatorError.invalidArgument("Invalid frame range (startPos=\(startPos), count=\(count))")
        }
        let (endPos, endOv) = startPos.addingReportingOverflow(count)
        guard !endOv, endPos <= Self.maxFrameEndPos else {
            throw VoiceIsolatorError.invalidArgument(
                "Frame range \(startPos)..<\(startPos)+\(count) exceeds supported GPU frame limit"
            )
        }
        let pageFrames = PagedLayerKVCache.pageFrames
        let vPageMask = (capacity / pageFrames) - 1
        let minLo = startPos >= windowFrames ? (startPos - windowFrames + 1) : 0
        var active = Set<Int>()
        if endPos > minLo {
            let firstPage = minLo / pageFrames
            let lastPage = (endPos - 1) / pageFrames
            for pg in firstPage...lastPage {
                active.insert(pg & vPageMask)
            }
        }
        for cache in kvCaches {
            try cache.prepareActivePages(active)
        }
    }

    func reset(releaseKVPages: Bool = true) {
        framePos = 0
        if releaseKVPages {
            for cache in kvCaches { cache.releasePages() }
        }
        for c in mambaConvStates { memset(c.contents(), 0, c.length) }
        for s in mambaSsmStates { memset(s.contents(), 0, s.length) }
    }

    func resetCopyingMamba(from other: VoiceIsolatorLaneState) {
        framePos = 0
        for i in 0..<mambaConvStates.count {
            memcpy(mambaConvStates[i].contents(), other.mambaConvStates[i].contents(), mambaConvStates[i].length)
            memcpy(mambaSsmStates[i].contents(), other.mambaSsmStates[i].contents(), mambaSsmStates[i].length)
        }
    }

    var allocatedBytes: Int {
        let kv = kvCaches.reduce(0) { $0 + $1.allocatedBytes }
        let mc = mambaConvStates.reduce(0) { $0 + $1.length }
        let ms = mambaSsmStates.reduce(0) { $0 + $1.length }
        return kv + mc + ms
    }

    deinit {
        for cache in kvCaches { cache.releasePages() }
        for c in mambaConvStates { c.setPurgeableState(.empty) }
        for s in mambaSsmStates { s.setPurgeableState(.empty) }
    }
}
