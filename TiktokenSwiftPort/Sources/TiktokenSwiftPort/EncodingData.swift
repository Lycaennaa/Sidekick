import Foundation

enum O200kBaseEncodingData {
    private static let maximumDenseRankCount = 200_000
    private struct ParseState {
        var ranks: TokenRankTable
        private var seenRanks: [UInt64]
        private var outOfRangeRanks: Set<UInt32> = []

        init(estimatedEntries: Int, estimatedTokenBytes: Int) {
            ranks = TokenRankTable(
                estimatedEntries: estimatedEntries,
                estimatedTokenBytes: estimatedTokenBytes
            )
            let denseRankCount = min(
                max(0, estimatedEntries),
                O200kBaseEncodingData.maximumDenseRankCount
            )
            seenRanks = [UInt64](
                repeating: 0,
                count: (denseRankCount + 63) / 64
            )
        }

        mutating func append(
            base64Token: UnsafeBufferPointer<UInt8>,
            rank: UInt32,
            lineNumber: Int
        ) throws {
            try ranks.append(base64Token: base64Token, rank: rank, lineNumber: lineNumber)
            let rankIndex = Int(rank)
            let wordIndex = rankIndex / 64
            guard wordIndex < seenRanks.count else {
                guard outOfRangeRanks.insert(rank).inserted else {
                    throw O200kBaseError.duplicateRank(lineNumber)
                }
                return
            }

            let mask = UInt64(1) << UInt64(rankIndex % 64)
            guard seenRanks[wordIndex] & mask == 0 else {
                throw O200kBaseError.duplicateRank(lineNumber)
            }
            seenRanks[wordIndex] |= mask
        }
    }

    private struct LineFields {
        let token: Range<Int>
        let rank: Range<Int>
    }
    static func parse(_ data: Data) throws -> TokenRankTable {
        try data.withUnsafeBytes { rawBytes in
            let bytes = rawBytes.bindMemory(to: UInt8.self)
            guard isValidUTF8(bytes) else {
                throw O200kBaseError.invalidUTF8
            }

            let estimatedEntries = estimatedEntryCount(in: bytes)
            var state = ParseState(
                estimatedEntries: estimatedEntries,
                estimatedTokenBytes: data.count / 2
            )
            var lineNumber = 0
            var cursor = 0

            while cursor < bytes.count {
                let lineStart = cursor
                while cursor < bytes.count, lineBreakLength(in: bytes, at: cursor) == 0 {
                    cursor += 1
                }
                let lineEnd = cursor

                if lineStart < lineEnd {
                    lineNumber += 1
                    try parseLine(
                        bytes,
                        range: lineStart..<lineEnd,
                        lineNumber: lineNumber,
                        state: &state
                    )
                }

                if cursor < bytes.count {
                    cursor += lineBreakLength(in: bytes, at: cursor)
                }
            }

            guard !state.ranks.isEmpty else { throw O200kBaseError.emptyEncoding }
            return state.ranks
        }
    }

    private static func parseLine(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        lineNumber: Int,
        state: inout ParseState
    ) throws {
        let fields = try parseFields(bytes, range: range, lineNumber: lineNumber)
        let encodedToken = UnsafeBufferPointer(
            start: bytes.baseAddress?.advanced(by: fields.token.lowerBound),
            count: fields.token.count
        )
        guard TokenRankTable.isValidBase64Token(encodedToken) else {
            throw O200kBaseError.invalidToken(lineNumber)
        }
        guard let rank = parseRank(bytes, range: fields.rank) else {
            throw O200kBaseError.invalidRank(lineNumber)
        }
        try state.append(base64Token: encodedToken, rank: rank, lineNumber: lineNumber)
    }

    private static func parseFields(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        lineNumber: Int
    ) throws -> LineFields {
        var cursor = range.lowerBound
        skipWhitespace(in: bytes, cursor: &cursor, end: range.upperBound)
        let tokenStart = cursor
        while cursor < range.upperBound, whitespaceLength(in: bytes, at: cursor) == 0 {
            cursor += 1
        }
        let tokenEnd = cursor
        guard tokenStart < tokenEnd else {
            throw O200kBaseError.malformedLine(lineNumber)
        }

        skipWhitespace(in: bytes, cursor: &cursor, end: range.upperBound)
        let rankStart = cursor
        while cursor < range.upperBound, whitespaceLength(in: bytes, at: cursor) == 0 {
            cursor += 1
        }
        let rankEnd = cursor
        guard rankStart < rankEnd else {
            throw O200kBaseError.malformedLine(lineNumber)
        }

        skipWhitespace(in: bytes, cursor: &cursor, end: range.upperBound)
        guard cursor == range.upperBound else {
            throw O200kBaseError.malformedLine(lineNumber)
        }
        return LineFields(token: tokenStart..<tokenEnd, rank: rankStart..<rankEnd)
    }

