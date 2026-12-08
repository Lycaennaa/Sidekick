import AppKit
import Foundation

enum BrowserFamily: String, CaseIterable {
    case safari
    case chrome
    case edge
    case brave
    case braveOrigin
    case vivaldi
    case chromium
    case opera
    case firefox
    case mullvad
    case zen
    case libreWolf
    case comet
    case helium
    case thorium
    case wavebox
    case arc

    var privateArguments: [String]? {
        switch self {
        case .chrome, .brave, .braveOrigin, .vivaldi, .chromium, .comet, .helium, .thorium, .wavebox:
            ["--incognito"]
        case .edge:
            ["--inprivate"]
        case .opera:
            ["--private"]
        case .firefox, .zen, .libreWolf, .mullvad:
            ["--private-window"]
        case .safari, .arc:
            nil
        }
    }

    var displayLabel: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Chrome"
        case .edge: "Edge"
        case .brave: "Brave"
        case .braveOrigin: "Brave Origin"
        case .vivaldi: "Vivaldi"
        case .chromium: "Chromium"
        case .opera: "Opera"
        case .firefox: "Firefox"
        case .mullvad: "Mullvad Browser"
        case .zen: "Zen"
        case .libreWolf: "LibreWolf"
        case .comet: "Comet"
        case .helium: "Helium"
        case .thorium: "Thorium"
        case .wavebox: "Wavebox"
        case .arc: "Arc"
        }
    }
}

struct BrowserApplication: Hashable {
    enum Destination: Hashable {
        case browser
        case privateWindow
    }

    let applicationURL: URL
    let bundleIdentifier: String
    let name: String
    let family: BrowserFamily
    let privateArguments: [String]?

    var destinations: [BrowserDestination] {
        var choices = [BrowserDestination(browser: self, destination: .browser)]
        if privateArguments != nil {
            choices.append(BrowserDestination(browser: self, destination: .privateWindow))
        }
        return choices
    }
}

struct BrowserDestination: Hashable {
    let browser: BrowserApplication
    let destination: BrowserApplication.Destination

    var title: String {
        switch destination {
        case .browser:
            "Default"
        case .privateWindow:
            "Private"
        }
    }

    var launchArguments: [String] {
        switch destination {
        case .browser:
            []
        case .privateWindow:
            browser.privateArguments ?? []
        }
    }

    var requiresNewApplicationInstance: Bool {
        !launchArguments.isEmpty
    }
}

@MainActor
final class BrowserCatalog {
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    func discover() -> [BrowserApplication] {
        guard let sampleURL = URL(string: "https://sidekick.invalid") else { return [] }
        var seenPaths = Set<String>()
        var seenBundleIdentifiers = Set<String>()
        return workspace.urlsForApplications(toOpen: sampleURL)
            .sorted {
                let nameOrder = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                return nameOrder == .orderedSame
                    ? $0.path.localizedStandardCompare($1.path) == .orderedAscending
                    : nameOrder == .orderedAscending
            }
            .compactMap { applicationURL in
                let path = applicationURL.standardizedFileURL.path
                guard seenPaths.insert(path).inserted,
                      let bundle = Bundle(url: applicationURL),
                      let bundleIdentifier = bundle.bundleIdentifier else {
                    return nil
                }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? applicationURL.deletingPathExtension().lastPathComponent
                guard let definition = Self.definition(
                    bundleIdentifier: bundleIdentifier,
                    displayName: name
                ), seenBundleIdentifiers.insert(bundleIdentifier.lowercased()).inserted else {
                    return nil
                }
                return BrowserApplication(
                    applicationURL: applicationURL,
                    bundleIdentifier: bundleIdentifier,
                    name: Self.displayName(
                        for: name,
                        family: definition.family,
                        bundleIdentifier: bundleIdentifier
                    ),
                    family: definition.family,
                    privateArguments: definition.privateArguments
                )
            }
    }

    struct Definition {
        let family: BrowserFamily
        let privateArguments: [String]?
    }

