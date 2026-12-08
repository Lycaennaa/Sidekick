import XCTest

@MainActor
final class ClipboardTokenizerBootstrapTests: XCTestCase {
    func testPreloadLoadsEncoderAndReusesItForRequests() async throws {
        let loader = ControlledTokenizerLoader(encoder: try makeTestO200kBase())
        await loader.state.release()
        let tokenizer = ClipboardTokenizer(loader: loader)
        try await tokenizer.preload()
        let loadCountAfterPreload = await loader.state.loadCount
        XCTAssertEqual(loadCountAfterPreload, 1)

        let pair = try await tokenizer.countTokens(in: "hello", and: "world")
        XCTAssertEqual(pair.first, 5)
        XCTAssertEqual(pair.second, 5)
        let loadCountAfterPair = await loader.state.loadCount
        XCTAssertEqual(loadCountAfterPair, 1)

        let nextCount = try await tokenizer.countTokens(in: "hello")
        XCTAssertEqual(nextCount, 5)
        let loadCountAfterNextRequest = await loader.state.loadCount
        XCTAssertEqual(loadCountAfterNextRequest, 1)
        await tokenizer.shutdown()
    }

    func testTokenizerSharesOneBootstrapTask() async throws {
        let loader = ControlledTokenizerLoader(encoder: try makeTestO200kBase())
        let tokenizer = ClipboardTokenizer(loader: loader)
        let first = Task { try await tokenizer.countTokens(in: "hello") }
        let second = Task { try await tokenizer.countTokens(in: "world") }

        await loader.state.waitUntilStarted()
        let loadCountBeforeRelease = await loader.state.loadCount
        XCTAssertEqual(loadCountBeforeRelease, 1)
        await loader.state.release()

        let firstResult = try await first.value
        let secondResult = try await second.value
        XCTAssertEqual(firstResult, 5)
        XCTAssertEqual(secondResult, 5)
        let loadCountAfterRelease = await loader.state.loadCount
        XCTAssertEqual(loadCountAfterRelease, 1)
    }

    func testTokenizerCancellationCancelsOwnedBootstrapTask() async {
        let loader = BlockingTokenizerLoader()
        let tokenizer = ClipboardTokenizer(loader: loader)
        let task = Task { try await tokenizer.countTokens(in: "hello") }

        await loader.state.waitUntilStarted()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await loader.state.waitUntilCancelled()
    }

    func testTokenizerShutdownCancelsBootstrapAndRejectsFutureRequests() async {
        let loader = BlockingTokenizerLoader()
        let tokenizer = ClipboardTokenizer(loader: loader)
        let task = Task { try await tokenizer.countTokens(in: "hello") }

        await loader.state.waitUntilStarted()
        await tokenizer.shutdown()
        do {
            _ = try await task.value
            XCTFail("Expected shutdown cancellation")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await loader.state.waitUntilCancelled()
        do {
            _ = try await tokenizer.countTokens(in: "hello")
            XCTFail("Expected future requests to remain cancelled")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let loadCount = await loader.state.loadCount
        XCTAssertEqual(loadCount, 1)
    }

}
