import SwiftUI
import WidgetKit

/// Brass in dark, Paper in light.
struct Look {
    let p: Palette
    let dark: Bool
    init(_ scheme: ColorScheme) {
        dark = scheme == .dark
        p = dark ? .dark : .paper
    }
    var secondary: Color { p.muted }
    var onBrass: Color { dark ? p.canvas : .white }
    func color(_ e: WidgetEvent) -> Color {
        if e.ooo { return p.brass }
        return Color(hexString: e.colorHex) ?? (e.work ? p.work : p.personal)
    }
    /// The same color, readable as small text.
    func ink(_ e: WidgetEvent) -> Color { color(e).mix(with: dark ? .white : .black, by: dark ? 0.35 : 0.1) }
    func box(_ t: WidgetTask, _ now: Date) -> Color {
        if t.checked { return p.personal }
        if t.overdue(at: now) { return p.danger }
        return t.card ? p.brass : Color(hexString: t.colorHex) ?? p.reminder
    }
}

/// Text styles, one step up on the Mac, whose styles are much smaller than the phone's.
extension Font {
    #if os(macOS)
    static let wTitle = Font.title3.weight(.semibold)
    static let wHead = Font.system(.headline, weight: .semibold)
    static let wRow = Font.body
    static let wMeta = Font.subheadline
    static let wTiny = Font.caption
    #else
    static let wTitle = Font.headline
    static let wHead = Font.subheadline.weight(.semibold)
    static let wRow = Font.footnote.weight(.medium)
    static let wMeta = Font.caption
    static let wTiny = Font.caption2
    #endif
}

extension Date {
    var short: String { formatted(date: .omitted, time: .shortened) }
    /// "11:00", without AM or PM.
    var clockOnly: String { formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()) }
}

/// "48 min", "2 h 5 min".
func span(_ seconds: TimeInterval) -> String {
    let m = max(1, Int((seconds / 60).rounded(.up)))
    if m < 60 { return "\(m) min" }
    return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
}

func dueText(_ t: WidgetTask, _ now: Date) -> String {
    if t.checked { return "Done" }
    let cal = Calendar.current
    if cal.isDate(t.due, inSameDayAs: now) { return t.allDay ? "Today" : t.due.short }
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: t.due), to: cal.startOfDay(for: now)).day ?? 0
    if days == 1 { return "Yesterday" }
    if days > 1 && days < 7 { return t.due.formatted(.dateTime.weekday(.abbreviated)) }
    return t.due.formatted(.dateTime.month(.abbreviated).day())
}

struct CheckBox: View {
    let task: WidgetTask
    let now: Date
    var compact: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let symbol = task.card ? (task.checked ? "checkmark.square.fill" : "square")
                               : (task.checked ? "checkmark.circle.fill" : "circle")
        Button(intent: CheckOffIntent(task)) {
            Image(systemName: symbol)
                .font(compact ? .system(size: 13, weight: .medium) : .title3)
                .foregroundStyle(Look(scheme).box(task, now))
                .frame(minWidth: compact ? 16 : 22, minHeight: compact ? 16 : 22)
                .contentShape(Rectangle())
                .widgetAccentable()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(task.checked ? "Reopen \(task.title)" : "Complete \(task.title)")
    }
}

/// A box, a title and when it is due, under it or at the end of the line.
struct TaskRow: View {
    let task: WidgetTask
    let now: Date
    var detail: String? = nil
    var trailing: String? = nil
    var compact: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let look = Look(scheme)
        let late = task.overdue(at: now) && !task.checked
        HStack(spacing: compact ? 5 : 8) {
            CheckBox(task: task, now: now, compact: compact)
            Link(destination: DeepLink.task(task.id).url) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(task.title).font(compact ? .wTiny.weight(.medium) : .wRow).strikethrough(task.checked)
                            .foregroundStyle(task.checked ? look.secondary : look.p.parchment)
                            .privacySensitive()
                        if let detail {
                            Text(detail).font(.wTiny).foregroundStyle(late ? look.p.danger : look.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if let trailing {
                        Text(trailing).font(.wTiny).monospacedDigit().foregroundStyle(late ? look.p.danger : look.secondary).fixedSize()
                    }
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
        }
    }
}

struct AccountDot: View {
    let event: WidgetEvent
    var place = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let look = Look(scheme)
        let adaptive = !showsBackground || renderingMode != .fullColor
        HStack(spacing: 5) {
            Circle().fill(look.color(event)).frame(width: 7, height: 7).widgetAccentable()
            Text([event.account, place ? event.where_ : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.wMeta)
                .foregroundStyle(adaptive ? AnyShapeStyle(.secondary) : AnyShapeStyle(look.ink(event)))
                .lineLimit(1)
        }
    }
}

struct PlusButton: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Link(destination: DeepLink.capture.url) {
            Image(systemName: "plus.circle.fill")
                .resizable().frame(width: 24, height: 24)
                .foregroundStyle(Look(scheme).p.brass)
                .widgetAccentable()
                .accessibilityLabel("Quick capture")
        }
    }
}

/// A filled pill, outlined where the system draws everything in one color.
struct Pill: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let look = Look(scheme)
        Text(text).font(.wHead)
            .foregroundStyle(mode == .fullColor ? look.onBrass : look.p.parchment)
            .frame(maxWidth: .infinity).padding(.vertical, 5)
            .background {
                if mode == .fullColor { Capsule().fill(look.p.brass) } else { Capsule().strokeBorder(.primary, lineWidth: 1.5) }
            }
    }
}

/// A title and a line under it: signed out, nothing to do.
struct Message: View {
    let title: String
    let text: String
    var button: String? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let look = Look(scheme)
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.wTitle).foregroundStyle(look.p.parchment)
            Text(text).font(.wMeta).foregroundStyle(look.secondary)
            Spacer(minLength: 0)
            if let button { Pill(text: button) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "As of 7:40", only for a copy over 3 hours old.
struct StaleLine: View {
    let snap: Snapshot
    let now: Date
    @Environment(\.colorScheme) private var scheme
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let adaptive = !showsBackground || renderingMode != .fullColor
        let ink = adaptive ? AnyShapeStyle(.secondary) : AnyShapeStyle(Look(scheme).secondary)
        if snap.unreachable {
            Text("Server unreachable").font(.wTiny).foregroundStyle(ink)
        } else if let saved = snap.staleSince(now) {
            Text("As of \(Calendar.current.isDate(saved, inSameDayAs: now) ? saved.short : saved.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                .font(.wTiny).foregroundStyle(ink)
        }
    }
}

struct SignedOut: View {
    var body: some View { Message(title: "Signed out", text: "Open Lumetto to sign in again.", button: "Sign in") }
}
