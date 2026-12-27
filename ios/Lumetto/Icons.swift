import SwiftUI

/// A title with its icon in front, when it has one.
struct GlyphTitle: View {
    let title: String
    @ObservedObject private var glyphs = Glyphs.shared

    var body: some View {
        if let symbol = glyphs.symbol(for: title) {
            Text("\(Image(systemName: symbol)) \(title)")
        } else {
            Text(title)
        }
    }
}

/// The form row that opens the picker.
struct IconRow: View {
    let title: String
    @ObservedObject private var glyphs = Glyphs.shared

    var body: some View {
        NavigationLink {
            IconPicker(title: title)
        } label: {
            LabeledContent("Icon") {
                if let symbol = glyphs.symbol(for: title) { Image(systemName: symbol) } else { Text("None") }
            }
        }
    }
}

private struct IconPicker: View {
    let title: String
    @ObservedObject private var glyphs = Glyphs.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        Form {
            if search.isEmpty {
                Section {
                    Button("Automatic") { choose(nil) }
                    Button("No icon") { choose("") }
                } footer: {
                    Text("Your choice is also used for similar titles.")
                }
                let recent = glyphs.recents.compactMap { symbol in Glyph.all.first { $0.symbol == symbol } }
                if !recent.isEmpty { grid("Recent", recent) }
            }
            let groups = GlyphGroup.matching(search)
            ForEach(groups) { grid($0.title, $0.glyphs) }
            if groups.isEmpty { Text("No icons for “\(search)”.").foregroundStyle(.secondary) }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Dentist, groceries, birthday")
        .navigationTitle("Icon")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func grid(_ name: String, _ icons: [Glyph]) -> some View {
        let current = glyphs.symbol(for: title)
        return Section(name) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 8) {
                ForEach(icons) { glyph in
                    let selected = current == glyph.symbol
                    Button { choose(glyph.symbol) } label: {
                        Image(systemName: glyph.symbol)
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .background(selected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.clear),
                                        in: .rect(cornerRadius: 10))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(glyph.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func choose(_ symbol: String?) {
        glyphs.pick(symbol, for: title)
        dismiss()
    }
}
