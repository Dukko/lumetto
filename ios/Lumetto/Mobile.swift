import SwiftUI
import WebKit

enum RightRailMode: String, CaseIterable, Identifiable {
    case tasks = "Tasks"
    case inspector = "Inspector"
    case assistant = "AI"
    var id: String { rawValue }
}

enum InspectorItem: Equatable {
    case event(Event)
    case reminder(Reminder)
    case card(Card)
}

/// Phone-only state on top of the `Store` shared with the Mac app: check-offs that show before the server answers, and what is on screen.
@MainActor
final class Mobile: ObservableObject {
    @Published var page = Page.today
    @Published var route: Route?
    @Published var day = Calendar.current.startOfDay(for: .now)
    /// Counts check-offs, to drive haptics.
    @Published var ticks = 0
    @Published var inspectorItem: InspectorItem?
    @Published var rightRailMode: RightRailMode = .tasks
    @Published var showIpadRightRail: Bool = UserDefaults.standard.object(forKey: "ipadWeekRightRail") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showIpadRightRail, forKey: "ipadWeekRightRail") }
    }

    func openEvent(_ event: Event, regularWidth: Bool) {
        if regularWidth {
            inspectorItem = .event(event)
            rightRailMode = .inspector
            showIpadRightRail = true
        } else {
            route = .event(event)
        }
    }

    func openTask(_ task: TaskItem, regularWidth: Bool) {
        if regularWidth {
            switch task {
            case .reminder(let r): inspectorItem = .reminder(r)
            case .card(let c): inspectorItem = .card(c)
            }
            rightRailMode = .inspector
            showIpadRightRail = true
        } else {
            route = Route(task)
        }
    }

    private let store: Store
    // WebKit hands out the saved sign-in cookie reliably only once a web view exists.
    private let cookieWarmUp = WKWebView()
    private var lastActive = Calendar.current.startOfDay(for: .now)

    init(store: Store) {
        self.store = store
        store.dayCount = 7
    }

    func becameActive() async {
        let today = Calendar.current.startOfDay(for: .now)
        if today != lastActive {
            lastActive = today
            day = today
            store.anchor = today
        }
        await reload()
        await Alerts.shared.sync()
    }

    func reload(force: Bool = false) async {
        await store.refresh(force: force)
        if store.usingEventKit { await store.reloadEventKit() }
    }

    func forceRefresh(showFeedback: Bool = true) async {
        await store.forceRefresh(showFeedback: showFeedback)
    }

    /// Shows a day, loading its events if they are outside what was fetched.
    func select(_ date: Date) {
        let cal = Calendar.current
        day = cal.startOfDay(for: date)
        let offset = cal.dateComponents([.day], from: store.anchor, to: day).day ?? 0
        if offset < -2 || offset > 12 { store.jump(to: day) }
    }

    func step(days: Int) {
        select(Calendar.current.date(byAdding: .day, value: days, to: day)!)
    }

    func show(_ source: Source, _ visible: Bool) {
        if visible { store.hidden.remove(source) } else { store.hidden.insert(source) }
    }

    /// Forgets the sign-in and everything saved on the phone.
    func signOut() async {
        await store.signOut()
    }

    // MARK: Check off

    func toggle(_ task: TaskItem) async {
        let done = !task.checked
        let beforeOpen = done ? store.openTodayTaskCount() : 0
        if case .reminder(let r) = task, store.usingEventKit {
            ticks += 1
            await store.toggleEventKitReminder(r, to: done)
            return
        }
        let path: String, key: String
        switch task {
        case .reminder(let r): path = "/reminders/\(API.escape(r.id))"; key = "completed"
        case .card(let c): path = "/trello/cards/\(API.escape(c.id))"; key = "dueComplete"
        }
        ticks += 1
        mark(task, done)
        let ok = await store.write("PATCH", path, [key: done], success: "\(done ? "Completed" : "Reopened") “\(task.title)”") {
            self.mark(task, !done)
            if await !self.store.write("PATCH", path, [key: !done]) { self.mark(task, done) }
        }
        if !ok {
            mark(task, !done)
        } else if done && beforeOpen > 0 && store.openTodayTaskCount() == 0 {
            store.show("All clear for today — desk lamp resting.")
        }
    }

    private func mark(_ task: TaskItem, _ done: Bool) {
        switch task {
        case .reminder(let r):
            if let i = store.data.reminders?.items?.firstIndex(where: { $0.id == r.id }) {
                store.data.reminders?.items?[i].completed = done
            }
        case .card(let c):
            if let i = store.data.trello?.cards?.firstIndex(where: { $0.id == c.id }) {
                store.data.trello?.cards?[i].dueComplete = done
            }
        }
    }

    func toggle(_ item: CheckItem, on card: Card) async {
        let done = item.complete != true
        ticks += 1
        mark(item, card, done)
        if await !store.write("PATCH", "/trello/cards/\(API.escape(card.id))/checkItem/\(API.escape(item.id))", ["complete": done]) {
            mark(item, card, !done)
        }
    }

    private func mark(_ item: CheckItem, _ card: Card, _ done: Bool) {
        guard let c = store.data.trello?.cards?.firstIndex(where: { $0.id == card.id }),
              var lists = store.data.trello?.cards?[c].checklists else { return }
        for l in lists.indices {
            if let i = lists[l].items?.firstIndex(where: { $0.id == item.id }) { lists[l].items?[i].complete = done }
        }
        store.data.trello?.cards?[c].checklists = lists
    }

    // MARK: Tasks

    /// Every task from the sources that are switched on.
    var tasks: [TaskItem] {
        var out: [TaskItem] = []
        if !store.hidden.contains(.reminders) { out += store.reminders.map(TaskItem.reminder) }
        if !store.hidden.contains(.trello) { out += store.cards.map(TaskItem.card) }
        return out
    }
}
