import AppKit
import Darwin
import XCTest

@MainActor
final class FinderGatekeeperAlertTests: XCTestCase {
    func testMatcherRecognizesGatekeeperWarningForExactSelectedApp() {
        let warning = "“StreamNook.app” Not Opened. Apple could not verify "
            + "“StreamNook.app” is free of malware. Move to Trash Done"

        XCTAssertTrue(
            FinderOpenTrashAlertMatcher.matchesGatekeeperWarning(
                dialogText: warning,
                applicationNames: ["StreamNook.app"]
            )
        )
        XCTAssertFalse(
            FinderOpenTrashAlertMatcher.matchesGatekeeperWarning(
                dialogText: warning,
                applicationNames: ["StreamNook Pro.app"]
            )
        )
        XCTAssertFalse(
            FinderOpenTrashAlertMatcher.matchesGatekeeperWarning(
                dialogText: "StreamNook.app Not Opened. Move to Trash",
                applicationNames: ["StreamNook.app"]
            )
        )

        XCTAssertTrue(
            FinderOpenTrashAlertMatcher.matchesGatekeeperWarning(
                dialogText: "StreamNook.app Not Opened. Move to Trash Done",
                applicationNames: ["StreamNook.app"]
            )
        )
        XCTAssertEqual(
            FinderOpenTrashAlertMatcher.gatekeeperApplicationName(dialogText: warning),
            "StreamNook.app"
        )
    }

    func testDefaultLocatorFindsInstalledCalculatorByBundleFilename() async throws {
        let calculatorURL = try XCTUnwrap(
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.calculator")
        )
        let results = await GatekeeperApplicationLocator().locateApplications(
            named: calculatorURL.lastPathComponent
        )
        let applications = try XCTUnwrap(results)

        XCTAssertTrue(
            applications.contains {
                FinderRunningApplicationLookup.normalizedPath($0)
                    == FinderRunningApplicationLookup.normalizedPath(calculatorURL)
            }
        )
    }

    func testLocatorUsesRegisteredApplicationsWhenSpotlightFails() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let applicationURL = try makeApplicationBundle(in: root)
        let locator = GatekeeperApplicationLocator(
            spotlightLookup: { _ in nil },
            registeredApplicationsLookup: { [applicationURL] }
        )

        let results = await locator.locateApplications(named: applicationURL.lastPathComponent)

