import SwiftUI
import WebKit

extension TaskItem {
    var dueLabel: String? {
        guard let due else { return nil }
        let cal = Calendar.current
        let day = cal.isDateInToday(due) ? "Today" : cal.isDateInTomorrow(due) ? "Tomorrow"
            : cal.isDateInYesterday(due) ? "Yesterday" : due.formatted(.dateTime.month(.abbreviated).day())
        return allDay ? day : "\(day) \(due.clock)"
    }
}

/// A task with a thumb-sized check box, swipe actions and a tap for details.
struct TaskCell: View {
    let task: TaskItem
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile

    var body: some View {
        let overdue = !task.done && task.due.map { Bucket.of($0) == .overdue } == true
        let isCard = { if case .card = task { return true }; return false }()
        HStack(spacing: 4) {
            Button { Task { await mobile.toggle(task) } } label: {
                Image(systemName: task.checked ? (isCard ? "checkmark.square.fill" : "checkmark.circle.fill") : (isCard ? "square" : "circle"))
                    .font(.title2)
                    .foregroundStyle(task.checked ? Color.personal : overdue ? Color.danger : task.tint)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(task.checked ? "Reopen \(task.title)" : "Complete \(task.title)")
            Button { mobile.route = Route(task) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    GlyphTitle(title: task.title).strikethrough(task.done).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if let due = task.dueLabel { Text(due).foregroundStyle(overdue ? Color.danger : .secondary).monospacedDigit() }
                        Text(task.context).lineLimit(1)
                        if case .card(let c) = task, let total = c.checkTotal, total > 0 {
                            Label("\(c.checkDone ?? 0)/\(total)", systemImage: "checklist").labelStyle(.titleAndIcon)
                        }
                        if case .reminder(let r) = task, let rec = r.recurrence {
                            HStack(spacing: 3) { Image(systemName: "repeat"); Text(rec.shortLabel) }.lineLimit(1)
                        }
                        if case .reminder(let r) = task, r.flagged == true { Image(systemName: "flag.fill").foregroundStyle(Color.brass) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.parchment)
        }
        .listRowBackground(Color.surface)
        // The check box already pads the row, so the list's own insets can be small.
        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 16))
        .swipeActions(edge: .leading) {
            Button(task.checked ? "Reopen" : "Done", systemImage: "checkmark") { Task { await mobile.toggle(task) } }
                .tint(.personal)
            if !task.done {
                Button("Find time", systemImage: "calendar.badge.clock") { mobile.route = .findTime(task) }
                    .tint(.brass)
                Button("Auto-schedule", systemImage: "wand.and.stars") { mobile.route = .plan(.task(task)) }
                    .tint(.reminder)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if store.canReschedule(task) {
                Button("Tomorrow", systemImage: "sunrise") { move(1) }.tint(.brass)
                Button("Today", systemImage: "sun.max") { move(0) }.tint(.reminder)
                Button("Next week", systemImage: "calendar") { move(7) }.tint(.muted)
            }
        }
    }

    private func move(_ days: Int) {
        Task { await store.push(task, daysFromToday: days) }
    }
}

/// Anything wrong with loading, in the words the server used.
struct Notices: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let messages = [store.error, store.data.errors?["calendar"].map { "Calendar: \($0)" },
                        store.data.reminders?.error, store.data.trello?.error,
                        store.data.calendar?.sources?.values.contains("disconnected") == true
                            ? "Showing read-only events via disconnected. Sign in with Google to edit them." : nil].compactMap { $0 }
        if !store.pending.isEmpty {
            Section { OutboxStatus().font(.footnote) }
                .listRowBackground(Color.brass.opacity(0.12))
        }
        if !messages.isEmpty {
            Section {
                ForEach(messages, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
            }
            .foregroundStyle(Color.brass)
            .listRowBackground(Color.brass.opacity(0.12))
        }
    }
}

struct AddButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: 40, height: 40)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .padding(20)
        .accessibilityLabel("Quick capture")
    }
}

