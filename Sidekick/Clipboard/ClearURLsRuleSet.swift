import Foundation

enum ClearURLsRuleSetError: Error {
    case bundledResourceNotFound
    case invalidJSON
    case invalidPattern(provider: String, field: String, pattern: String)
}

private enum ClearURLsRuleSetDefinitionCodingKeys: String, CodingKey {
    case urlPattern
    case completeProvider
    case rules
    case referralMarketing
    case rawRules
    case exceptions
    case redirections
    case forceRedirection
}

nonisolated struct ClearURLsRuleSet: Sendable {
    nonisolated struct Provider: Sendable {
        let name: String
        let urlPattern: NSRegularExpression
        let completeProvider: Bool
        let rules: [NSRegularExpression]
        let referralMarketing: [NSRegularExpression]
        let rawRules: [NSRegularExpression]
        let exceptions: [NSRegularExpression]
        let redirections: [NSRegularExpression]
        let forceRedirection: Bool
        let patternLength: Int
        /// Literal host substring required by `urlPattern`, lowercased
        /// (e.g. "amazon" from
        /// `^https?:\/\/(?:[a-z0-9-]+\.)*?amazon(?:\.[a-z]{2,}){1,}`).
        /// A matching URL's host always contains it, so the caller can
        /// skip the regex for hosts that lack it. `nil` when no literal
        /// run can be extracted safely, in which case the caller falls
        /// back to the regex test.
        let hostGate: String?
        init(name: String, definition: Definition) throws {
            self.name = name
            do {
                urlPattern = try NSRegularExpression(
                    pattern: definition.urlPattern,
                    options: [.caseInsensitive]
                )
            } catch {
                throw ClearURLsRuleSetError.invalidPattern(
                    provider: name,
                    field: "urlPattern",
                    pattern: definition.urlPattern
                )
            }
            completeProvider = definition.completeProvider
            rules = try Self.compile(
                definition.rules,
                provider: name,
                field: "rules"
            )
            referralMarketing = try Self.compile(
                definition.referralMarketing,
                provider: name,
                field: "referralMarketing"
            )
            rawRules = try Self.compile(
                definition.rawRules,
                provider: name,
                field: "rawRules"
            )
            exceptions = try Self.compile(
                definition.exceptions,
                provider: name,
                field: "exceptions"
            )
            redirections = try Self.compile(
                definition.redirections,
                provider: name,
                field: "redirections"
            )
            forceRedirection = definition.forceRedirection
            patternLength = definition.urlPattern.count
            hostGate = Self.extractHostGate(from: definition.urlPattern)
        }

        // Extracts a literal host substring a matching URL's host must
        // contain. Handles the shapes in the bundled corpus: optional
        // `^`, a scheme with escaped or plain slashes, zero or more
        // optional subdomain groups `(?:...)*?` / `+?` / `?`, then a
        // literal run (letters, digits, hyphens, `\.` dots). Anything
        // else returns nil so the caller keeps using the regex — a
        // wrong gate would drop providers.
        private static func extractHostGate(from pattern: String) -> String? {
            var rest = pattern
            if rest.hasPrefix("^") { rest.removeFirst() }
            // Scheme: letters, a colon, then at least one `/` or `\/`.
            var index = rest.startIndex
            while index < rest.endIndex, rest[index].isLetter {
                index = rest.index(after: index)
            }
            if index < rest.endIndex, rest[index] == "?" {
                index = rest.index(after: index)
            }
            guard index < rest.endIndex, rest[index] == ":" else { return nil }
            index = rest.index(after: index)
            var slashes = 0
            while index < rest.endIndex {
                if rest[index] == "\\" {
                    let next = rest.index(after: index)
                    guard next < rest.endIndex, rest[next] == "/" else { return nil }
                    index = rest.index(after: next)
                    slashes += 1
                } else if rest[index] == "/" {
                    index = rest.index(after: index)
                    slashes += 1
                } else {
                    break
                }
            }
            guard slashes >= 1 else { return nil }
            rest = String(rest[index...])
            // Skip optional subdomain groups: (?:...)*? / +? / ?
            while rest.hasPrefix("(?:") {
                var depth = 0
                var cursor = rest.startIndex
                var closed = false
                while cursor < rest.endIndex {
                    if rest[cursor] == "\\" {
                        cursor = rest.index(after: rest.index(after: cursor))
                        continue
                    }
                    if rest[cursor] == "(" { depth += 1 }
                    if rest[cursor] == ")" {
                        depth -= 1
                        if depth == 0 { closed = true; break }
                    }
                    cursor = rest.index(after: cursor)
                }
                guard closed else { return nil }
                rest = String(rest[rest.index(after: cursor)...])
                if rest.hasPrefix("*") || rest.hasPrefix("+") || rest.hasPrefix("?") {
                    rest.removeFirst()
                    if rest.hasPrefix("?") { rest.removeFirst() }
                }
            }
            // Take the mandatory literal run: letters, digits, hyphens,
            // where `\.` counts as a literal dot. Any other escape
            // (\d, \w, ...) means the run is not a plain literal.
            var host = ""
            var iterator = rest.makeIterator()
            while let character = iterator.next() {
                if character == "\\" {
                    guard let escaped = iterator.next(), escaped == "." else { return nil }
                    host.append(".")
                } else if character.isLetter || character.isNumber || character == "." || character == "-" {
                    host.append(character)
                } else {
                    break
                }
            }
            guard !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix("."),
                  !host.contains("..") else { return nil }
            return host.lowercased()
        }

        private static func compile(
            _ patterns: [String],
            provider: String,
            field: String
        ) throws -> [NSRegularExpression] {
            try patterns.map { pattern in
                do {
                    return try NSRegularExpression(
                        pattern: pattern,
                        options: [.caseInsensitive]
                    )
                } catch {
                    throw ClearURLsRuleSetError.invalidPattern(
                        provider: provider,
                        field: field,
                        pattern: pattern
                    )
                }
            }
        }
    }

    private struct Source: Decodable {
        let providers: [String: Definition]
    }

    struct Definition: Decodable {
        let urlPattern: String
        let completeProvider: Bool
        let rules: [String]
        let referralMarketing: [String]
        let rawRules: [String]
        let exceptions: [String]
        let redirections: [String]
        let forceRedirection: Bool

        init(from decoder: Decoder) throws {
            let container = try decoder.container(
                keyedBy: ClearURLsRuleSetDefinitionCodingKeys.self
            )
            urlPattern = try container.decode(String.self, forKey: .urlPattern)
            completeProvider = try container.decodeIfPresent(
                Bool.self,
                forKey: .completeProvider
            ) ?? false
            rules = try container.decodeIfPresent([String].self, forKey: .rules) ?? []
            referralMarketing = try container.decodeIfPresent(
                [String].self,
                forKey: .referralMarketing
            ) ?? []
            rawRules = try container.decodeIfPresent([String].self, forKey: .rawRules) ?? []
            exceptions = try container.decodeIfPresent([String].self, forKey: .exceptions) ?? []
            redirections = try container.decodeIfPresent([String].self, forKey: .redirections) ?? []
            forceRedirection = try container.decodeIfPresent(
                Bool.self,
                forKey: .forceRedirection
            ) ?? false
        }

    }

    let providers: [Provider]
    let globalProvider: Provider?

    init(data: Data) throws {
        let source: Source
        do {
            source = try JSONDecoder().decode(Source.self, from: data)
        } catch {
            throw ClearURLsRuleSetError.invalidJSON
        }

        var providers: [Provider] = []
        var globalProvider: Provider?
        for name in source.providers.keys.sorted() {
            guard let definition = source.providers[name] else { continue }
            let provider = try Provider(name: name, definition: definition)
            if name == "globalRules" {
                globalProvider = provider
            } else {
                providers.append(provider)
            }
        }
        self.providers = providers
        self.globalProvider = globalProvider
    }

    static func loadBundled(from bundle: Bundle = .main) async throws -> Self {
        // Bundle URL resolution is cheap and stays here; the file read,
        // decode, and ~900 regex compilations all run off the main
        // actor so launch is not blocked by any of them.
        let url = bundle.url(forResource: "data.min", withExtension: "json")
            ?? bundle.url(forResource: "data.min", withExtension: "json", subdirectory: "Resources")
        guard let url else { throw ClearURLsRuleSetError.bundledResourceNotFound }
        // Detached is intentional: pure file/parse work over a URL with
        // no actor or task-local relationship; the result is awaited
        // here and the immutable Sendable rule set crosses back safely.
        return try await Task.detached(priority: .userInitiated) {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw ClearURLsRuleSetError.invalidJSON
            }
            return try Self(data: data)
        }.value
    }
}
