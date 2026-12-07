import Foundation

struct TokenRankTable: Sendable {
    private static let maximumInitialEntryCapacity = 8_192
    private static let maximumInitialTokenByteCapacity = 65_536
    private static let emptySlot = UInt32.max

    private(set) var tokenBytes: [UInt8]
    private(set) var tokenOffsets: [UInt32]
    private var tokenRanks: [UInt32]?
    private var hashSlots: [UInt32]

    var count: Int {
        tokenOffsets.count - 1
    }

    var isEmpty: Bool {
        tokenOffsets.count == 1
    }

    init(estimatedEntries: Int, estimatedTokenBytes: Int = 0) {
        let entries = min(max(0, estimatedEntries), Self.maximumInitialEntryCapacity)
        tokenBytes = []
        tokenBytes.reserveCapacity(
            min(max(0, estimatedTokenBytes), Self.maximumInitialTokenByteCapacity)
        )
        tokenOffsets = [0]
        tokenOffsets.reserveCapacity(entries + 1)
        tokenRanks = nil
        hashSlots = Array(
            repeating: Self.emptySlot,
            count: Self.hashTableCapacity(for: entries)
        )
    }

    mutating func append(token: Data, rank: UInt32, lineNumber: Int) throws {
        let tokenStart = tokenBytes.count
        tokenBytes.append(contentsOf: token)
        try appendStoredToken(start: tokenStart, rank: rank, lineNumber: lineNumber)
    }

    mutating func append(
        base64Token: UnsafeBufferPointer<UInt8>,
        rank: UInt32,
        lineNumber: Int
    ) throws {
        let tokenStart = tokenBytes.count
        guard Self.visitDecodedBase64(base64Token, emit: { tokenBytes.append($0) }) else {
            tokenBytes.removeLast(tokenBytes.count - tokenStart)
            throw O200kBaseError.invalidToken(lineNumber)
        }
        try appendStoredToken(start: tokenStart, rank: rank, lineNumber: lineNumber)
    }

    static func isValidBase64Token(_ token: UnsafeBufferPointer<UInt8>) -> Bool {
        visitDecodedBase64(token, emit: { _ in })
    }

    func rank(for token: [UInt8]) -> UInt32? {
        token.withUnsafeBufferPointer { rank(for: $0) }
    }

    func rank(for token: Data) -> UInt32? {
        token.withUnsafeBytes { rawBytes in
            rank(for: rawBytes.bindMemory(to: UInt8.self))
        }
    }

    func rank(for token: UnsafeBufferPointer<UInt8>) -> UInt32? {
        var slot = Self.initialSlot(for: token, capacity: hashSlots.count)
        while hashSlots[slot] != Self.emptySlot {
            let index = Int(hashSlots[slot])
            if matches(token, at: index) {
                return rank(at: index)
            }
            slot = (slot + 1) & (hashSlots.count - 1)
        }
        return nil
    }

    func rank(at index: Int) -> UInt32 {
        tokenRanks?[index] ?? UInt32(index)
    }

    func rank(in token: [UInt8], range: Range<Int>) -> UInt32? {
        guard range.lowerBound >= 0, range.upperBound <= token.count else { return nil }
        return token.withUnsafeBufferPointer { bytes in
            let start = bytes.baseAddress?.advanced(by: range.lowerBound)
            let slice = UnsafeBufferPointer(start: start, count: range.count)
            return rank(for: slice)
        }
    }

    private mutating func appendStoredToken(start tokenStart: Int, rank: UInt32, lineNumber: Int) throws {
        let tokenLength = tokenBytes.count - tokenStart
        ensureInsertionCapacity()
        let candidateRange = tokenStart..<tokenBytes.count
        var slot = Self.initialSlot(in: tokenBytes, range: candidateRange, capacity: hashSlots.count)

        while hashSlots[slot] != Self.emptySlot {
            let existingIndex = Int(hashSlots[slot])
            if matches(candidateRange, at: existingIndex) {
                tokenBytes.removeLast(tokenLength)
                throw O200kBaseError.duplicateToken(lineNumber)
            }
            slot = (slot + 1) & (hashSlots.count - 1)
        }

        guard let index = UInt32(exactly: count),
              index != Self.emptySlot,
              let endOffset = UInt32(exactly: tokenBytes.count) else {
            tokenBytes.removeLast(tokenLength)
            throw O200kBaseError.encodingTooLarge(lineNumber)
        }

        tokenOffsets.append(endOffset)
        appendRank(rank, at: Int(index))
        hashSlots[slot] = index
    }
    private mutating func appendRank(_ rank: UInt32, at index: Int) {
        if tokenRanks == nil {
            guard rank != UInt32(index) else { return }
            var ranks: [UInt32] = []
            ranks.reserveCapacity(index + 1)
            for previousIndex in 0..<index {
                ranks.append(UInt32(previousIndex))
            }
            ranks.append(rank)
            tokenRanks = ranks
            return
        }
        tokenRanks?.append(rank)
    }

    private func matches(_ token: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        let storedOffset = Int(tokenOffsets[index])
        let storedLength = Int(tokenOffsets[index + 1]) - storedOffset
        guard storedLength == token.count else { return false }
        for offset in 0..<token.count where tokenBytes[storedOffset + offset] != token[offset] {
            return false
        }
        return true
    }

