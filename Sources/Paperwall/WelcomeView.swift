import AppKit
import PaperwallCore
import SwiftUI

/// The first-run guide: what the app does, which folders to show, and connecting an AI.
struct WelcomeView: View {
    let model: WallModel
    let connections: AIConnections
    let access: AIAccess
    @State private var step = 0
    @State private var folders: [FolderChoice] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: WelcomeIntro()
                case 1: WelcomeFolders(folders: $folders)
                default: WelcomeAI(connections: connections, access: access, library: model.library)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            Divider()
            HStack {
                Button("Back") { step -= 1 }.opacity(step > 0 ? 1 : 0).disabled(step == 0)
                Spacer()
                StepDots(current: step, count: 3)
                Spacer()
                Button(step < 2 ? "Continue" : "Open My Wall", action: advance)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(step == 1 && !folders.contains(where: \.isOn))
            }
            .controlSize(.large)
            .padding(18)
        }
        .frame(width: 600, height: 560)
        .animation(.snappy(duration: 0.25), value: step)
        .interactiveDismissDisabled(model.sources.isEmpty)
        .onAppear {
            #if DEBUG
            step = Int(ProcessInfo.processInfo.environment["PAPERWALL_STEP"] ?? "") ?? 0
            #endif
            connections.refresh()
            folders = FolderChoice.suggestions(current: model.sources.map(\.path))
        }
    }

    private func advance() {
        if step == 1 {
            let current = Set(model.sources.map(\.path))
            model.setFolders(
                adding: folders.filter { $0.isOn && !current.contains($0.path) }.map(\.path),
                removing: folders.filter { !$0.isOn && current.contains($0.path) }.map(\.path))
        }
        if step < 2 { step += 1 } else { dismiss() }
    }
}

struct FolderChoice: Identifiable, Equatable {
    let path: String
    var isOn: Bool
    var id: String { path }

    /// Folders already on the wall first, then the usual places. A new library starts with Downloads.
    static func suggestions(current: [String]) -> [FolderChoice] {
        let usual = [URL.downloadsDirectory, .desktopDirectory, .documentsDirectory, .picturesDirectory].map { url in
            let path = url.path(percentEncoded: false)
            return path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        return current.map { FolderChoice(path: $0, isOn: true) }
            + usual.filter { !current.contains($0) }.map { FolderChoice(path: $0, isOn: current.isEmpty && $0 == usual[0]) }
    }
}

private struct StepDots: View {
    let current: Int
    let count: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { index in
                Circle().fill(index == current ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary)).frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}

private struct WelcomeHeading: View {
    let title: LocalizedStringResource
    let detail: LocalizedStringResource

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 24, weight: .bold))
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 440)
        .padding(.top, 36)
        .padding(.bottom, 18)
    }
}

private struct WelcomeIntro: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92)
            Text("Welcome to Paperwall")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 14)
                .padding(.bottom, 30)
            VStack(alignment: .leading, spacing: 22) {
                Feature(icon: "square.grid.2x2", title: "See everything at a glance", detail: "Web pages, images, GIFs and videos share one wall, each with a real cover.")
                Feature(icon: "text.magnifyingglass", title: "Find what's inside", detail: "Search the full text of your pages and the words in your images.")
                Feature(icon: "sparkles", title: "Ask your AI", detail: "Let Claude, Codex, Gemini or Cindy look things up and keep them sorted.")
            }
            .frame(width: 400, alignment: .leading)
        }
        .padding(.top, 10)
    }

    private struct Feature: View {
        let icon: String
        let title: LocalizedStringResource
        let detail: LocalizedStringResource

        var body: some View {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: icon).font(.system(size: 24)).foregroundStyle(.tint).frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct WelcomeFolders: View {
    @Binding var folders: [FolderChoice]

    var body: some View {
        VStack(spacing: 0) {
            WelcomeHeading(title: "Choose folders to show", detail: "Your files stay where they are. macOS may ask you to allow access to each folder.")
            Form {
                ForEach($folders) { $folder in
                    Toggle(isOn: $folder.isOn) {
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path)).resizable().frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(FileManager.default.displayName(atPath: folder.path))
                                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(.leading, 4)
                    }
                    .toggleStyle(.checkbox)
                }
                Button("Choose Another Folder…", action: choose)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let full = url.standardizedFileURL.path(percentEncoded: false)
            let path = full.count > 1 && full.hasSuffix("/") ? String(full.dropLast()) : full
            if let index = folders.firstIndex(where: { $0.path == path }) { folders[index].isOn = true } else { folders.append(FolderChoice(path: path, isOn: true)) }
        }
    }
}

private struct WelcomeAI: View {
    let connections: AIConnections
    let access: AIAccess
    let library: Library?

    var body: some View {
        VStack(spacing: 0) {
            WelcomeHeading(title: "Connect your AI", detail: "Then ask things like “find last month's pricing page”. This is optional, and you can change it any time in Settings.")
            Form {
                Section {
                    AIAppRows(connections: connections, access: access, library: library)
                } footer: {
                    Text("Connected apps can read the titles, text and covers on your wall. Hidden items stay out of their searches.")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }
}

struct ShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    private struct Shortcut: Identifiable {
        let keys: LocalizedStringResource
        let action: LocalizedStringResource
        var id: String { keys.key }
    }

    private let shortcuts = [
        Shortcut(keys: "⌘F", action: "Search"),
        Shortcut(keys: "⌘I", action: "Import files"),
        Shortcut(keys: "⌘V", action: "Import from the clipboard"),
        Shortcut(keys: "⌘O", action: "Add a folder"),
        Shortcut(keys: "⌘R", action: "Look for new files"),
        Shortcut(keys: "← → ↑ ↓", action: "Move between cards"),
        Shortcut(keys: "Space", action: "Open the selected card"),
        Shortcut(keys: "Esc", action: "Go back to the wall or clear the selection"),
        Shortcut(keys: "⌘ Click", action: "Pick several cards"),
        Shortcut(keys: "⇧ Click", action: "Pick a range of cards"),
        Shortcut(keys: "⌘A", action: "Pick every card"),
        Shortcut(keys: "⌘D", action: "Add to or remove from favorites"),
        Shortcut(keys: "⌃⇥", action: "Go to the next tab"),
        Shortcut(keys: "⌘1 … ⌘9", action: "Go to the wall or a tab"),
        Shortcut(keys: "⌘W", action: "Close the tab"),
        Shortcut(keys: "⇧⌘T", action: "Reopen the last closed tab"),
    ]

    var body: some View {
        VStack(spacing: 20) {
            Text("Keyboard shortcuts").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 11) {
                ForEach(shortcuts) { shortcut in
                    GridRow {
                        Text(shortcut.action)
                        Text(shortcut.keys).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    }
                }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 380)
    }
}
