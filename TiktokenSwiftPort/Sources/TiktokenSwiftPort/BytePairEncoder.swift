import Foundation

struct EncodedToken: Equatable, Sendable {
    let id: UInt32
    let start: Int
    let end: Int
}

enum BytePairEncoderError: Error, Equatable, Sendable {
    case invalidRank(UInt32)
    case duplicateRank(UInt32)
    case missingByteToken(UInt8)
}

struct BytePairEncoder: Sendable {
    private static let sentinel = UInt32.max

    private struct MergeState: Sendable {
        var previous: Int
        var end: Int
        var nextEnd: Int
        var nextRank: UInt32
        var currentRank: UInt32
    }

    private struct MergeCandidate: Sendable {
        let start: Int
        let rank: UInt32
    }

    private struct MinHeap: Sendable {
        private var elements: [MergeCandidate] = []

        mutating func insert(_ candidate: MergeCandidate) {
            elements.append(candidate)
            var index = elements.count - 1
            while index > 0 {
                let parent = (index - 1) / 2
                guard comesBefore(elements[index], elements[parent]) else { break }
                elements.swapAt(index, parent)
                index = parent
            }
        }

        mutating func removeMin() -> MergeCandidate? {
            guard !elements.isEmpty else { return nil }
            if elements.count == 1 { return elements.removeLast() }

            let result = elements[0]
            let last = elements.removeLast()
            elements[0] = last
            var index = 0
            while true {
                let left = index * 2 + 1
                guard left < elements.count else { break }
                var child = left
                let right = left + 1
                if right < elements.count,
                   comesBefore(elements[right], elements[left]) {
                    child = right
                }
                guard comesBefore(elements[child], elements[index]) else { break }
                elements.swapAt(index, child)
                index = child
            }
            return result
        }

        private func comesBefore(
            _ lhs: MergeCandidate,
            _ rhs: MergeCandidate
        ) -> Bool {
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.start < rhs.start
        }
    }

    private let ranks: TokenRankTable
    private let pairRanks: [UInt32]

    init(ranks: [[UInt8]: UInt32]) throws {
        let estimatedTokenBytes = ranks.keys.reduce(0) { $0 + $1.count }
        var table = TokenRankTable(
            estimatedEntries: ranks.count,
            estimatedTokenBytes: estimatedTokenBytes
        )
        var seenRanks = Set<UInt32>(minimumCapacity: ranks.count)
        for (lineNumber, (token, rank)) in ranks.enumerated() {
            try Self.append(
                token: Data(token),
                rank: rank,
                lineNumber: lineNumber + 1,
                to: &table,
                seenRanks: &seenRanks
            )
        }
        try self.init(table: table)
    }

    init(mergeableRanks: [Data: UInt32]) throws {
        let estimatedTokenBytes = mergeableRanks.keys.reduce(0) { $0 + $1.count }
        var table = TokenRankTable(
            estimatedEntries: mergeableRanks.count,
            estimatedTokenBytes: estimatedTokenBytes
        )
        var seenRanks = Set<UInt32>(minimumCapacity: mergeableRanks.count)
        for (lineNumber, (token, rank)) in mergeableRanks.enumerated() {
            try Self.append(
                token: token,
                rank: rank,
                lineNumber: lineNumber + 1,
                to: &table,
                seenRanks: &seenRanks
            )
        }
        try self.init(table: table)
    }

    private static func append(
        token: Data,
        rank: UInt32,
        lineNumber: Int,
        to table: inout TokenRankTable,
        seenRanks: inout Set<UInt32>
    ) throws {
        guard rank != Self.sentinel else {
            throw BytePairEncoderError.invalidRank(rank)
        }
        guard seenRanks.insert(rank).inserted else {
            throw BytePairEncoderError.duplicateRank(rank)
        }
        try table.append(token: token, rank: rank, lineNumber: lineNumber)
    }

    init(table: TokenRankTable) throws {
        for value in 0...255 {
            let byte = UInt8(value)
            guard table.rank(for: [byte]) != nil else {
                throw BytePairEncoderError.missingByteToken(byte)
            }
        }

        var pairRanks = Array(repeating: Self.sentinel, count: 256 * 256)
        for tokenIndex in 0..<table.count {
            let offset = Int(table.tokenOffsets[tokenIndex])
            let length = Int(table.tokenOffsets[tokenIndex + 1]) - offset
            guard length == 2 else { continue }
            let pairIndex = (Int(table.tokenBytes[offset]) << 8) | Int(table.tokenBytes[offset + 1])
            pairRanks[pairIndex] = table.rank(at: tokenIndex)
        }

        self.ranks = table
        self.pairRanks = pairRanks
    }
    func encode(piece: [UInt8], sourceOffset: Int) -> [EncodedToken] {
        guard !piece.isEmpty else { return [] }
        if let rank = ranks.rank(for: piece) {
            return [EncodedToken(
                id: rank,
                start: sourceOffset,
                end: sourceOffset + piece.count
            )]
        }
        return bytePairEncode(piece: piece, sourceOffset: sourceOffset)
    }

