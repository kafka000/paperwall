import AppKit
import PaperwallCore
import SwiftUI

extension TagColor {
    var name: String {
        switch self {
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        case .yellow: String(localized: "Yellow")
        case .green: String(localized: "Green")
        case .blue: String(localized: "Blue")
        case .purple: String(localized: "Purple")
        case .gray: String(localized: "Gray")
        }
    }

    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }

    /// Menus draw symbols in one color, so they need a ready-colored image.
    @MainActor var menuDot: Image {
        let symbol = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: name)?
            .withSymbolConfiguration(.init(paletteColors: [nsColor]).applying(.init(pointSize: 10, weight: .regular)))
        symbol?.isTemplate = false
        return Image(nsImage: symbol ?? NSImage())
    }
}

/// A tag being made or edited in the tag sheet.
struct TagDraft: Identifiable {
    let id = UUID()
    /// The tag being edited, or nil for a new one.
    var original: String?
    var name = ""
    /// The tag this one sits in.
    var parent: String?
    var color: TagColor
    /// Cards that get the new tag.
    var items: [Item.ID] = []

    /// Typing a slash makes the tags in between too.
    var fullName: String { [parent, name.trimmingCharacters(in: .whitespaces)].compactMap(\.self).joined(separator: "/") }
}

/// Tags as small labels, with a count for the ones that don't fit.
struct TagChips: View {
    let tags: [PaperwallCore.Tag]
    let limit: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tags.prefix(limit)) { tag in
                HStack(spacing: 4) {
                    Circle().fill(Color(nsColor: tag.color.nsColor)).frame(width: 7, height: 7)
                    Text(tag.leaf).lineLimit(1)
                }
                .padding(.horizontal, 7)
                .frame(height: 18)
                .background(Color(nsColor: tag.color.nsColor).opacity(0.16), in: .capsule)
            }
            if tags.count > limit { Text("+\(tags.count - limit)").foregroundStyle(.secondary).fixedSize() }
        }
        .font(.system(size: 11))
    }
}

/// Above the wall when a tag is open: where it sits, and the tags inside it to step into, like folders.
struct TagBar: View {
    let model: WallModel
    let name: String

    var body: some View {
        let inside = model.tags.filter { $0.parent == name }
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if let parent = PaperwallCore.Tag.parent(of: name) {
                    Button { model.filter = .tag(parent) } label: { Label(PaperwallCore.Tag.path(parent), systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                        .help("Go up to \(PaperwallCore.Tag.path(parent))")
                    if !inside.isEmpty { Divider().frame(height: 16) }
                }
                ForEach(inside) { tag in
                    Button { model.filter = .tag(tag.name) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "tag.fill").foregroundStyle(Color(nsColor: tag.color.nsColor)).imageScale(.small)
                            Text(tag.leaf)
                            Text(model.counts[.tag(tag.name), default: 0], format: .number).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .dropDestination(for: URL.self) { urls, _ in model.drop(urls, .init(addTags: [tag.name])) }
                }
                Button("New Tag Inside…", systemImage: "plus") { model.draftTag(inside: name) }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, Theme.gap)
        }
        .scrollIndicators(.never)
        .frame(height: 44)
    }
}

/// Menu items that put tags on cards or take them off. A checkmark means every card has the tag.
struct TagButtons: View {
    let model: WallModel
    let ids: [Item.ID]

    var body: some View {
        ForEach(model.tags) { tag in
            Toggle(isOn: Binding(get: { model.allTagged(ids, tag.name) }, set: { model.setTag(tag.name, $0, on: ids) })) {
                Label { Text(tag.path) } icon: { tag.color.menuDot }
            }
        }
        if !model.tags.isEmpty { Divider() }
        Button("New Tag…") { model.draftTag(for: ids) }
    }
}

struct TagEditor: View {
    let model: WallModel
    @State var draft: TagDraft
    @Environment(\.dismiss) private var dismiss

    private var isBlank: Bool { draft.name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(draft.original == nil ? "New tag" : "Edit tag").font(.headline)
            TextField("Name", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack(spacing: 10) {
                ForEach(TagColor.allCases, id: \.self) { color in
                    ColorSwatch(color: color, isPicked: draft.color == color) { draft.color = color }
                }
            }
            Picker("Inside", selection: $draft.parent) {
                Text("None").tag(String?.none)
                ForEach(model.tags.filter { tag in !(draft.original.map { PaperwallCore.Tag.contains($0, tag.name) } ?? false) }) { tag in
                    Text(tag.path).tag(Optional(tag.name))
                }
            }
            if draft.original != nil {
                Text("Use an existing name to merge the two.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.original == nil ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBlank)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func save() {
        guard !isBlank else { return }
        model.save(draft)
        dismiss()
    }
}

private struct ColorSwatch: View {
    let color: TagColor
    let isPicked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(nsColor: color.nsColor))
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay { Circle().strokeBorder(.primary.opacity(isPicked ? 0.7 : 0), lineWidth: 2) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(color.name)
        .accessibilityLabel(color.name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
