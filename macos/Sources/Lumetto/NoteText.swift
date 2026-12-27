import SwiftUI
#if os(macOS)
import AppKit
private typealias PlatformFont = NSFont
private typealias PlatformColor = NSColor
#else
import UIKit
private typealias PlatformFont = UIFont
private typealias PlatformColor = UIColor
#endif

/// A note's Markdown in one text view, so any stretch of it can be selected, across lines too,
/// and turned into a reminder or a Trello card, as in the web app.
struct NoteText {
    let markdown: String
    let promote: (String, CaptureKind) -> Void
    /// The selection as it would be saved, or "" when nothing is selected.
    var selected: (String) -> Void = { _ in }

    /// Bullets, checkboxes and rules: drawn, but never part of what gets saved.
    private static let marker = NSAttributedString.Key("lumetto.noteMarker")

    /// The selected words on one line, without markers and no longer than the web app allows.
    static func clean(_ text: NSAttributedString, _ range: NSRange) -> String {
        guard range.length > 0, NSMaxRange(range) <= text.length else { return "" }
        var out = ""
        text.enumerateAttribute(marker, in: range) { value, part, _ in
            if value == nil { out += (text.string as NSString).substring(with: part) }
        }
        return String(out.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }

    private static func font(_ style: PlatformFont.TextStyle, bold: Bool = false, italic: Bool = false,
                             mono: Bool = false) -> PlatformFont {
        var font = PlatformFont.preferredFont(forTextStyle: style)
        if mono { font = .monospacedSystemFont(ofSize: font.pointSize, weight: bold ? .bold : .regular) }
        if bold && !mono { font = .boldSystemFont(ofSize: font.pointSize) }
        if italic {
#if os(macOS)
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)),
                          size: font.pointSize) ?? font
#else
            if let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                font = UIFont(descriptor: descriptor, size: font.pointSize)
            }
#endif
        }
        return font
    }

    static func render(_ markdown: String) -> NSAttributedString {
#if os(macOS)
        let primary = PlatformColor.labelColor, secondary = PlatformColor.secondaryLabelColor
#else
        let primary = PlatformColor.label, secondary = PlatformColor.secondaryLabel
#endif
        let out = NSMutableAttributedString()
        var inCode = false
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if line.isEmpty && !inCode { continue }
            func rest(_ pattern: String) -> String? {
                line.range(of: pattern, options: .regularExpression).map { String(line[$0.upperBound...]) }
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = 6
            var style = PlatformFont.TextStyle.body
            var color = primary
            var mark = ""
            var value = line
            var bold = false, struck = false, code = false

            if inCode {
                value = raw
                code = true
                style = .callout
                paragraph.paragraphSpacing = 0
            } else if line.range(of: #"^---+$"#, options: .regularExpression) != nil {
                (mark, value, color) = ("────────────", "", secondary)
            } else if let title = rest(#"^#{1,4}\s+"#) {
                let level = line.prefix { $0 == "#" }.count
                value = title
                style = level == 1 ? .title2 : level == 2 ? .title3 : .headline
                bold = true
                paragraph.paragraphSpacingBefore = 6
            } else if let item = rest(#"^[-*]\s+\[[ xX]\](\s+|$)"#) {
                struck = line.prefix(6).lowercased().contains("x]")
                (mark, value) = (struck ? "☑\t" : "☐\t", item)
            } else if let item = rest(#"^[-*+](\s+|$)"#) {
                (mark, value) = ("•\t", item)
            } else if let quoted = rest(#"^>\s+"#) {
                (value, color) = (quoted, secondary)
                paragraph.firstLineHeadIndent = 12
                paragraph.headIndent = 12
            }
            if mark.hasSuffix("\t") {
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 18)]
                paragraph.headIndent = 18
            }

            let start = out.length
            if !mark.isEmpty {
                out.append(NSAttributedString(string: mark, attributes: [
                    .font: font(style), .foregroundColor: color, marker: true]))
            }
            let inline = code ? AttributedString(value) : AttributedString(noteLine: value)
            for run in inline.runs {
                let intent = run.inlinePresentationIntent ?? []
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: font(style, bold: bold || intent.contains(.stronglyEmphasized),
                                italic: intent.contains(.emphasized), mono: code || intent.contains(.code)),
                    .foregroundColor: color,
                ]
                if struck || intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let link = run.link { attributes[.link] = link }
                out.append(NSAttributedString(string: String(inline[run.range].characters), attributes: attributes))
            }
            out.append(NSAttributedString(string: "\n", attributes: [.font: font(style)]))
            out.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: start, length: out.length - start))
        }
        if out.length > 0 { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }
}

