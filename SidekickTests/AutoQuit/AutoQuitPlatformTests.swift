import AppKit
import ApplicationServices
import XCTest

@MainActor
final class AutoQuitPlatformTests: XCTestCase {
    func testDefaultPlatformListsRealRunningApplications() throws {
        let applications = MacAutoQuitPlatform().runningApplications()
        guard !applications.isEmpty else {
            throw XCTSkip("No eligible regular app is running in this test host.")
        }

        XCTAssertTrue(applications.allSatisfy {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil
        })
    }

    func testDefaultPlatformReadsProcessStartDate() {
        let processIdentifier = ProcessInfo.processInfo.processIdentifier
        XCTAssertNotNil(MacAutoQuitPlatform().processStartDate(for: processIdentifier))
    }

    func testInstalledSidekickIsExcludedWithoutExcludingOtherApplications() {
        let sidekickBundleIdentifier = "com.example.Sidekick"
        let installedBundleURL = URL(fileURLWithPath: "/Applications/Sidekick.app")

        XCTAssertTrue(shouldExcludeSidekickFromAutoQuit(
            applicationBundleIdentifier: sidekickBundleIdentifier,
            applicationBundleURL: installedBundleURL,
            isCurrentProcess: false,
            sidekickBundleIdentifier: sidekickBundleIdentifier,
            sidekickBuildCount: 2
        ))
        XCTAssertFalse(shouldExcludeSidekickFromAutoQuit(
            applicationBundleIdentifier: "com.example.Editor",
            applicationBundleURL: URL(fileURLWithPath: "/Applications/Editor.app"),
            isCurrentProcess: false,
            sidekickBundleIdentifier: sidekickBundleIdentifier,
            sidekickBuildCount: 2
        ))
        XCTAssertFalse(shouldExcludeSidekickFromAutoQuit(
            applicationBundleIdentifier: sidekickBundleIdentifier,
            applicationBundleURL: URL(fileURLWithPath: "/Applications Backup/Sidekick.app"),
            isCurrentProcess: true,
            sidekickBundleIdentifier: sidekickBundleIdentifier,
            sidekickBuildCount: 2
        ))
    }

    func testCurrentSidekickBuildIsExcludedOnlyWhenItIsTheOnlyBuildOpen() {
        let sidekickBundleIdentifier = "com.example.Sidekick"
        let developmentBundleURL = URL(fileURLWithPath: "/Users/example/Build/Sidekick.app")

        XCTAssertTrue(shouldExcludeSidekickFromAutoQuit(
            applicationBundleIdentifier: sidekickBundleIdentifier,
            applicationBundleURL: developmentBundleURL,
            isCurrentProcess: true,
            sidekickBundleIdentifier: sidekickBundleIdentifier,
            sidekickBuildCount: 1
        ))
        XCTAssertFalse(shouldExcludeSidekickFromAutoQuit(
            applicationBundleIdentifier: sidekickBundleIdentifier,
            applicationBundleURL: developmentBundleURL,
            isCurrentProcess: true,
            sidekickBundleIdentifier: sidekickBundleIdentifier,
            sidekickBuildCount: 2
        ))
    }

    func testAccessibilityModalDetectionUsesRolesWithoutEnglishPromptText() {
        XCTAssertTrue(MacAutoQuitPlatform.isBlockingModal(role: "AXSheet", subrole: ""))
        XCTAssertTrue(MacAutoQuitPlatform.isBlockingModal(role: "AXWindow", subrole: "AXDialog"))
        XCTAssertTrue(MacAutoQuitPlatform.isBlockingModal(role: "AXDialog", subrole: ""))
        XCTAssertFalse(MacAutoQuitPlatform.isBlockingModal(role: "AXButton", subrole: ""))
    }

    func testUnsupportedWindowSubroleMakesRoleAndSubroleInspectionIncomplete() {
        XCTAssertFalse(MacAutoQuitPlatform.roleAndSubroleInspectionIsComplete(
            roleError: .success,
            role: "AXWindow",
            subroleError: .attributeUnsupported
        ))
        XCTAssertTrue(MacAutoQuitPlatform.roleAndSubroleInspectionIsComplete(
            roleError: .success,
            role: "AXButton",
            subroleError: .attributeUnsupported
        ))
    }

