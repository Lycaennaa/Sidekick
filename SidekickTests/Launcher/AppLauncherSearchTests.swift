import XCTest

final class AppLauncherSearchTests: XCTestCase {
    func testFuzzySubsequenceMatchesSkippedLettersAfterTextMatches() {
        let applications = [
            application("Visual Studio Code"),
            application("VSCodium"),
            application("Safari")
        ]

        let results = AppLauncherSearch.results(for: "vsc", in: applications)

        XCTAssertEqual(results.map(\.name), ["VSCodium", "Visual Studio Code"])
    }

    func testEqualTextScoresUseAlphabeticalOrder() {
        let applications = [
            application("Camera"),
            application("Calculator"),
            application("Safari")
        ]

        let results = AppLauncherSearch.results(for: "ca", in: applications)

        XCTAssertEqual(results.map(\.name), ["Calculator", "Camera"])
    }

    func testEmptyQueryAndNonMatchingNamesReturnNoResults() {
        let applications = [application("Finder"), application("Safari")]

        XCTAssertTrue(AppLauncherSearch.results(for: "  ", in: applications).isEmpty)
        XCTAssertTrue(AppLauncherSearch.results(for: "mail", in: applications).isEmpty)
    }

    private func application(_ name: String) -> AppLauncherApplication {
        AppLauncherApplication(
            url: URL(fileURLWithPath: "/Applications/\(name).app"),
            name: name,
            bundleIdentifier: "com.example.\(name.lowercased().replacingOccurrences(of: " ", with: ""))"
        )
    }
}
