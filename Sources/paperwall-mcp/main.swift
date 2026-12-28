// MCP server for Paperwall. It shares one library with the app and edits only Paperwall's own index:
// no tool moves, changes or deletes the user's files.
//
//   paperwall-mcp                  all tools over stdio, for the user's own AI tools
//   paperwall-mcp --read-only      lookup tools only, over stdio
//   paperwall-mcp --http [port]    lookup tools only, on 127.0.0.1, with an access key. Stops when stdin closes.
import AppKit
import Foundation
import MCP
import PaperwallCore

let arguments = CommandLine.arguments

// WebKit needs a running app loop to draw covers.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task {
    do {
        let library = try Library()
        if let flag = arguments.firstIndex(of: "--http") {
            let port = arguments.dropFirst(flag + 1).first.flatMap(Int.init) ?? 8377
            Thread.detachNewThread {
                while !FileHandle.standardInput.availableData.isEmpty {}
                exit(0)
            }
            try await serveHTTP(library, port: port)
        } else {
            let server = await makeServer(library, access: arguments.contains("--read-only") ? .readOnly : .full)
            try await server.start(transport: StdioTransport())
            try await server.waitUntilFinished()
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("paperwall-mcp: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
app.run()