    func testSystemApplicationProtectionCoversBundleIdentifiersAndSystemPaths() {
        XCTAssertTrue(MacAutoQuitPlatform.isSystemApplication(
            bundleIdentifier: "com.apple.systempreferences",
            bundleURL: nil
        ))
        XCTAssertTrue(MacAutoQuitPlatform.isSystemApplication(
            bundleIdentifier: "com.apple.Safari",
            bundleURL: nil
        ))
        XCTAssertTrue(MacAutoQuitPlatform.isSystemApplication(
            bundleIdentifier: "com.example.Notes",
            bundleURL: URL(fileURLWithPath: "/System/Applications/Notes.app")
        ))
        XCTAssertTrue(MacAutoQuitPlatform.isSystemApplication(
            bundleIdentifier: "com.example.Browser",
            bundleURL: URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        ))
        XCTAssertFalse(MacAutoQuitPlatform.isSystemApplication(
            bundleIdentifier: "com.example.Editor",
            bundleURL: URL(fileURLWithPath: "/Applications/Editor.app")
        ))
    }
    func testInteractionHandlerDeliversTheProcessCapturedBeforeActivationChanges() throws {
        let state = InteractionMonitorTestState()
        let handler = MacAutoQuitPlatform.interactionMonitorHandler(
            frontmostProcessIdentifier: { state.frontmostProcessIdentifier },
            onInteraction: { state.deliveredProcessIdentifiers.append($0) }
        )
        let event = try XCTUnwrap(NSEvent.otherEvent(
            with: .applicationDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 0,
            data1: 0,
            data2: 0
        ))

        handler(event)
        XCTAssertEqual(state.deliveredProcessIdentifiers, [101])

        state.frontmostProcessIdentifier = 202
        XCTAssertEqual(state.deliveredProcessIdentifiers, [101])
    }
    func testFailedProgressValueReadMakesInspectionIncomplete() {
        let progress = MacAutoQuitPlatform.progressState(
            valueError: .cannotComplete,
            value: NSNumber(value: 0),
            maximumError: .success,
            maximumValue: NSNumber(value: 1)
        )

        XCTAssertFalse(progress.inspectionComplete)
        XCTAssertFalse(progress.hasVisibleProgress)
    }

    func testFailedProgressMaximumReadMakesInspectionIncomplete() {
        let progress = MacAutoQuitPlatform.progressState(
            valueError: .success,
            value: NSNumber(value: 0),
            maximumError: .cannotComplete,
            maximumValue: NSNumber(value: 1)
        )

        XCTAssertFalse(progress.inspectionComplete)
        XCTAssertFalse(progress.hasVisibleProgress)
    }

    func testProgressStateReportsOngoingAndCompletedProgress() {
        let active = MacAutoQuitPlatform.progressState(
            valueError: .success,
            value: NSNumber(value: 1),
            maximumError: .success,
            maximumValue: NSNumber(value: 3)
        )
        let completed = MacAutoQuitPlatform.progressState(
            valueError: .success,
            value: NSNumber(value: 3),
            maximumError: .success,
            maximumValue: NSNumber(value: 3)
        )

        XCTAssertTrue(active.inspectionComplete)
        XCTAssertTrue(active.hasVisibleProgress)
        XCTAssertTrue(completed.inspectionComplete)
        XCTAssertFalse(completed.hasVisibleProgress)
    }
    func testFailedPlaybackLabelReadMakesTextInspectionIncomplete() {
        let text = MacAutoQuitPlatform.textInspection(
            labelReads: [
                (.cannotComplete, nil),
                (.noValue, nil),
                (.attributeUnsupported, nil)
            ],
            valueError: .noValue,
            value: nil
        )

        XCTAssertFalse(text.inspectionComplete)
    }

    func testOptionalTextAttributeAbsenceDoesNotMakeInspectionIncomplete() {
        let text = MacAutoQuitPlatform.textInspection(
            labelReads: [
                (.noValue, nil),
                (.attributeUnsupported, nil),
                (.success, NSString(string: "Now Playing"))
            ],
            valueError: .attributeUnsupported,
            value: nil
        )

        XCTAssertTrue(text.inspectionComplete)
        XCTAssertTrue(text.values.contains("Now Playing"))
    }
    func testCoreAudioUnavailableProcessListDoesNotMeanNoPlayback() {
        let inspection = AutoQuitCoreAudioInspector.classify(.unavailable)

        XCTAssertFalse(inspection.isPlaybackStateKnown(for: 101))
        XCTAssertTrue(inspection.activeProcessIdentifiers.isEmpty)
    }

    func testCoreAudioSuccessfulEmptyProcessListMeansNoPlayback() {
        let inspection = AutoQuitCoreAudioInspector.classify(.available([]))

        XCTAssertTrue(inspection.isPlaybackStateKnown(for: 101))
        XCTAssertFalse(inspection.activeProcessIdentifiers.contains(101))
    }

    func testCoreAudioPerProcessFailureLeavesOnlyThatProcessUnknown() {
        let inspection = AutoQuitCoreAudioInspector.classify(.available([
            .playbackState(101, isActive: true),
            .playbackStateUnavailable(202),
            .playbackState(303, isActive: false)
        ]))

        XCTAssertTrue(inspection.isPlaybackStateKnown(for: 101))
        XCTAssertTrue(inspection.activeProcessIdentifiers.contains(101))
        XCTAssertFalse(inspection.isPlaybackStateKnown(for: 202))
        XCTAssertTrue(inspection.isPlaybackStateKnown(for: 303))
    }

    func testCoreAudioUnknownProcessIdentifierMakesAllPlaybackUnknown() {
        let inspection = AutoQuitCoreAudioInspector.classify(.available([
            .processIdentifierUnavailable
        ]))

        XCTAssertFalse(inspection.isPlaybackStateKnown(for: 101))
        XCTAssertFalse(inspection.isPlaybackStateKnown(for: 202))
    }

    func testDefaultCoreAudioInspectorReadsSystemProcessList() {
        let inspection = AutoQuitCoreAudioInspector.inspect()

        XCTAssertTrue(inspection.isEnumerationComplete)
    }


}

@MainActor
private final class InteractionMonitorTestState {
    var frontmostProcessIdentifier: pid_t? = 101
    var deliveredProcessIdentifiers: [pid_t] = []
}