        XCTAssertEqual(
            results?.map { FinderRunningApplicationLookup.normalizedPath($0) },
            [FinderRunningApplicationLookup.normalizedPath(applicationURL)]
        )
    }

    func testProcessIdentityAcceptsAppleSignedFinderAndRejectsWrongIdentifier() throws {
        let finder = try XCTUnwrap(
            NSWorkspace.shared.runningApplications.first {
                $0.bundleIdentifier == "com.apple.finder" && !$0.isTerminated
            }
        )

        XCTAssertTrue(
            FinderGatekeeperProcessIdentity.isAppleSignedProcess(
                finder.processIdentifier,
                identifier: "com.apple.finder"
            )
        )
        XCTAssertFalse(
            FinderGatekeeperProcessIdentity.isAppleSignedProcess(
                NSRunningApplication.current.processIdentifier,
                identifier: "com.apple.coreservices.uiagent"
            )
        )
    }

    func testNativeAlertResponseMapsButtonsToGatekeeperActions() {
        XCTAssertEqual(
            FinderGatekeeperAlertPresenter.action(for: .alertFirstButtonReturn),
            .bypass
        )
        XCTAssertEqual(
            FinderGatekeeperAlertPresenter.action(for: .alertSecondButtonReturn),
            .moveToTrash
        )
        XCTAssertEqual(
            FinderGatekeeperAlertPresenter.action(for: .alertThirdButtonReturn),
            .done
        )
        XCTAssertEqual(
            FinderGatekeeperAlertPresenter.action(for: .cancel),
            .done
        )
    }

    func testCopyExplainsWhatTheWarningDoesAndDoesNotConfirm() {
        let copy = FinderGatekeeperAlertCopy(applicationName: "StreamNook")

        XCTAssertTrue(copy.title.contains("StreamNook"))
        XCTAssertTrue(copy.details.contains("doesn’t prove it’s safe"))
        XCTAssertTrue(copy.warning.contains("download quarantine flag"))
        XCTAssertTrue(copy.warning.contains("verified the download"))
    }

    func testDefaultRemoverUsesXattrCommandOnBundleAndLeavesSiblingUntouched() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let applicationURL = try makeApplicationBundle(in: root)
        let executableURL = applicationURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent("fixture")
        let siblingURL = root.appendingPathComponent("unrelated.txt")
        try Data("sibling".utf8).write(to: siblingURL)
        try setQuarantineAttribute(at: applicationURL)
        try setQuarantineAttribute(at: executableURL)
        try setQuarantineAttribute(at: siblingURL)
        let identity = try XCTUnwrap(FinderApplicationBundleIdentity.capture(at: applicationURL))

        try FinderGatekeeperQuarantineRemover().removeQuarantine(
            from: applicationURL,
            expecting: identity
        )

        XCTAssertLessThan(quarantineAttributeSize(at: applicationURL), 0)
        XCTAssertLessThan(quarantineAttributeSize(at: executableURL), 0)
        XCTAssertGreaterThan(quarantineAttributeSize(at: siblingURL), 0)
    }

    func testBypassRemovesQuarantineBeforeOpeningSelectedApp() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let applicationURL = try makeApplicationBundle(in: root)
        try setQuarantineAttribute(at: applicationURL)
        let opened = expectation(description: "app opened after its quarantine flag was removed")

        let controller = FinderGatekeeperAlertController(
            presentAlert: { copy, completion in
                XCTAssertTrue(copy.title.contains("Gatekeeper Fixture"))
                completion(.bypass)
            },
            openApplication: { url, completion in
                XCTAssertEqual(url, applicationURL)
                XCTAssertLessThan(self.quarantineAttributeSize(at: url), 0)
                completion(nil)
            },
            presentError: { message in
                XCTFail("Unexpected Gatekeeper action error: \(message)")
            },
            actionCompleted: { action, _ in
                XCTAssertEqual(action, .bypass)
                opened.fulfill()
            }
        )

        controller.handle(gatekeeperWarning(for: applicationURL))

        await fulfillment(of: [opened], timeout: 10)
    }

    func testMissingAXPathAutomaticallyLocatesMatchingAppBeforeBypass() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let applicationURL = try makeApplicationBundle(in: root)
        try setQuarantineAttribute(at: applicationURL)
        let opened = expectation(description: "located app opened after quarantine removal")
        let dialogText = "“Gatekeeper Fixture.app” Not Opened. Apple could not verify "
            + "“Gatekeeper Fixture.app” is free of malware. Move to Trash Done"

        let controller = FinderGatekeeperAlertController(
            presentAlert: { copy, completion in
                XCTAssertTrue(copy.warning.contains("one exact app match by name"))
                completion(.bypass)
            },
            openApplication: { url, completion in
                XCTAssertEqual(url, applicationURL)
                XCTAssertLessThan(self.quarantineAttributeSize(at: url), 0)
                completion(nil)
            },
            presentError: { message in
                XCTFail("Unexpected Gatekeeper action error: \(message)")
            },
            locateApplications: { bundleFileName async in
                XCTAssertEqual(bundleFileName, "Gatekeeper Fixture.app")
                return [applicationURL]
            },
            actionCompleted: { action, _ in
                XCTAssertEqual(action, .bypass)
                opened.fulfill()
            }
        )

        controller.handle(
            FinderGatekeeperWarning(
                applicationName: "Gatekeeper Fixture",
                dialogText: dialogText,
                applicationURL: nil
            )
        )

        await fulfillment(of: [opened], timeout: 10)
    }

    func testMissingAXPathRejectsAppThatDoesNotMatchGatekeeperName() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let otherApplicationURL = try makeApplicationBundle(in: root)
        try setQuarantineAttribute(at: otherApplicationURL)
        let dialogText = "“StreamNook.app” Not Opened. Apple could not verify "
            + "“StreamNook.app” is free of malware. Move to Trash Done"
        let errorPresented = expectation(description: "mismatched app was rejected")

        let controller = FinderGatekeeperAlertController(
            presentAlert: { _, _ in XCTFail("A mismatched app must not show action buttons.") },
            openApplication: { _, _ in XCTFail("A mismatched app must not open.") },
            presentError: { message in
                XCTAssertTrue(message.contains("one exact matching app"))
                errorPresented.fulfill()
            },
            locateApplications: { bundleFileName async in
                XCTAssertEqual(bundleFileName, "StreamNook.app")
                return [otherApplicationURL]
            }
        )

        controller.handle(
            FinderGatekeeperWarning(
                applicationName: "StreamNook",
                dialogText: dialogText,
                applicationURL: nil
            )
        )

        await fulfillment(of: [errorPresented], timeout: 10)
        XCTAssertGreaterThan(quarantineAttributeSize(at: otherApplicationURL), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherApplicationURL.path))
    }

    func testMissingAXPathLeavesDuplicateNameMatchesUntouched() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstRoot = root.appendingPathComponent("first", isDirectory: true)
        let secondRoot = root.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let firstApplicationURL = try makeApplicationBundle(in: firstRoot)
        let secondApplicationURL = try makeApplicationBundle(in: secondRoot)
        try setQuarantineAttribute(at: firstApplicationURL)
        try setQuarantineAttribute(at: secondApplicationURL)
        let dialogText = "“Gatekeeper Fixture.app” Not Opened. Apple could not verify "
            + "“Gatekeeper Fixture.app” is free of malware. Move to Trash Done"
        let errorPresented = expectation(description: "duplicate matches were rejected")

        let controller = FinderGatekeeperAlertController(
            presentAlert: { _, _ in XCTFail("Ambiguous apps must not show action buttons.") },
            presentError: { message in
                XCTAssertTrue(message.contains("one exact matching app"))
                errorPresented.fulfill()
            },
            locateApplications: { bundleFileName async in
                XCTAssertEqual(bundleFileName, "Gatekeeper Fixture.app")
                return [firstApplicationURL, secondApplicationURL]
            }
        )

        controller.handle(
            FinderGatekeeperWarning(
                applicationName: "Gatekeeper Fixture",
                dialogText: dialogText,
                applicationURL: nil
            )
        )

        await fulfillment(of: [errorPresented], timeout: 10)
        XCTAssertGreaterThan(quarantineAttributeSize(at: firstApplicationURL), 0)
        XCTAssertGreaterThan(quarantineAttributeSize(at: secondApplicationURL), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstApplicationURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondApplicationURL.path))
    }

    func testMoveToTrashButtonUsesCurrentSelectedBundle() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let applicationURL = try makeApplicationBundle(in: root)
        var trashedURL: URL?
        defer {
            if let trashedURL {
                try? FileManager.default.removeItem(at: trashedURL)
            }
        }

        let controller = FinderGatekeeperAlertController(
            presentAlert: { _, completion in completion(.moveToTrash) },
            presentError: { message in XCTFail("Unexpected Trash error: \(message)") },
            actionCompleted: { action, destination in
                XCTAssertEqual(action, .moveToTrash)
                trashedURL = destination
            }
        )
        controller.handle(gatekeeperWarning(for: applicationURL))

        XCTAssertFalse(FileManager.default.fileExists(atPath: applicationURL.path))
        XCTAssertNotNil(trashedURL)
        if let trashedURL {
            XCTAssertTrue(FileManager.default.fileExists(atPath: trashedURL.path))
        }
    }

    func testReplacementDuringQuarantineRemovalIsNotOpenedOrModified() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let applicationURL = try makeApplicationBundle(in: root)
        let heldApplicationURL = root.appendingPathComponent("Original.app", isDirectory: true)
        try setQuarantineAttribute(at: applicationURL)
        let removalStarted = expectation(description: "quarantine removal started")
        let allowRemovalToFinish = DispatchSemaphore(value: 0)
        let changedAppReported = expectation(description: "replacement app was left untouched")

        let controller = FinderGatekeeperAlertController(
            presentAlert: { _, completion in completion(.bypass) },
            removeQuarantine: { _, _ in
                removalStarted.fulfill()
                allowRemovalToFinish.wait()
            },
            openApplication: { _, _ in
                XCTFail("Sidekick must not open the replacement app.")
            },
            presentError: { message in
                XCTAssertTrue(message.contains("changed"))
                changedAppReported.fulfill()
            }
        )
        controller.handle(gatekeeperWarning(for: applicationURL))
        await fulfillment(of: [removalStarted], timeout: 10)

        try FileManager.default.moveItem(at: applicationURL, to: heldApplicationURL)
        _ = try makeApplicationBundle(in: root, named: "Gatekeeper Fixture.app")
        try setQuarantineAttribute(at: applicationURL)
        allowRemovalToFinish.signal()

        await fulfillment(of: [changedAppReported], timeout: 10)
        XCTAssertGreaterThan(quarantineAttributeSize(at: applicationURL), 0)
    }

    private func gatekeeperWarning(for applicationURL: URL) -> FinderGatekeeperWarning {
        let bundleFileName = applicationURL.lastPathComponent
        let applicationName = applicationURL.deletingPathExtension().lastPathComponent
        let dialogText = "“\(bundleFileName)” Not Opened. Apple could not verify "
            + "“\(bundleFileName)” is free of malware. Move to Trash Done"
        return FinderGatekeeperWarning(
            applicationName: applicationName,
            dialogText: dialogText,
            applicationURL: applicationURL
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let workspaceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = workspaceRoot
            .appendingPathComponent("build/test-tmp/Gatekeeper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeApplicationBundle(
        in root: URL,
        named name: String = "Gatekeeper Fixture.app"
    ) throws -> URL {
        let applicationURL = root.appendingPathComponent(name, isDirectory: true)
        let executableDirectory = applicationURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(
            at: executableDirectory,
            withIntermediateDirectories: true
        )

        let executableURL = executableDirectory.appendingPathComponent("fixture")
        try Data("fixture executable".utf8).write(to: executableURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executableURL.path
        )

        let info: [String: String] = [
            "CFBundleExecutable": "fixture",
            "CFBundleIdentifier": "com.example.gatekeeper-fixture",
            "CFBundleName": "Gatekeeper Fixture",
            "CFBundlePackageType": "APPL"
        ]
        let plist = try PropertyListSerialization.data(
            fromPropertyList: info,
            format: .xml,
            options: 0
        )
        try plist.write(to: applicationURL.appendingPathComponent("Contents/Info.plist"))
        return applicationURL
    }

    private func setQuarantineAttribute(at url: URL) throws {
        let attributeName = "com.apple.quarantine"
        let value = Data("0081;65f0;Safari;".utf8)
        let result = url.path.withCString { path in
            attributeName.withCString { name in
                value.withUnsafeBytes { bytes in
                    setxattr(path, name, bytes.baseAddress, bytes.count, 0, 0)
                }
            }
        }
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func quarantineAttributeSize(at url: URL) -> Int {
        let attributeName = "com.apple.quarantine"
        return url.path.withCString { path in
            attributeName.withCString { name in
                getxattr(path, name, nil, 0, 0, 0)
            }
        }
    }
}