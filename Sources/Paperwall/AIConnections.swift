import AppKit
import Observation
import PaperwallCore
import SwiftUI

/// The AI apps found on this Mac and what each may do with the library.
@MainActor
@Observable
final class AIConnections {
    struct Entry: Identifiable {
        let app: AIApp
        /// nil for command-line tools.
        let location: URL?
        var permission: AIPermission
        var isChanging = false
        var needsRestart = false
        var id: AIApp { app }
    }

    private(set) var entries: [Entry] = []
    /// Cindy keeps its own list and has no settings file for other apps, so it's connected by address.
    private(set) var cindy: URL?
    /// Names of the apps that weren't found.
    private(set) var missing: [String] = []
    var problem: String?
    @ObservationIgnored private let connector = AIConnector(
        home: ProcessInfo.processInfo.environment["PAPERWALL_AI_HOME"].map { URL(filePath: $0) } ?? .homeDirectory, server: AIAccess.server)

    var isConnected: Bool { entries.contains { $0.permission != .off } }

    /// Other apps save the path to the server, so it has to be a lasting one.
    var isInstalled: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path(percentEncoded: false)
        return !path.hasPrefix("/Volumes/") && !path.contains("/AppTranslocation/")
    }

    func refresh() {
        entries = AIApp.allCases.compactMap { app in
            let location = app.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            guard location != nil || connector.hasSettings(app) else { return nil }
            let old = entries.first { $0.app == app }
            return Entry(app: app, location: location, permission: connector.permission(app), needsRestart: old?.needsRestart ?? false)
        }
        cindy = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.xd.cindy")
        missing = AIApp.allCases.filter { app in !entries.contains { $0.app == app } }.map(\.name) + (cindy == nil ? ["Cindy"] : [])
    }

    func set(_ permission: AIPermission, for app: AIApp) {
        guard let index = entries.firstIndex(where: { $0.app == app }), entries[index].permission != permission else { return }
        entries[index].permission = permission
        entries[index].isChanging = true
        let connector = connector
        Task {
            do {
                // Claude Code rewrites its settings while it runs, so its own command makes the change when possible.
                let isDone = app == .claudeCode ? await Self.claude(permission, connector) : false
                if !isDone {
                    try await Task.detached { try connector.set(permission, for: app) }.value
                }
            } catch { problem = error.localizedDescription }
            refresh()
            if let index = entries.firstIndex(where: { $0.app == app }) { entries[index].needsRestart = true }
        }
    }

    /// Returns whether the `claude` command took the change.
    @concurrent
    private static func claude(_ permission: AIPermission, _ connector: AIConnector) async -> Bool {
        guard connector.home == .homeDirectory else { return false }
        let add = "claude mcp add --scope user paperwall -- \"$1\"" + (permission == .read ? " --read-only" : "")
        let script = "command -v claude >/dev/null || exit 1; claude mcp remove --scope user paperwall" + (permission == .off ? "" : "; " + add)
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-lic", script, "paperwall", connector.server]
        process.currentDirectoryURL = .homeDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        let deadline = ContinuousClock.now + .seconds(20)
        while process.isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { process.terminate() }
        return connector.permission(.claudeCode) == permission
    }
}

struct AIAppRows: View {
    @Bindable var connections: AIConnections
    let access: AIAccess
    let library: Library?
    @State private var settingUpCindy = false

    var body: some View {
        Group {
            if !connections.isInstalled {
                Label("Move Paperwall to your Applications folder first, then connect.", systemImage: "arrow.down.app")
                    .foregroundStyle(.secondary)
            }
            ForEach(connections.entries) { entry in
                AIAppRow(entry: entry) { connections.set($0, for: entry.app) }
                    .disabled(!connections.isInstalled || entry.isChanging)
            }
            if let cindy = connections.cindy {
                HStack(spacing: 12) {
                    AIAppIcon(location: cindy)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Cindy")
                        Text("Connects by address, read only").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Set Up…") { settingUpCindy = true }.accessibilityLabel("Set up Cindy")
                }
            }
            if !connections.missing.isEmpty {
                Text("Also works with \(connections.missing.formatted(.list(type: .and).locale(.interface))) once installed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.environment["PAPERWALL_CINDY"] == "1" { settingUpCindy = true } }
        #endif
        .sheet(isPresented: $settingUpCindy) {
            CindySetup(access: access, library: library, app: connections.cindy, hasClaudeCode: connections.entries.contains { $0.app == .claudeCode && $0.permission != .off })
        }
        .alert("Couldn't connect", isPresented: Binding(get: { connections.problem != nil }, set: { if !$0 { connections.problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(connections.problem ?? "")
        }
    }
}

/// What to fill in on Cindy's own form.
struct CindySetup: View {
    let access: AIAccess
    let library: Library?
    let app: URL?
    let hasClaudeCode: Bool
    @State private var key = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Connect Cindy").font(.title2.weight(.semibold))
                Text("In Cindy, open Settings › Tools › External tools, choose “Add MCP server” and fill in the form with these.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding([.top, .horizontal], 24)
            Form {
                switch access.status {
                case .on:
                    CopyRow(title: Text("Display name"), detail: Text(verbatim: "Paperwall"), text: "Paperwall")
                    LabeledContent("Transport") { Text(verbatim: "Streamable HTTP") }
                    CopyRow(title: Text("Endpoint URL"), detail: Text(verbatim: AIAccess.address), text: AIAccess.address)
                    CopyRow(title: Text("Bearer token"), detail: Text("Keep it to yourself"), text: key)
                case .failed:
                    Text("Couldn't start. Another app may be using port \(String(AIAccess.port)).").foregroundStyle(.secondary)
                case .off, .starting:
                    ProgressView().controlSize(.small)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("New Cindy tasks can then search your wall while Paperwall is open.")
                if hasClaudeCode { Text("Cindy tasks that run on Claude Code already have Paperwall through the Claude Code connection.") }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .bottom], 24)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                if let app {
                    Button("Open Cindy") { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 480)
        .task { if access.status != .on { access.setEnabled(true) } }
        .task(id: access.status) { key = access.status == .on ? (try? library?.accessKey()) ?? "" : "" }
    }
}

private struct AIAppRow: View {
    let entry: AIConnections.Entry
    let set: @MainActor @Sendable (AIPermission) -> Void

    var body: some View {
        HStack(spacing: 12) {
            AIAppIcon(location: entry.location)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.app.name)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if entry.isChanging { ProgressView().controlSize(.small) }
            Picker("Access", selection: Binding(get: { entry.permission }, set: set)) {
                Text("Off").tag(AIPermission.off)
                Text("Read Only").tag(AIPermission.read)
                Text("Full Access").tag(AIPermission.full)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(entry.app.name)
        }
    }

    private var detail: LocalizedStringResource {
        if entry.needsRestart, !entry.isChanging { return "Restart \(entry.app.name) to finish" }
        return switch entry.permission {
        case .off: "Not connected"
        case .read: "Can find and read items"
        case .full: "Can also sort, tag and export"
        }
    }
}

private struct AIAppIcon: View {
    let location: URL?

    var body: some View {
        if let location {
            Image(nsImage: NSWorkspace.shared.icon(forFile: location.path(percentEncoded: false)))
                .resizable()
                .frame(width: 32, height: 32)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 27, height: 27)
                .background(.quaternary, in: .rect(cornerRadius: 6))
                .padding(2.5)
        }
    }
}