    private static func parseRank(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) -> UInt32? {
        var rank: UInt32 = 0
        for index in range {
            let character = bytes[index]
            guard (0x30...0x39).contains(character) else { return nil }
            let digit = UInt32(character - 0x30)
            let (multiplied, multiplicationOverflow) = rank.multipliedReportingOverflow(by: 10)
            let (value, additionOverflow) = multiplied.addingReportingOverflow(digit)
            guard !multiplicationOverflow, !additionOverflow else { return nil }
            rank = value
        }
        guard rank != UInt32.max else { return nil }
        return rank
    }

    private static func estimatedEntryCount(in bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var count = 0
        var cursor = 0
        var endedWithLineBreak = false
        while cursor < bytes.count {
            let length = lineBreakLength(in: bytes, at: cursor)
            if length > 0 {
                count += 1
                cursor += length
                endedWithLineBreak = true
            } else {
                cursor += 1
                endedWithLineBreak = false
            }
        }
        if !endedWithLineBreak, !bytes.isEmpty {
            count += 1
        }
        return count
    }

    private static func lineBreakLength(
        in bytes: UnsafeBufferPointer<UInt8>,
        at index: Int
    ) -> Int {
        switch bytes[index] {
        case 0x0A:
            return 1
        case 0x0D:
            return index + 1 < bytes.count && bytes[index + 1] == 0x0A ? 2 : 1
        case 0xC2 where index + 1 < bytes.count && bytes[index + 1] == 0x85:
            return 2
        case 0xE2 where index + 2 < bytes.count
            && bytes[index + 1] == 0x80
            && (bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9):
            return 3
        default:
            return 0
        }
    }

    private static func skipWhitespace(
        in bytes: UnsafeBufferPointer<UInt8>,
        cursor: inout Int,
        end: Int
    ) {
        while cursor < end {
            let length = whitespaceLength(in: bytes, at: cursor)
            guard length > 0 else { return }
            cursor += length
        }
    }

    private static func whitespaceLength(
        in bytes: UnsafeBufferPointer<UInt8>,
        at index: Int
    ) -> Int {
        switch bytes[index] {
        case 0x09...0x0D, 0x20:
            return 1
        case 0xC2 where index + 1 < bytes.count
            && (bytes[index + 1] == 0x85 || bytes[index + 1] == 0xA0):
            return 2
        case 0xE1 where index + 2 < bytes.count
            && bytes[index + 1] == 0x9A
            && bytes[index + 2] == 0x80:
            return 3
        case 0xE2 where index + 2 < bytes.count
            && bytes[index + 1] == 0x80
            && ((0x80...0x8A).contains(bytes[index + 2])
                || bytes[index + 2] == 0xA8
                || bytes[index + 2] == 0xA9
                || bytes[index + 2] == 0xAF):
            return 3
        case 0xE2 where index + 2 < bytes.count
            && bytes[index + 1] == 0x81
            && bytes[index + 2] == 0x9F:
            return 3
        case 0xE3 where index + 2 < bytes.count
            && bytes[index + 1] == 0x80
            && bytes[index + 2] == 0x80:
            return 3
        default:
            return 0
        }
    }

    private static func isValidUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var index = 0
        while index < bytes.count {
            guard let length = utf8SequenceLength(in: bytes, at: index) else {
                return false
            }
            index += length
        }
        return true
    }

    private static func utf8SequenceLength(
        in bytes: UnsafeBufferPointer<UInt8>,
        at index: Int
    ) -> Int? {
        guard let sequence = utf8LeadingSequence(for: bytes[index]) else { return nil }
        if sequence.length == 1 { return 1 }
        guard index + sequence.length <= bytes.count,
              sequence.secondByteRange.contains(bytes[index + 1]) else {
            return nil
        }
        for continuation in (index + 2)..<(index + sequence.length) {
            guard isContinuation(bytes[continuation]) else { return nil }
        }
        return sequence.length
    }

    private static func utf8LeadingSequence(
        for first: UInt8
    ) -> (length: Int, secondByteRange: ClosedRange<UInt8>)? {
        switch first {
        case 0x00...0x7F:
            return (1, 0x00...0x7F)
        case 0xC2...0xDF:
            return (2, 0x80...0xBF)
        case 0xE0:
            return (3, 0xA0...0xBF)
        case 0xE1...0xEC, 0xEE...0xEF:
            return (3, 0x80...0xBF)
        case 0xED:
            return (3, 0x80...0x9F)
        case 0xF0:
            return (4, 0x90...0xBF)
        case 0xF1...0xF3:
            return (4, 0x80...0xBF)
        case 0xF4:
            return (4, 0x80...0x8F)
        default:
            return nil
        }
    }

    private static func isContinuation(_ byte: UInt8) -> Bool {
        (0x80...0xBF).contains(byte)
    }
}
