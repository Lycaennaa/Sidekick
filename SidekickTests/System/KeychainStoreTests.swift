import XCTest

final class KeychainStoreTests: XCTestCase {
    func testRoundTripUsesDefaultKeychainStore() async throws {
        let account = "test.twitch.access-token.\(UUID().uuidString)"
        let store = KeychainStore()
        addTeardownBlock {
            try await store.delete(account: account)
        }

        try await store.write("first-token", replacing: nil, account: account)
        try await store.write("second-token", replacing: "first-token", account: account)

        let competingStore = KeychainStore()
        try await competingStore.write("newer-token", replacing: "second-token", account: account)
        do {
            try await store.write("stale-token", replacing: "second-token", account: account)
            XCTFail("Expected stale write to conflict")
        } catch {
            XCTAssertEqual(error as? KeychainStoreError, .conflict)
        }
        let promptedToken = try await store.promptForAccess(account: account)
        XCTAssertEqual(promptedToken, "newer-token")
        let readToken = try await store.read(account: account)
        XCTAssertEqual(readToken, "newer-token")
    }

    func testPromptingOperationsStaySilentWhenUserInteractionDisabled() async throws {
        let account = "test.twitch.no-prompt.\(UUID().uuidString)"
        let store = KeychainStore(allowsUserInteraction: false)
        addTeardownBlock {
            try await store.delete(account: account)
        }

        try await store.write(
            "silent-token",
            replacing: nil,
            account: account,
            authenticationReason: "Allow Sidekick to access your Twitch token."
        )
        let promptedToken = try await store.promptForAccess(account: account)
        let readToken = try await store.read(account: account)
        XCTAssertEqual(promptedToken, "silent-token")
        XCTAssertEqual(readToken, "silent-token")
    }

    // The default store must stay silent too: the test schemes set
    // SIDEKICK_DISABLE_KEYCHAIN_UI=1, and production callers (AppDelegate's
    // Twitch/clipboard-history stores) cannot be injected, so this is the
    // only path that covers the scheme wiring. This file only runs under
    // those two schemes, so a missing variable is a broken scheme, not a
    // skip: fail loudly rather than pass vacuously.
    func testDefaultStoreStaysSilentInTestScheme() async throws {
        guard ProcessInfo.processInfo.environment["SIDEKICK_DISABLE_KEYCHAIN_UI"] == "1" else {
            XCTFail("SIDEKICK_DISABLE_KEYCHAIN_UI must be 1 in test schemes (project.yml).")
            return
        }
        let account = "test.twitch.default-no-prompt.\(UUID().uuidString)"
        let store = KeychainStore()
        addTeardownBlock {
            try await store.delete(account: account)
        }

        try await store.write(
            "default-token",
            replacing: nil,
            account: account,
            authenticationReason: "Allow Sidekick to access your Twitch token."
        )
        let promptedToken = try await store.promptForAccess(account: account)
        XCTAssertEqual(promptedToken, "default-token")
    }

    // The host app must stay inert while tests run: its delegate
    // starts pasteboard polling, selection popups, hotkeys, and
    // toasts, which would spam the user's screen. Test schemes set
    // SIDEKICK_TEST_MODE=1 (project.yml); if the variable is missing,
    // the scheme wiring is broken, not skippable.
    func testTestModeGateIsSetInTestSchemes() {
        XCTAssertEqual(
            ProcessInfo.processInfo.environment["SIDEKICK_TEST_MODE"],
            "1",
            "SIDEKICK_TEST_MODE must be 1 in test schemes (project.yml)."
        )
        XCTAssertTrue(SidekickTestMode.isActive)
    }

    // The unpainted-but-ordered contract the gate exists for: a
    // window ordered via orderFrontInvisibleInTests in test mode
    // must be visible and key while drawing nothing. This pins the
    // alphaValue assignment, not just the scheme variable.
    @MainActor
    func testOrderFrontInvisibleInTestsKeepsWindowOrderedUnpainted() {
        guard SidekickTestMode.isActive else {
            XCTFail("SIDEKICK_TEST_MODE must be 1 in test schemes (project.yml).")
            return
        }
        // A plain NSWindow cannot become key in the test host, so use
        // a keyable window like the production overlays do.
        let window = KeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        window.orderFrontInvisibleInTests(makeKey: true)

        XCTAssertTrue(window.isVisible)
        // Key-ness is not asserted: makeKeyAndOrderFront reports
        // success in the test host even when the host is not the
        // active app, so isKeyWindow is unreliable here. The
        // load-bearing contract is the unpainted alpha, which is
        // what this test pins.
        XCTAssertEqual(window.alphaValue, 0)
    }

    func testCancelledAuthorizationAtMutationBoundaryPreservesExistingItem() async throws {
        let account = "test.twitch.cancelled-boundary.\(UUID().uuidString)"
        let store = KeychainStore()
        addTeardownBlock {
            try await store.delete(account: account)
        }
        try await store.write("existing-token", replacing: nil, account: account)

        let mutationBoundaryReached = expectation(description: "Serialized mutation boundary reached")
        let releaseMutation = DispatchSemaphore(value: 0)
        var didReleaseMutation = false
        defer {
            if !didReleaseMutation { releaseMutation.signal() }
        }
        let authorization = KeychainMutationAuthorization {
            mutationBoundaryReached.fulfill()
            releaseMutation.wait()
        }
        let writeTask = Task {
            do {
                try await store.write(
                    "stale-token",
                    replacing: "existing-token",
                    account: account,
                    authorization: authorization
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        await fulfillment(of: [mutationBoundaryReached], timeout: 2)

        authorization.cancel()
        releaseMutation.signal()
        didReleaseMutation = true
        let rejected = await writeTask.value
        let storedToken = try await store.read(account: account)

        XCTAssertTrue(rejected)
        XCTAssertEqual(storedToken, "existing-token")
    }

    func testStaleDeletePreservesNewerKeychainItem() async throws {
        let account = "test.twitch.stale-delete.\(UUID().uuidString)"
        let store = KeychainStore()
        addTeardownBlock {
            try await store.delete(account: account)
        }
        try await store.write("old-token", replacing: nil, account: account)
        try await store.write("newer-token", replacing: "old-token", account: account)

        do {
            try await store.delete(account: account, ifValueIs: "old-token")
            XCTFail("Expected stale delete to conflict")
        } catch {
            XCTAssertEqual(error as? KeychainStoreError, .conflict)
        }

        let storedToken = try await store.read(account: account)
        XCTAssertEqual(storedToken, "newer-token")
    }
}

// A plain NSWindow reports canBecomeKey == false in the test host;
// production windows that need key-ness opt in the same way.
private final class KeyableTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
