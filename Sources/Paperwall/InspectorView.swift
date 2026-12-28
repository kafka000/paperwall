import PaperwallCore
import SwiftUI

struct InspectorView: View {
    let model: WallModel

    var body: some View {
        if let item = model.selected {
            ItemDetails(model: model, item: item).id(item.id)
        } else {
            ContentUnavailableView("No selection", systemImage: "cursorarrow.click", description: Text("Click a card to see its details."))
        }
    }
}

private struct ItemDetails: View {
    let model: WallModel
    let item: Item
    @State private var title = ""
    @State private var summary = ""
    @State private var copies: [String] = []
    @State private var sender: String?

    var body: some View {
        Form {
            Section {
                TextField("Title", text: $title, axis: .vertical)
                    .onSubmit(saveTitle)
                LabeledContent("Category") {
                    Menu(item.category.isEmpty ? String(localized: "None") : item.category) {
                        ForEach(model.categories) { category in
                            Button(category.name) { model.update(item.id, .init(category: category.name)) }
                        }
                        Divider()
                        Button("New Category…") { model.newCategoryItems = [item.id] }
                    }
                    .fixedSize()
                }
                LabeledContent("Tags") {
                    Menu(item.tags.isEmpty ? String(localized: "None") : item.tags.map(PaperwallCore.Tag.path).joined(separator: ", ")) { TagButtons(model: model, ids: [item.id]) }
                        .fixedSize(horizontal: item.tags.count < 2, vertical: true)
                }
                TextField("Note", text: $summary, prompt: Text("What is this for?"), axis: .vertical)
                    .onSubmit(saveSummary)
            }
            Section {
                LabeledContent("Date", value: item.date.formatted(.dateTime.year().month(.abbreviated).day().locale(.interface)))
                LabeledContent("Size", value: Int64(item.size).formatted(.byteCount(style: .file).locale(.interface)))
                if let sender { LabeledContent("From", value: sender) }
                if item.duration > 0 { LabeledContent("Length", value: item.duration.clock) }
                if item.kind == .set { LabeledContent("Images", value: item.count.formatted()) }
            }
            Section(copies.count > 1 ? "Identical Copies" : "Location") {
                ForEach(copies, id: \.self) { FileRow(model: model, path: $0) }
            }
            if !item.versions.isEmpty {
                Section("Older Versions") {
                    ForEach(item.versions) { FileRow(model: model, path: $0.path) }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task(id: item) {
            title = item.title
            summary = item.summary
            sender = Library.sender(of: item.path)
            copies = item.kind == .set ? [item.path] : model.copies(of: item.id)
        }
        .onDisappear {
            saveTitle()
            saveSummary()
        }
    }

    private func saveTitle() {
        guard !title.isEmpty, title != item.title else { return }
        model.update(item.id, .init(title: title))
    }

    private func saveSummary() {
        guard !title.isEmpty, summary != item.summary else { return }
        model.update(item.id, .init(summary: summary))
    }
}

private struct FileRow: View {
    let model: WallModel
    let path: String

    var body: some View {
        Button { model.reveal(path) } label: {
            Text((path as NSString).abbreviatingWithTildeInPath)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Show in Finder")
    }
}