#if os(macOS)
extension NoteText: NSViewRepresentable {
    final class TextView: NSTextView {
        var promote: (String, CaptureKind) -> Void = { _, _ in }

        /// Right-clicking outside the selection takes the whole line, then offers to save it.
        override func menu(for event: NSEvent) -> NSMenu? {
            let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            if !NSLocationInRange(index, selectedRange()) {
                let at = NSRange(location: min(index, (string as NSString).length), length: 0)
                setSelectedRange((string as NSString).paragraphRange(for: at))
            }
            let menu = super.menu(for: event) ?? NSMenu()
            guard let storage = textStorage, !NoteText.clean(storage, selectedRange()).isEmpty else { return menu }
            let reminder = NSMenuItem(title: "Add as Reminder", action: #selector(addReminder), keyEquivalent: "")
            let card = NSMenuItem(title: "Add as Trello Card", action: #selector(addCard), keyEquivalent: "")
            for (position, item) in [reminder, card, .separator()].enumerated() {
                item.target = self
                menu.insertItem(item, at: position)
            }
            return menu
        }

        @objc private func addReminder() { add(.reminder) }
        @objc private func addCard() { add(.card) }
        private func add(_ kind: CaptureKind) {
            guard let storage = textStorage else { return }
            promote(NoteText.clean(storage, selectedRange()), kind)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var shown: String?
        var selected: (String) -> Void = { _ in }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, let storage = view.textStorage else { return }
            let text = NoteText.clean(storage, view.selectedRange())
            // Not during a SwiftUI update, which setting the text can be part of.
            DispatchQueue.main.async { self.selected(text) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TextView {
        let view = TextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: TextView, context: Context) {
        view.promote = promote
        view.linkTextAttributes = [.foregroundColor: NSColor(Color.brass), .cursor: NSCursor.pointingHand]
        context.coordinator.selected = selected
        if context.coordinator.shown != markdown {
            context.coordinator.shown = markdown
            view.textStorage?.setAttributedString(Self.render(markdown))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite,
              let container = view.textContainer, let layout = view.layoutManager else { return nil }
        view.setFrameSize(NSSize(width: width, height: view.frame.height))
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}
#else
extension NoteText: UIViewRepresentable {
    final class Coordinator: NSObject, UITextViewDelegate {
        var shown: String?
        var promote: (String, CaptureKind) -> Void = { _, _ in }

        /// Adds the two choices ahead of Copy and the rest in the menu over a selection.
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            let text = NoteText.clean(textView.attributedText, range)
            guard !text.isEmpty else { return nil }
            let reminder = UIAction(title: "Reminder", image: UIImage(systemName: "checklist")) { [weak self] _ in
                self?.promote(text, .reminder)
            }
            let card = UIAction(title: "Trello Card", image: UIImage(systemName: "rectangle.stack.badge.plus")) { [weak self] _ in
                self?.promote(text, .card)
            }
            return UIMenu(children: [reminder, card] + suggestedActions)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.promote = promote
        view.linkTextAttributes = [.foregroundColor: UIColor(Color.brass)]
        // The text size is part of what was drawn, so a new one draws again.
        let key = "\(context.environment.dynamicTypeSize)\n\(markdown)"
        if context.coordinator.shown != key {
            context.coordinator.shown = key
            view.attributedText = Self.render(markdown)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let fitted = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }
}
#endif
