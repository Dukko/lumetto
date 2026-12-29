import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
    // The content colors of the current theme. Bars and sidebars are left to Liquid Glass.
    static var brass: Color { Palette.current.brass }
    static var canvas: Color { Palette.current.canvas }
    static var surface: Color { Palette.current.surface }
    static var hairline: Color { Palette.current.hairline }
    static var parchment: Color { Palette.current.parchment }
    static var muted: Color { Palette.current.muted }
    static var work: Color { Palette.current.work }
    static var personal: Color { Palette.current.personal }
    static var reminder: Color { Palette.current.reminder }
    static var danger: Color { Palette.current.danger }

    /// A color that follows the system's light or dark by itself, so nothing has to be rebuilt.
    static func either(dark: Color, light: Color) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { NSColor($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) })
        #else
        Color(uiColor: UIColor { UIColor($0.userInterfaceStyle == .dark ? dark : light) })
        #endif
    }
}

/// The themes the apps offer, under one stored key.
enum AppTheme: String, CaseIterable {
    case dark = "Brass", midnight = "Midnight", paper = "Paper", system = "Match System"

    func palette(dark: Bool) -> Palette {
        switch self {
        case .dark: .dark
        case .midnight: .midnight
        case .paper: .paper
        case .system: dark ? .dark : .paper
        }
    }

    /// What the apps draw with. It only changes when another theme is picked.
    var appPalette: Palette { self == .system ? .system : palette(dark: true) }
}

struct Palette {
    var brass, canvas, surface, hairline, parchment, muted, work, personal, reminder, danger: Color

    /// Set by the app before its views draw. The iPhone app leaves it as it is.
    nonisolated(unsafe) static var current = dark

    /// The colors of the web app's DESIGN.md.
    static let dark = Palette(brass: Color(hex: 0xd49a3a), canvas: Color(hex: 0x171614), surface: Color(hex: 0x211f1c),
                              hairline: Color(hex: 0x302c26), parchment: Color(hex: 0xede8df), muted: Color(hex: 0x9a9082),
                              work: Color(hex: 0xc76565), personal: Color(hex: 0x6ba07d), reminder: Color(hex: 0x6f9fcf),
                              danger: Color(hex: 0xd46a60))
    static let midnight = Palette(brass: Color(hex: 0x7aa2f7), canvas: Color(hex: 0x0f1320), surface: Color(hex: 0x171d2e),
                                  hairline: Color(hex: 0x252d44), parchment: Color(hex: 0xe6e9f2), muted: Color(hex: 0x8b93ab),
                                  work: Color(hex: 0xe0707a), personal: Color(hex: 0x6fbf94), reminder: Color(hex: 0x5cc4d6),
                                  danger: Color(hex: 0xf7768e))
    static let paper = Palette(brass: Color(hex: 0x96620f), canvas: Color(hex: 0xfaf7f0), surface: Color(hex: 0xffffff),
                               hairline: Color(hex: 0xe3ddd0), parchment: Color(hex: 0x2a2620), muted: Color(hex: 0x746b5c),
                               work: Color(hex: 0xb04848), personal: Color(hex: 0x3f7a55), reminder: Color(hex: 0x3d72a8),
                               danger: Color(hex: 0xb8433a))
    /// Brass at night and Paper by day, switching in place.
    static let system = Palette(brass: .either(dark: dark.brass, light: paper.brass), canvas: .either(dark: dark.canvas, light: paper.canvas), surface: .either(dark: dark.surface, light: paper.surface), hairline: .either(dark: dark.hairline, light: paper.hairline),
                                parchment: .either(dark: dark.parchment, light: paper.parchment), muted: .either(dark: dark.muted, light: paper.muted),
                                work: .either(dark: dark.work, light: paper.work), personal: .either(dark: dark.personal, light: paper.personal), reminder: .either(dark: dark.reminder, light: paper.reminder), danger: .either(dark: dark.danger, light: paper.danger))
}

