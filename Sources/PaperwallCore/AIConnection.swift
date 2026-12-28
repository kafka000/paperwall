import Foundation

/// What a connected AI app may do.
public enum AIPermission: String, Sendable, CaseIterable { case off, read, full }

/// An AI app on this Mac that Paperwall can add itself to.
public enum AIApp: String, Sendable, CaseIterable, Identifiable {
    case claudeCode, claudeDesktop, cursor, codex, gemini
    public var id: Self { self }

    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude"
        case .cursor: "Cursor"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        }
    }

    public var bundleID: String? {
        switch self {
        case .claudeCode, .gemini: nil
        case .claudeDesktop: "com.anthropic.claudefordesktop"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .codex: "com.openai.codex"
        }
    }

    /// The settings file that lists the app's MCP servers.
    func settings(in home: URL) -> URL {
        switch self {
        case .claudeCode: home.appending(path: ".claude.json")
        case .claudeDesktop: home.appending(path: "Library/Application Support/Claude/claude_desktop_config.json")
        case .cursor: home.appending(path: ".cursor/mcp.json")
        case .codex: home.appending(path: ".codex/config.toml")
        case .gemini: home.appending(path: ".gemini/settings.json")
        }
    }
}

/// Adds Paperwall to other apps' settings and takes it out again. Everything else in those files is kept,
/// and the previous version is saved next to the file before each change.
public struct AIConnector: Sendable {
    public let home: URL
    /// The MCP server inside the app.
    public let server: String
    static let key = "paperwall"

    public init(home: URL = .homeDirectory, server: String) {
        self.home = home
        self.server = server
    }

    public func hasSettings(_ app: AIApp) -> Bool {
        let file = app.settings(in: home)
        return exists(file) || (app != .claudeCode && exists(file.deletingLastPathComponent()))
    }

    public func permission(_ app: AIApp) -> AIPermission {
        let file = app.settings(in: home)
        let arguments: [String]?
        if app == .codex {
            guard let block = Self.block(in: (try? String(contentsOf: file, encoding: .utf8)) ?? "") else { return .off }
            arguments = block.text.contains("--read-only") ? ["--read-only"] : []
        } else {
            guard let settings = try? Self.object(at: file), let entry = (settings["mcpServers"] as? [String: Any])?[Self.key] as? [String: Any] else { return .off }
            arguments = entry["args"] as? [String]
        }
        return arguments?.contains("--read-only") == true ? .read : .full
    }

    public func set(_ permission: AIPermission, for app: AIApp) throws {
        let file = app.settings(in: home)
        let arguments = permission == .read ? ["--read-only"] : []
        if app == .codex {
            var text = exists(file) ? try String(contentsOf: file, encoding: .utf8) : ""
            if let block = Self.block(in: text) { text.removeSubrange(block.range) }
            if permission != .off {
                if !text.isEmpty { text = text.trimmingCharacters(in: .newlines) + "\n\n" }
                text += "[mcp_servers.\(Self.key)]\ncommand = \(Self.quoted(server))\nargs = [\(arguments.map(Self.quoted).joined(separator: ", "))]\n"
            }
            return try save(Data(text.utf8), to: file)
        }
        var settings = exists(file) ? try Self.object(at: file) : [:]
        var servers = settings["mcpServers"] as? [String: Any] ?? [:]
        servers[Self.key] = permission == .off ? nil : (app == .claudeCode ? ["type": "stdio"] : [:]).merging(["command": server, "args": arguments]) { $1 }
        settings["mcpServers"] = servers
        try save(JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), to: file)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    private static func object(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DatabaseError(message: String(localized: "\(url.lastPathComponent) has a formatting error, so Paperwall left it alone. Fix the file and try again."))
        }
        return object
    }

    private func save(_ data: Data, to file: URL) throws {
        // Follow links, so settings kept in a dotfiles folder stay linked.
        let target = file.resolvingSymlinksInPath()
        let files = FileManager.default
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var mode: Any = 0o600
        if exists(target) {
            mode = try files.attributesOfItem(atPath: target.path(percentEncoded: false))[.posixPermissions] ?? mode
            let backup = target.appendingPathExtension("paperwall-backup")
            try? files.removeItem(at: backup)
            try files.copyItem(at: target, to: backup)
        }
        try data.write(to: target, options: .atomic)
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path(percentEncoded: false))
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }

    /// Our table in a TOML file, up to the next table that isn't part of it.
    static func block(in text: String) -> (range: Range<String.Index>, text: Substring)? {
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let end = text[index...].firstIndex(of: "\n").map { text.index(after: $0) } ?? text.endIndex
            let line = text[index..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") {
                let isOurs = line.hasPrefix("[mcp_servers.\(key)]") || line.hasPrefix("[mcp_servers.\(key).")
                if isOurs { start = start ?? index } else if let start { return (start..<index, text[start..<index]) }
            }
            index = end
        }
        return start.map { ($0..<text.endIndex, text[$0...]) }
    }
}
