import PaperwallCore
import SwiftUI
import WebKit

/// One open tab.
struct PreviewView: View {
    let model: WallModel
    let id: Item.ID
    /// Tabs behind the one on screen stay loaded but stop playing.
    let isActive: Bool

    var body: some View {
        if let item = model.item(id) {
            PreviewContent(kind: item.kind, path: model.versions[id]?.path ?? item.path, query: model.query, isActive: isActive) { model.openTab(at: $0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.wall)
                .onExitCommand { model.showWall() }
                .background {
                    // Web pages take keyboard focus, so Escape also needs a window-level shortcut.
                    if isActive {
                        Button("Back") { model.showWall() }
                            .keyboardShortcut(.cancelAction)
                            .hidden()
                    }
                }
        } else {
            ContentUnavailableView("This item is no longer in your folders", systemImage: "questionmark.folder")
        }
    }
}

struct PreviewToolbar: ToolbarContent {
    @Bindable var model: WallModel
    let item: Item

    private var path: String { model.versions[item.id]?.path ?? item.path }

    var body: some ToolbarContent {
        if !item.versions.isEmpty {
            ToolbarItem {
                Picker("Version", systemImage: "clock.arrow.circlepath", selection: $model.versions[item.id]) {
                    Text("Current").tag(Item.Version?.none)
                    ForEach(item.versions) { old in
                        Text("\(old.date.formatted(.dateTime.year().month(.abbreviated).day().locale(.interface))), \(URL(filePath: old.path).lastPathComponent)").tag(Optional(old))
                    }
                }
                .pickerStyle(.menu)
                .help("Versions")
            }
        }
        ToolbarItem {
            Button("Favorite", systemImage: item.favorite ? "star.fill" : "star") { model.toggleFavorite([item.id]) }
                .help(item.favorite ? "Remove from Favorites" : "Add to Favorites")
        }
        ToolbarItem {
            Menu("Tags", systemImage: item.tags.isEmpty ? "tag" : "tag.fill") { TagButtons(model: model, ids: [item.id]) }
                .help("Tags")
        }
        ToolbarItem {
            Menu("Share", systemImage: "square.and.arrow.up") {
                Button("Send to Nearby Mac…") { model.sendNearby([item.id]) }
                Divider()
                Menu("Export") { ExportButtons(model: model, ids: [item.id]) }
            }
            .help("Send or export")
        }
        ToolbarItem {
            Button("Show in Finder", systemImage: "folder") { model.reveal(path) }
                .help("Show in Finder")
        }
        ToolbarItem {
            Button(item.kind == .page ? "Open in Browser" : "Open", systemImage: item.kind == .page ? "safari" : "arrow.up.forward.app") {
                model.openOutside(path)
            }
            .help(item.kind == .page ? "Open in Browser" : "Open in default app")
        }
    }
}

private struct PreviewContent: View {
    let kind: ItemKind
    let path: String
    let query: String
    let isActive: Bool
    /// Opens another file on the wall in its own tab. Returns false if it isn't on the wall.
    let openTab: (String) -> Bool

    var body: some View {
        switch kind {
        case .page: PageView(url: URL(filePath: path), query: query, isActive: isActive, openTab: openTab).id(path)
        case .image: FullImage(url: URL(filePath: path))
        case .set: SetView(folder: path)
        case .gif: GIFPreview(url: URL(filePath: path), isPlaying: isActive).padding(28).id(path)
        case .video: VideoPreview(url: URL(filePath: path), isActive: isActive).id(path)
        }
    }
}

private struct FullImage: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: Double(image.width), maxHeight: Double(image.height))
                    .padding(28)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) { image = await CoverCache.load(url, 2800) }
    }
}

private struct SetView: View {
    let folder: String
    @State private var images: [URL] = []
    @State private var enlarged: URL?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
                ForEach(images, id: \.self) { url in
                    Button { enlarged = url } label: {
                        CoverView(url: url, title: "", aspectRatio: 1, pixels: 600)
                            .clipShape(.rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(url.lastPathComponent)
                    .help(url.lastPathComponent)
                }
            }
            .padding(Theme.gap)
        }
        .overlay {
            if let enlarged {
                FullImage(url: enlarged)
                    .background(Theme.wall)
                    .onTapGesture { self.enlarged = nil }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Close image")
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: enlarged)
        .task(id: folder) { images = await Self.list(folder) }
    }

    @concurrent
    private static func list(_ folder: String) async -> [URL] { Library.images(in: folder) }
}

private struct PageView: View {
    let url: URL
    let query: String
    let isActive: Bool
    let openTab: (String) -> Bool
    @State private var failure: String?

    var body: some View {
        if let failure {
            ContentUnavailableView("This page couldn't be opened", systemImage: "doc.questionmark", description: Text(failure))
        } else {
            LocalPage(url: url, query: query, isActive: isActive, openTab: openTab) { failure = $0 }
        }
    }
}

/// The real page, fully interactive. Links to websites open in the browser.
private struct LocalPage: NSViewRepresentable {
    let url: URL
    /// The current search, so the page opens at the first match.
    let query: String
    let isActive: Bool
    let openTab: (String) -> Bool
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(query: query, openTab: openTab, onFailure: onFailure) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.assumeUTF8()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsMagnification = true
        web.allowsBackForwardNavigationGestures = true
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        if isActive != context.coordinator.isActive {
            context.coordinator.isActive = isActive
            // Scrolling keys and page shortcuts go to the page that's on screen.
            if isActive { Task { web.window?.makeFirstResponder(web) } }
        }
        guard context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        web.loadFileURL(url, allowingReadAccessTo: Library.readableFolder(for: url))
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loaded: URL?
        var isActive = false
        private var query: String?
        private let openTab: (String) -> Bool
        private let onFailure: (String) -> Void

        init(query: String, openTab: @escaping (String) -> Bool, onFailure: @escaping (String) -> Void) {
            self.query = query.split(whereSeparator: \.isWhitespace).first.map(String.init)
            self.openTab = openTab
            self.onFailure = onFailure
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let word = query else { return }
            query = nil
            Task { _ = try? await webView.find(word, configuration: WKFindConfiguration()) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onFailure(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
            if ["http", "https", "mailto"].contains(url.scheme) {
                NSWorkspace.shared.open(url)
                return .cancel
            }
            // As in a browser, holding Command opens a link in its own tab.
            return action.modifierFlags.contains(.command) && url.isFileURL && openTab(url.path(percentEncoded: false)) ? .cancel : .allow
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // Only a click opens another window, and only for websites and files the wall can show. A page can't launch anything else.
            guard action.navigationType == .linkActivated, let url = action.request.url else { return nil }
            if url.isFileURL, openTab(url.path(percentEncoded: false)) { return nil }
            if ["http", "https"].contains(url.scheme) || (url.isFileURL && !url.hasDirectoryPath && Library.canImport(url)) { NSWorkspace.shared.open(url) }
            return nil
        }
    }
}
