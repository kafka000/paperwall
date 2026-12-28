import AppKit
import Observation
import PaperwallCore
import SwiftUI

/// Runs the read-only server that lets AI apps connect by address. It stops when Paperwall quits.
@MainActor
@Observable
final class AIAccess {
    enum Status: Equatable { case off, starting, on, failed }

    static let port = 8377
    static let address = "http://127.0.0.1:\(port)/mcp"
    static let server = Bundle.main.bundleURL.appending(path: "Contents/Helpers/paperwall-mcp").path(percentEncoded: false)
    private(set) var status = Status.off
    @ObservationIgnored private var process: Process?
    /// The server exits when this closes, so it can't outlive the app.
    @ObservationIgnored private var lifeline: Pipe?

    func resume() {
        if UserDefaults.standard.bool(forKey: "allowsAddressAccess") { start() }
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "allowsAddressAccess")
        enabled ? start() : stop()
    }

    private func start() {
        guard process == nil else { return }
        let (process, input, output) = (Process(), Pipe(), Pipe())
        process.executableURL = URL(filePath: Self.server)
        process.arguments = ["--http", String(Self.port)]
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { ended in
            Task { @MainActor in
                guard self.process === ended else { return }
                self.process = nil
                self.lifeline = nil
                self.status = .failed
            }
        }
        status = .starting
        do { try process.run() } catch { return status = .failed }
        self.process = process
        lifeline = input
        Task {
            // The server prints one line once the port is open.
            do {
                for try await _ in output.fileHandleForReading.bytes.lines {
                    if self.process === process { status = .on }
                    break
                }
            } catch { status = .failed }
        }
    }

    private func stop() {
        let running = process
        process = nil
        lifeline = nil
        running?.terminate()
        status = .off
    }
}

struct AISettings: View {
    let access: AIAccess
    let connections: AIConnections
    let library: Library?
    @State private var key = ""
    @State private var renewing = false

    private var configuration: String {
        """
        {
          "mcpServers": {
            "paperwall": {
              "command": "\(AIAccess.server)",
              "args": ["--read-only"]
            }
          }
        }
        """
    }

    var body: some View {
        Form {
            Section {
                AIAppRows(connections: connections, access: access, library: library)
            } header: {
                Text("Apps on This Mac")
            } footer: {
                Text("Connected apps can read the titles, text and covers on your wall. Hidden items stay out of their searches.")
            }
            Section("Other Apps") {
                CopyRow(title: Text("MCP configuration"), detail: Text("Paste it into any app that supports MCP"), text: configuration)
                Toggle(isOn: Binding(get: { access.status != .off }, set: access.setEnabled)) {
                    Text("Allow connections by address")
                    Text(note)
                }
                if access.status == .on {
                    CopyRow(title: Text("Address"), detail: Text(verbatim: AIAccess.address), text: AIAccess.address)
                    CopyRow(title: Text("Access key"), detail: Text("Send as a Bearer token"), text: key)
                    Button("New Key…") { renewing = true }
                }
            }
        }
        .formStyle(.grouped)
        .task(id: access.status) { key = access.status == .on ? (try? library?.accessKey()) ?? "" : "" }
        .confirmationDialog("Make a new access key?", isPresented: $renewing) {
            Button("Make New Key") { key = (try? library?.accessKey(renew: true)) ?? key }
        } message: {
            Text("Apps using the current key will be disconnected until you give them the new one.")
        }
    }

    private var note: LocalizedStringResource {
        switch access.status {
        case .off, .on: "Read only, from this Mac, while Paperwall is open"
        case .starting: "Starting…"
        case .failed: "Couldn't start. Another app may be using port \(String(AIAccess.port))."
        }
    }
}

struct CopyRow: View {
    let title: Text
    let detail: Text
    let text: String
    @State private var copied = false

    var body: some View {
        LabeledContent {
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
            }
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            title
            detail
        }
    }
}
