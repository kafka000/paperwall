import AppKit
import PaperwallCore
import SwiftUI

enum SettingsTab: String { case general, folders, sorting, nearby, ai }

struct SettingsView: View {
    @Bindable var model: WallModel
    let access: AIAccess
    let connections: AIConnections
    let nearby: Nearby
    @AppStorage("settingsTab") private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) { GeneralSettings(model: model) }
            Tab("Folders", systemImage: "folder", value: SettingsTab.folders) { FolderSettings(model: model) }
            Tab("Auto-Sort", systemImage: "line.3.horizontal.decrease.circle", value: SettingsTab.sorting) { SortingSettings(model: model) }
            Tab("Nearby", systemImage: "laptopcomputer.and.arrow.down", value: SettingsTab.nearby) { NearbySettings(nearby: nearby) }
            Tab("AI", systemImage: "sparkles", value: SettingsTab.ai) { AISettings(access: access, connections: connections, library: model.library) }
        }
        .frame(width: 580, height: 500)
        .task { connections.refresh() }
    }
}

/// The interface language. macOS reads it at launch, so a change needs the app to reopen.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "", english = "en", chinese = "zh-Hans"
    var id: Self { self }

    static var current: AppLanguage {
        let saved = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0)?["AppleLanguages"] as? [String] }
        return saved?.first.map { $0.hasPrefix("zh") ? .chinese : .english } ?? .system
    }

    func save() {
        if self == .system { UserDefaults.standard.removeObject(forKey: "AppleLanguages") } else { UserDefaults.standard.set([rawValue], forKey: "AppleLanguages") }
    }
}

private struct GeneralSettings: View {
    @Bindable var model: WallModel
    @State private var language = AppLanguage.current
    @State private var opened = AppLanguage.current

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    Text("Same as System").tag(AppLanguage.system)
                    Text(verbatim: "English").tag(AppLanguage.english)
                    Text(verbatim: "简体中文").tag(AppLanguage.chinese)
                }
                .onChange(of: language) { language.save() }
                if language != opened {
                    LabeledContent("Reopen Paperwall to use the new language") { Button("Reopen Now", action: reopen) }
                }
                Toggle(isOn: $model.updatesItself) {
                    Text("Update the wall automatically")
                    Text("Picks up new and changed files while Paperwall is open")
                }
            }
            Section("Imported Files") {
                LabeledContent {
                    Button("Change…", action: chooseImportFolder)
                } label: {
                    Text("Keep copies in")
                    Text((model.importFolder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                }
            }
            Section("Privacy") {
                LabeledContent {
                    Button("Show in Finder") { if let folder = model.library?.folder { NSWorkspace.shared.open(folder) } }
                } label: {
                    Text("Your library stays on this Mac")
                    Text("Paperwall never moves, changes or uploads your files.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseImportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose where to keep copies of files you import. Earlier imports stay where they are.")
        if panel.runModal() == .OK, let url = panel.url { model.importFolder = url }
    }

    private func reopen() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, _ in
            guard app != nil else { return }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}

private struct FolderSettings: View {
    let model: WallModel

    var body: some View {
        Form {
            Section {
                ForEach(model.sources) { source in
                    FolderRow(model: model, source: source, count: model.counts[.folder(source.path), default: 0])
                }
                Button("Add Folder…") { model.chooseFolder() }
            } footer: {
                Text("Subfolders are included. Code projects are skipped. Removing a folder only takes it off the wall.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct FolderRow: View {
    let model: WallModel
    let source: Source
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name)
                Text((source.path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text("\(count) items").foregroundStyle(.secondary).monospacedDigit()
            Toggle("Images & Videos", isOn: Binding(get: { source.includeImages }, set: { model.setImages($0, in: source) }))
                .toggleStyle(.checkbox)
            Button("Remove", systemImage: "minus.circle") { model.removeSource(source) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Take this folder off the wall")
        }
    }
}

/// Keyword rules that file new pages into categories.
private struct SortingSettings: View {
    let model: WallModel
    @State private var rows: [Row] = []

    struct Row: Identifiable, Equatable {
        let id = UUID()
        var category: String
        var keywords: String

        var rule: Library.Rule? {
            let name = category.trimmingCharacters(in: .whitespaces)
            let words = keywords.split(whereSeparator: { ",，、".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return name.isEmpty || words.isEmpty ? nil : .init(category: name, keywords: words)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New web pages go into the first category whose keywords appear in the title or folder name. Drag to change the order.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($rows) { $row in
                    HStack(spacing: 10) {
                        TextField("Category", text: $row.category).frame(width: 150)
                        TextField("Keywords, separated by commas", text: $row.keywords)
                        Button("Delete Rule", systemImage: "minus.circle") { rows.removeAll { $0.id == row.id } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Delete this rule")
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.vertical, 2)
                }
                .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
            }
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView("No rules yet", systemImage: "line.3.horizontal.decrease.circle", description: Text("Add a category and a few keywords, or let a connected AI sort your pages."))
                }
            }
            HStack {
                Button("Add Rule") { rows.append(Row(category: "", keywords: "")) }
                Spacer()
                Button("Sort Now") { model.scan() }
                    .disabled(model.activity != nil || rows.allSatisfy { $0.rule == nil })
                    .help("Sorts pages that have no category yet")
            }
        }
        .padding(20)
        .onAppear { rows = model.rules.map { Row(category: $0.category, keywords: $0.keywords.joined(separator: ", ")) } }
        .onChange(of: rows) {
            let rules = rows.compactMap(\.rule)
            if rules != model.rules { model.rules = rules }
        }
    }
}
