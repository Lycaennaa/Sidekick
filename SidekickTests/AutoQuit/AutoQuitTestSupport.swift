import AppKit
import Foundation
import XCTest

/// Shared helpers for the AutoQuit test classes.
enum AutoQuitTestSupport {
    static func isolatedDefaults(named name: String) throws -> (name: String, defaults: UserDefaults) {
        let suiteName = "\(name).\(UUID().uuidString)"
        return (suiteName, try XCTUnwrap(UserDefaults(suiteName: suiteName)))
    }

    @MainActor
    static func firstEligibleRunningApplication() throws -> NSRunningApplication {
        guard let application = MacAutoQuitPlatform().runningApplications().first else {
            throw XCTSkip("No eligible regular app is running in this test host.")
        }
        return application
    }
}