    func appendIDs(piece: [UInt8], to ids: inout [UInt32]) {
        guard !piece.isEmpty else { return }
        if let rank = ranks.rank(for: piece) {
            ids.append(rank)
            return
        }
        appendBytePairIDs(piece: piece, to: &ids)
    }

    func count(piece: [UInt8]) -> Int {
        guard !piece.isEmpty else { return 0 }
        guard ranks.rank(for: piece) == nil else { return 1 }
        return mergedStates(for: piece).tokenCount
    }

    private func bytePairEncode(piece: [UInt8], sourceOffset: Int) -> [EncodedToken] {
        let merged = mergedStates(for: piece)
        var result: [EncodedToken] = []
        result.reserveCapacity(merged.tokenCount)
        emitMergedTokens(piece: piece, states: merged.states) { start, end, rank in
            result.append(EncodedToken(
                id: rank,
                start: sourceOffset + start,
                end: sourceOffset + end
            ))
        }
        return result
    }

    private func appendBytePairIDs(piece: [UInt8], to ids: inout [UInt32]) {
        let merged = mergedStates(for: piece)
        ids.reserveCapacity(ids.count + merged.tokenCount)
        emitMergedTokens(piece: piece, states: merged.states) { _, _, rank in
            ids.append(rank)
        }
    }

    private func emitMergedTokens(
        piece: [UInt8],
        states: [MergeState],
        _ body: (Int, Int, UInt32) -> Void
    ) {
        var start = 0
        while start < states.count {
            let end = states[start].end
            let rank: UInt32
            if states[start].currentRank != Self.sentinel {
                rank = states[start].currentRank
            } else {
                rank = requiredRank(of: piece, start: start, end: end)
            }
            body(start, end, rank)
            start = end
        }
    }

    private func mergedStates(for piece: [UInt8]) -> (states: [MergeState], tokenCount: Int) {
        precondition(piece.count > 1)

        var states: [MergeState] = []
        states.reserveCapacity(piece.count)
        states.append(MergeState(
            previous: -1,
            end: 1,
            nextEnd: 2,
            nextRank: Self.sentinel,
            currentRank: Self.sentinel
        ))

        var heap = MinHeap()
        for index in 0..<(piece.count - 1) {
            let rank = rank(of: piece, start: index, end: index + 2)
            if rank != Self.sentinel {
                heap.insert(MergeCandidate(start: index, rank: rank))
                states[index].nextRank = rank
            }
            states.append(MergeState(
                previous: index,
                end: index + 2,
                nextEnd: index + 3,
                nextRank: Self.sentinel,
                currentRank: Self.sentinel
            ))
        }

        var tokenCount = piece.count
        while let candidate = heap.removeMin() {
            guard candidate.rank == states[candidate.start].nextRank else { continue }
            tokenCount -= 1

            let leftStart = candidate.start
            let rightStart = states[leftStart].end
            let rightEnd = states[leftStart].nextEnd
            let rightNextEnd = states[rightStart].nextEnd

            states[leftStart].currentRank = states[leftStart].nextRank
            states[leftStart].end = rightEnd
            addPotentialMerge(
                start: leftStart,
                nextEnd: rightNextEnd,
                piece: piece,
                states: &states,
                heap: &heap
            )

            if rightEnd < states.count {
                states[rightEnd].previous = leftStart
            }
            if leftStart > 0 {
                addPotentialMerge(
                    start: states[leftStart].previous,
                    nextEnd: rightEnd,
                    piece: piece,
                    states: &states,
                    heap: &heap
                )
            }
            states[rightStart].nextRank = Self.sentinel
        }

        return (states, tokenCount)
    }

    private func addPotentialMerge(
        start: Int,
        nextEnd: Int,
        piece: [UInt8],
        states: inout [MergeState],
        heap: inout MinHeap
    ) {
        states[start].nextEnd = nextEnd
        states[start].nextRank = Self.sentinel
        guard nextEnd <= piece.count else { return }

        let rank = rank(of: piece, start: start, end: nextEnd)
        guard rank != Self.sentinel else { return }
        states[start].nextRank = rank
        heap.insert(MergeCandidate(start: start, rank: rank))
    }

    private func rank(of piece: [UInt8], start: Int, end: Int) -> UInt32 {
        if end - start == 2 {
            return pairRanks[(Int(piece[start]) << 8) | Int(piece[start + 1])]
        }
        return ranks.rank(in: piece, range: start..<end) ?? Self.sentinel
    }

    private func requiredRank(of piece: [UInt8], start: Int, end: Int) -> UInt32 {
        guard let rank = ranks.rank(in: piece, range: start..<end) else {
            preconditionFailure("O200k_base has no rank for a merged byte sequence")
        }
        return rank
    }
}
