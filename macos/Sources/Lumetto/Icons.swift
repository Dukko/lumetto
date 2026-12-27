import AppKit
import SwiftUI

/// A title with its icon in front, when it has one.
struct GlyphTitle: View {
    /// What the icon is worked out from, and what's written if it says more.
    let title: String
    var shown: String?
    @ObservedObject private var glyphs = Glyphs.shared

    var body: some View {
        if let symbol = glyphs.symbol(for: title) {
            Text("\(Image(systemName: symbol)) \(shown ?? title)")
        } else {
            Text(shown ?? title)
        }
    }
}

/// The right-click action for changing an icon. Opens the searchable picker sheet so context
/// menus stay light and fast during scrolling.
struct IconMenu: View {
    let title: String
    @EnvironmentObject var store: Store

    var body: some View {
        Button("Choose Icon…", systemImage: "face.dashed") {
            store.editor = .icon(title)
        }
    }
}

/// Editor form row that opens the searchable icon picker in a popover.
struct IconRow: View {
    let title: String
    @ObservedObject private var glyphs = Glyphs.shared
    @StateObject private var open = Box(false)

    var body: some View {
        let symbol = glyphs.symbol(for: title)
        let label = symbol.flatMap { s in Glyph.all.first { $0.symbol == s }?.name.capitalized }
        LabeledContent("Icon") {
            Button { open.value = true } label: {
                HStack(spacing: 6) {
                    if let symbol {
                        Image(systemName: symbol)
                        Text(label ?? "Custom")
                    } else {
                        Text("None").foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .popover(isPresented: $open.value, arrowEdge: .trailing) {
                IconPicker(title: title, inSheet: false)
            }
        }
    }
}

/// Searchable icon picker sheet / popover.
struct IconPicker: View {
    let title: String
    var inSheet = true
    @ObservedObject private var glyphs = Glyphs.shared
    @Environment(\.dismiss) private var dismiss
    @StateObject private var query = Box("")

    private var trimmed: String { query.value.trimmingCharacters(in: .whitespaces) }
    private var isSearching: Bool { !trimmed.isEmpty }
    private var groups: [GlyphGroup] { GlyphGroup.matching(query.value) }

    var body: some View {
        let current = glyphs.symbol(for: title)
        let groups = self.groups
        let first = isSearching ? groups.first?.glyphs.first : nil
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(inSheet ? "Choose Icon" : "Icon").font(.headline)
                    if !title.isEmpty {
                        Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
                SearchField(text: $query.value,
                            prompt: "Search icons (dentist, groceries, birthday…)",
                            onSubmit: { if let first { choose(first.symbol) } },
                            onCancel: { dismiss() })
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !isSearching {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Button("Automatic") { choose(nil) }
                                Button("No Icon") { choose("") }
                                Spacer()
                            }
                            Text("Your choice is also used for similar titles.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        let recent = glyphs.recents.compactMap { symbol in Glyph.all.first { $0.symbol == symbol } }
                        if !recent.isEmpty {
                            section("Recent", recent, current: current, firstMatch: nil)
                        }
                    }
                    if groups.isEmpty {
                        Text("No icons for “\(trimmed)”.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                    } else {
                        ForEach(groups) { group in
                            section(group.title, group.glyphs, current: current, firstMatch: first)
                        }
                    }
                }
                .padding(14)
            }

            if inSheet {
                Divider()
                HStack {
                    if let first {
                        Text("Return picks “\(first.name)”")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .frame(width: inSheet ? 440 : 380, height: inSheet ? 500 : 420)
    }

    private func section(_ name: String, _ icons: [Glyph], current: String?, firstMatch: Glyph?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 6)], spacing: 6) {
                ForEach(icons) { glyph in
                    let selected = current == glyph.symbol
                    let highlighted = firstMatch?.id == glyph.id
                    Button { choose(glyph.symbol) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: glyph.symbol).font(.title3)
                            Text(glyph.name).font(.caption2).lineLimit(1).truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50)
                        .padding(.horizontal, 2)
                        .background(selected ? Color.brass.opacity(0.22) : Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.brass : (highlighted ? Color.brass.opacity(0.6) : .clear),
                                          lineWidth: selected || highlighted ? 1.5 : 0))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help(glyph.name.capitalized)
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

/// Auto-focused AppKit search field (avoids `@FocusState` macro unavailable in Command Line Tools).
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    let onCancel: () -> Void

    final class AutoFocusSearchField: NSSearchField {
        private var didFocus = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !didFocus, let window else { return }
            didFocus = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        init(_ parent: SearchField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        @objc func searchChanged(_ sender: NSSearchField) {
            if parent.text != sender.stringValue {
                parent.text = sender.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if control.stringValue.isEmpty {
                    parent.onCancel()
                    return true
                }
                return false
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = AutoFocusSearchField()
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.searchChanged(_:))
        return field
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderString != prompt {
            nsView.placeholderString = prompt
        }
    }
}