private struct ToastOverlay: ViewModifier {
    /// How far above the bottom edge, to clear what sits there.
    let lift: CGFloat
    @EnvironmentObject var store: Store

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = store.toast {
                HStack(spacing: 12) {
                    if toast.isError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.danger) }
                    Text(toast.message).font(.subheadline).lineLimit(2)
                    if let undo = toast.undo {
                        Button("Undo") {
                            store.toast = nil
                            Task { await undo() }
                        }
                        .bold()
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.vertical, -12)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.horizontal)
                .padding(.bottom, lift)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: store.toast?.id)
    }
}

extension View {
    /// Within thumb's reach. The root view lifts it over the tab bar and what sits above it.
    func toastOverlay(lift: CGFloat = 8) -> some View { modifier(ToastOverlay(lift: lift)) }

    /// The warm dark canvas behind a list.
    func canvasBackground() -> some View { scrollContentBackground(.hidden).background(Color.canvas) }
}

/// Cloudflare Access sign-in. The session cookie stays in the app's WebKit data store.
struct SignInView: UIViewRepresentable {
    let onSignedIn: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSignedIn: onSignedIn) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: serverURL))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onSignedIn: () -> Void
        init(onSignedIn: @escaping () -> Void) { self.onSignedIn = onSignedIn }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if webView.url?.host() == serverURL.host() { onSignedIn() }
        }
    }
}

/// Settings and the less frequent tools, on every main tab.
struct MoreMenu: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @ObservedObject private var entitlements = EntitlementStore.shared

    var body: some View {
        Menu("More", systemImage: "ellipsis") {
            Button(entitlements.has(.smartScheduling) ? "Organize my day" : "Organize my day (Pro)", systemImage: "wand.and.stars") {
                mobile.route = .plan(.day(window: nil))
            }
            Button(entitlements.has(.aiAssistant) ? "Assistant" : "Assistant (Pro)", systemImage: "bubble.left.and.text.bubble.right") {
                mobile.route = .agent
            }
            Button(entitlements.has(.busyMirroring) ? "Busy mirroring" : "Busy mirroring (Pro)", systemImage: "eye.slash") {
                mobile.route = .mirror
            }
            if !entitlements.isPro {
                Divider()
                Button("Upgrade to Lumetto Pro", systemImage: "sun.horizon.fill") {
                    entitlements.paywallFeature = .smartScheduling
                }
            }
            Divider()
            Button("Settings", systemImage: "gearshape") { mobile.route = .settings }
        }
    }
}

/// Keeps a swipe from throwing away what was typed, and asks before Close does.
private struct EditGuard: ViewModifier {
    let dirty: Bool
    @Binding var asking: Bool
    let discard: () -> Void

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(dirty)
            .confirmationDialog("Discard your changes?", isPresented: $asking, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive, action: discard)
                Button("Keep editing", role: .cancel) {}
            }
    }
}

extension View {
    func guardsEdits(_ dirty: Bool, asking: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        modifier(EditGuard(dirty: dirty, asking: asking, discard: discard))
    }
}

/// Adaptive two-pane layout backed by SwiftUI ArrangementView on iOS 27.1+ (fold-aware on iPhone Duo)
/// and a clean horizontal split on iOS 26.
struct DuoSplitContainer<Primary: View, Secondary: View>: View {
    var primaryRatio: CGFloat = 0.60
    var fallbackSecondaryWidth: CGFloat = 310
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary

    var body: some View {
        if #available(iOS 27.1, *) {
            ArrangementView {
                primary()
            } secondary: {
                secondary()
            }
            .arrangementViewStyle(.split)
            .splitArrangementLayoutRatio(
                minHorizontal: max(0.45, primaryRatio - 0.08),
                idealHorizontal: primaryRatio,
                maxHorizontal: min(0.74, primaryRatio + 0.08),
                minVertical: 0.52,
                idealVertical: 0.58,
                maxVertical: 0.68
            )
        } else {
            HStack(spacing: 0) {
                primary().frame(maxWidth: .infinity)
                Divider().overlay(Color.hairline)
                secondary().frame(width: fallbackSecondaryWidth)
            }
        }
    }
}
