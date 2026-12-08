import XCTest
@testable import Sidekick

final class TextSelectionAnalysisWorkerTests: XCTestCase {
    func testMetricsScanStopsWhenCancellationIsRequested() {
        var cancellationChecks = 0
        let selection = String(repeating: "word ", count: 256)

        XCTAssertThrowsError(try TextSelectionMetricsCalculator.measure(
            selection,
            cancellationCheck: {
                cancellationChecks += 1
                if cancellationChecks == 2 {
                    throw CancellationError()
                }
            }
        ))
        XCTAssertEqual(cancellationChecks, 2)
    }

    func testPathParsingStopsWhenCancellationIsRequested() {
        var cancellationChecks = 0
        let selection = "/" + String(repeating: "a", count: 1_024)

        XCTAssertThrowsError(try TextSelectionActionPerformer.localFileURL(
            for: selection,
            cancellationCheck: {
                cancellationChecks += 1
                if cancellationChecks == 6 {
                    throw CancellationError()
                }
            }
        ))
        XCTAssertEqual(cancellationChecks, 6)
    }
}