    static func displayName(
        for name: String,
        family: BrowserFamily,
        bundleIdentifier: String
    ) -> String {
        if family == .braveOrigin {
            return name.localizedCaseInsensitiveContains("origin") ? name : "Brave Origin"
        }
        guard family == .brave else { return name }

        let identifier = bundleIdentifier.lowercased()
        let channel: String?
        if identifier.contains("nightly") {
            channel = "Nightly"
        } else if identifier.contains("beta") {
            channel = "Beta"
        } else if identifier.contains("dev") {
            channel = "Dev"
        } else {
            channel = nil
        }
        guard let channel,
              !name.localizedCaseInsensitiveContains(channel) else {
            return name
        }
        return "\(name) \(channel)"
    }

    static func definition(
        bundleIdentifier: String,
        displayName: String
    ) -> Definition? {
        let identifier = bundleIdentifier.lowercased()
        let name = displayName.lowercased()

        if identifier.hasPrefix("com.apple.safari") || name.contains("safari") {
            return Definition(family: .safari, privateArguments: nil)
        }
        if identifier.hasPrefix("com.google.chrome") || name.contains("google chrome") {
            return Definition(
                family: .chrome,
                privateArguments: BrowserFamily.chrome.privateArguments
            )
        }
        if identifier.hasPrefix("com.microsoft.edgemac") || name.contains("microsoft edge") {
            return Definition(
                family: .edge,
                privateArguments: BrowserFamily.edge.privateArguments
            )
        }
        if identifier.hasPrefix("com.brave.browser") || name.contains("brave origin") {
            let isOrigin = identifier.contains("origin") || name.contains("brave origin")
            let family: BrowserFamily = isOrigin ? .braveOrigin : .brave
            return Definition(family: family, privateArguments: family.privateArguments)
        }
        if identifier.hasPrefix("com.vivaldi.vivaldi") || name.contains("vivaldi") {
            return Definition(
                family: .vivaldi,
                privateArguments: BrowserFamily.vivaldi.privateArguments
            )
        }
        if identifier.hasPrefix("com.operasoftware.opera") || name.contains("opera") {
            return Definition(
                family: .opera,
                privateArguments: BrowserFamily.opera.privateArguments
            )
        }
        if identifier.hasPrefix("org.chromium.chromium") || name == "chromium" {
            return Definition(
                family: .chromium,
                privateArguments: BrowserFamily.chromium.privateArguments
            )
        }
        if identifier.contains("comet") || name == "comet" {
            return Definition(family: .comet, privateArguments: BrowserFamily.comet.privateArguments)
        }
        if identifier.contains("helium") || name == "helium" {
            return Definition(family: .helium, privateArguments: BrowserFamily.helium.privateArguments)
        }
        if identifier.contains("thorium") || name == "thorium" {
            return Definition(family: .thorium, privateArguments: BrowserFamily.thorium.privateArguments)
        }
        if identifier.contains("wavebox") || name.contains("wavebox") {
            return Definition(family: .wavebox, privateArguments: BrowserFamily.wavebox.privateArguments)
        }
        if identifier.contains("mullvad") || name.contains("mullvad browser") {
            return Definition(family: .mullvad, privateArguments: BrowserFamily.mullvad.privateArguments)
        }
        if identifier.contains("librewolf") || name.contains("librewolf") {
            return Definition(family: .libreWolf, privateArguments: BrowserFamily.libreWolf.privateArguments)
        }
        if identifier.contains("zen-browser") || name.contains("zen browser") {
            return Definition(family: .zen, privateArguments: BrowserFamily.zen.privateArguments)
        }
        if identifier.contains("firefox") || identifier.contains("mozilla.nightly") || name.contains("firefox") {
            return Definition(family: .firefox, privateArguments: BrowserFamily.firefox.privateArguments)
        }
        if identifier.contains("arc") || name == "arc" {
            return Definition(family: .arc, privateArguments: nil)
        }
        return nil
    }
}
