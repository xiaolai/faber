import Foundation

/// Parsed concrete host entry from `~/.ssh/config`.
/// Never reads or exposes `IdentityFile`, `CertificateFile`, private keys, or `.env` values.
public struct SSHConfigHostEntry: Codable, Equatable, Hashable, Sendable {
    public let alias: String
    public let hostName: String?
    public let user: String?
    public let port: Int?
    public let proxyJump: String?

    public init(
        alias: String,
        hostName: String? = nil,
        user: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil
    ) {
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.proxyJump = proxyJump
    }
}

/// Non-intrusive parser for OpenSSH client config host aliases.
/// - Skips wildcard / negated patterns (`*`, `?`, `!`).
/// - Skips `Match` blocks entirely.
/// - Never reads `IdentityFile`, `CertificateFile`, or any private key material.
/// - Does not follow `Include` directives outside the supplied file.
public enum SSHConfigParser: Sendable {
    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh", isDirectory: true)
            .appendingPathComponent("config", isDirectory: false)
    }

    public static func parseFile(at url: URL = defaultConfigURL) -> [SSHConfigHostEntry] {
        guard FileManager.default.isReadableFile(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }
        return parse(content: text)
    }

    public static func parse(content: String) -> [SSHConfigHostEntry] {
        struct Builder {
            var alias: String
            var hostName: String?
            var user: String?
            var port: Int?
            var proxyJump: String?
        }

        var active: [Builder] = []
        var completed: [SSHConfigHostEntry] = []
        var insideMatchBlock = false

        func flushActive() {
            for item in active {
                completed.append(SSHConfigHostEntry(
                    alias: item.alias,
                    hostName: item.hostName,
                    user: item.user,
                    port: item.port,
                    proxyJump: item.proxyJump
                ))
            }
            active.removeAll(keepingCapacity: false)
        }

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = stripComment(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let (rawKey, rawValue) = splitDirective(line) else { continue }
            let key = rawKey.lowercased()
            let value = unquote(rawValue)

            if key == "match" {
                flushActive()
                insideMatchBlock = true
                continue
            }

            if key == "host" {
                flushActive()
                insideMatchBlock = false
                let tokens = splitWhitespaceRespectingQuotes(rawValue)
                for token in tokens {
                    let candidate = unquote(token).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard isConcreteAlias(candidate) else { continue }
                    active.append(Builder(alias: candidate))
                }
                continue
            }

            guard !insideMatchBlock, !active.isEmpty else { continue }

            switch key {
            case "hostname":
                if isSafeValue(value) {
                    for i in active.indices where active[i].hostName == nil {
                        active[i].hostName = value
                    }
                }
            case "user":
                if isSafeValue(value) {
                    for i in active.indices where active[i].user == nil {
                        active[i].user = value
                    }
                }
            case "port":
                if let port = Int(value), (1...65535).contains(port) {
                    for i in active.indices where active[i].port == nil {
                        active[i].port = port
                    }
                }
            case "proxyjump":
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.lowercased() != "none", isSafeValue(trimmed) {
                    for i in active.indices where active[i].proxyJump == nil {
                        active[i].proxyJump = trimmed
                    }
                }
            case "identityfile", "certificatefile", "identityagent", "pkcs11provider", "securitykeyprovider":
                // Intentionally ignored: never inspect, store, or emit private key paths.
                continue
            default:
                continue
            }
        }

        flushActive()

        var seen = Set<String>()
        return completed.filter { entry in
            seen.insert(entry.alias.lowercased()).inserted
        }
    }

    private static func isConcreteAlias(_ alias: String) -> Bool {
        guard !alias.isEmpty,
              !alias.hasPrefix("-"),
              !alias.contains("*"),
              !alias.contains("?"),
              !alias.contains("!") else {
            return false
        }
        return (try? RuntimeInputSanitizer.validateRemoteHost(alias)) != nil
    }

    private static func isSafeValue(_ value: String) -> Bool {
        !value.isEmpty
            && !value.hasPrefix("-")
            && !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    }

    private static func stripComment(_ line: String) -> String {
        var inQuotes = false
        var out = ""
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "#" && !inQuotes {
                break
            }
            out.append(ch)
        }
        return out
    }

    private static func splitDirective(_ line: String) -> (String, String)? {
        var idx = line.startIndex
        while idx < line.endIndex && !line[idx].isWhitespace && line[idx] != "=" {
            idx = line.index(after: idx)
        }
        let key = String(line[..<idx])
        guard !key.isEmpty else { return nil }
        var restStart = idx
        while restStart < line.endIndex && (line[restStart].isWhitespace || line[restStart] == "=") {
            restStart = line.index(after: restStart)
        }
        let value = String(line[restStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return (key, value)
    }

    private static func splitWhitespaceRespectingQuotes(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in text {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func unquote(_ value: String) -> String {
        if value.count >= 2 && value.hasPrefix("\"") && value.hasSuffix("\"") {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