    private func matches(_ candidate: Range<Int>, at index: Int) -> Bool {
        let storedOffset = Int(tokenOffsets[index])
        let storedLength = Int(tokenOffsets[index + 1]) - storedOffset
        guard storedLength == candidate.count else { return false }
        for offset in 0..<candidate.count {
            let storedByte = tokenBytes[storedOffset + offset]
            let candidateByte = tokenBytes[candidate.lowerBound + offset]
            if storedByte != candidateByte { return false }
        }
        return true
    }

    private mutating func ensureInsertionCapacity() {
        guard count + 1 > hashSlots.count * 4 / 5 else { return }
        rehash(to: hashSlots.count * 2)
    }

    private mutating func rehash(to capacity: Int) {
        var newSlots = Array(repeating: Self.emptySlot, count: capacity)
        for index in 0..<count {
            let offset = Int(tokenOffsets[index])
            let length = Int(tokenOffsets[index + 1]) - offset
            let start = tokenBytes.withUnsafeBufferPointer { bytes in
                bytes.baseAddress?.advanced(by: offset)
            }
            let token = UnsafeBufferPointer(start: start, count: length)
            var slot = Self.initialSlot(for: token, capacity: capacity)
            while newSlots[slot] != Self.emptySlot {
                slot = (slot + 1) & (capacity - 1)
            }
            newSlots[slot] = UInt32(index)
        }
        hashSlots = newSlots
    }

    private static func initialSlot(
        in bytes: [UInt8],
        range: Range<Int>,
        capacity: Int
    ) -> Int {
        bytes.withUnsafeBufferPointer { buffer in
            let start = buffer.baseAddress?.advanced(by: range.lowerBound)
            let token = UnsafeBufferPointer(start: start, count: range.count)
            return initialSlot(for: token, capacity: capacity)
        }
    }

    private static func initialSlot(
        for token: UnsafeBufferPointer<UInt8>,
        capacity: Int
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(token.count)
        for byte in token {
            hasher.combine(byte)
        }
        return hasher.finalize() & (capacity - 1)
    }

    private static func visitDecodedBase64(
        _ encoded: UnsafeBufferPointer<UInt8>,
        emit: (UInt8) -> Void
    ) -> Bool {
        guard !encoded.isEmpty else { return false }
        let remainder = encoded.count % 4
        guard remainder != 1 else { return false }
        let fullLength = encoded.count - remainder

        for blockStart in stride(from: 0, to: fullLength, by: 4) {
            let isFinalBlock = blockStart + 4 == encoded.count
            guard visitBase64Block(
                encoded,
                at: blockStart,
                isFinalBlock: isFinalBlock,
                emit: emit
            ) else {
                return false
            }
        }
        return visitBase64Remainder(
            encoded,
            start: fullLength,
            count: remainder,
            emit: emit
        )
    }

    private static func visitBase64Block(
        _ encoded: UnsafeBufferPointer<UInt8>,
        at start: Int,
        isFinalBlock: Bool,
        emit: (UInt8) -> Void
    ) -> Bool {
        guard let first = base64Value(encoded[start]),
              let second = base64Value(encoded[start + 1]) else {
            return false
        }

        let thirdCharacter = encoded[start + 2]
        let fourthCharacter = encoded[start + 3]
        if thirdCharacter == 0x3D {
            guard isFinalBlock,
                  fourthCharacter == 0x3D,
                  second & 0x0F == 0 else {
                return false
            }
            emit((first << 2) | (second >> 4))
            return true
        }

        guard let third = base64Value(thirdCharacter) else { return false }
        emit((first << 2) | (second >> 4))
        if fourthCharacter == 0x3D {
            guard isFinalBlock, third & 0x03 == 0 else { return false }
            emit((second << 4) | (third >> 2))
            return true
        }

        guard let fourth = base64Value(fourthCharacter) else { return false }
        emit((second << 4) | (third >> 2))
        emit((third << 6) | fourth)
        return true
    }

    private static func visitBase64Remainder(
        _ encoded: UnsafeBufferPointer<UInt8>,
        start: Int,
        count: Int,
        emit: (UInt8) -> Void
    ) -> Bool {
        guard count > 0 else { return true }
        guard let first = base64Value(encoded[start]),
              let second = base64Value(encoded[start + 1]) else {
            return false
        }
        emit((first << 2) | (second >> 4))
        if count == 2 {
            return second & 0x0F == 0
        }
        guard let third = base64Value(encoded[start + 2]),
              third & 0x03 == 0 else {
            return false
        }
        emit((second << 4) | (third >> 2))
        return true
    }

    private static func base64Value(_ character: UInt8) -> UInt8? {
        switch character {
        case 0x41...0x5A:
            character - 0x41
        case 0x61...0x7A:
            character - 0x61 + 26
        case 0x30...0x39:
            character - 0x30 + 52
        case 0x2B:
            62
        case 0x2F:
            63
        default:
            nil
        }
    }

    private static func hashTableCapacity(for estimatedEntries: Int) -> Int {
        let boundedEntries = min(max(0, estimatedEntries), Int.max / 2)
        let requiredCapacity = max(2, boundedEntries + boundedEntries / 4)
        var capacity = 1
        while capacity < requiredCapacity {
            capacity *= 2
        }
        return capacity
    }
}