/// Colors that belong to calendars and reminder lists rather than to the theme. The store fills
/// this in; views redraw because the store publishes the same changes.
enum SourceColors {
    /// By "account/calendarId".
    nonisolated(unsafe) static var chosen: [String: String] = [:]
    nonisolated(unsafe) static var original: [String: String] = [:]
    /// By reminder list id.
    nonisolated(unsafe) static var lists: [String: String] = [:]
}

extension Color {
    /// From "#rrggbb"; nil for anything else.
    init?(hexString: String?) {
        guard let text = hexString, text.count == 7, text.hasPrefix("#"),
              let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        self.init(hex: value)
    }
    static func reminderList(_ id: String?) -> Color {
        Color(hexString: id.flatMap { SourceColors.lists[$0] }) ?? .reminder
    }
}

extension Event {
    var tint: Color {
        if isOOO { return .work }
        let key = "\(account ?? "personal")/\(calendarId ?? "primary")"
        return Color(hexString: SourceColors.chosen[key]) ?? Color(hexString: color)
            ?? Color(hexString: SourceColors.original[key]) ?? (account == "work" ? .work : .personal)
    }
    /// A meeting on several calendars has no one color: its tabs show them all.
    var blockTint: Color { copies == nil ? tint : .gray }
}

/// One bar for each calendar a meeting is on.
struct ColorTabs: View {
    let event: Event

    var body: some View {
        let copies = event.copies ?? [event]
        HStack(spacing: 2) {
            ForEach(Array(copies.prefix(4).enumerated()), id: \.offset) { _, copy in
                Capsule().fill(copy.tint).frame(width: 3)
            }
            if copies.count > 4 { Text("+\(copies.count - 4)").font(.caption2) }
        }
        .frame(maxHeight: 12)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement()
        .accessibilityLabel("On \(copies.count) calendars")
    }
}

extension TaskItem {
    var tint: Color {
        if case .reminder(let r) = self { return .reminderList(r.listId) }
        return .brass
    }
}

/// Diagonal stripes that mark Out of Office.
struct Hatching: View {
    var body: some View {
        Canvas { context, size in
            var x = -size.height
            while x < size.width {
                var line = Path()
                line.move(to: CGPoint(x: x, y: size.height))
                line.addLine(to: CGPoint(x: x + size.height, y: 0))
                context.stroke(line, with: .color(.brass.opacity(0.22)), lineWidth: 3)
                x += 10
            }
        }
        .allowsHitTesting(false)
    }
}

#if !WIDGET
struct CheckButton: View {
    let task: TaskItem
    var overdue = false
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var spark = Box(0)
    @StateObject private var pendingDone = Box(false)

    var body: some View {
        let color: Color = overdue ? .danger : task.tint
        let square = { if case .card = task { return true }; return false }()
        let visuallyChecked = task.checked || pendingDone.value
        Button {
            if !task.checked && !pendingDone.value {
                spark.value += 1
                pendingDone.value = true
                Task { @MainActor in
                    if !store.showDone && !reduceMotion {
                        try? await Task.sleep(for: .milliseconds(210))
                    }
                    await store.toggle(task)
                    pendingDone.value = false
                }
            } else if !pendingDone.value {
                Task { await store.toggle(task) }
            }
        } label: {
            Image(systemName: visuallyChecked ? (square ? "checkmark.square.fill" : "checkmark.circle.fill") : (square ? "square" : "circle"))
                .foregroundStyle(visuallyChecked ? Color.personal : color)
                .scaleEffect(pendingDone.value && !reduceMotion ? 1.18 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.62), value: pendingDone.value)
                .overlay { TaskSparkBurst(trigger: spark.value) }
        }
        .buttonStyle(.plain)
        .help(task.checked ? "Reopen" : "Mark complete")
        .accessibilityLabel(task.title)
        .accessibilityValue(task.checked ? "Completed" : "Not completed")
        .accessibilityHint(task.checked ? "Reopens task" : "Marks task complete")
    }
}
#endif
