// Views and view state both apps use. No AppKit or UIKit here.
import SwiftUI

/// A value a view holds, without the @State macro, which Command Line Tools can't build.
final class Box<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

/// The Repeat rows of a reminder.
struct RecurrenceEditor: View {
    @Binding var recurrence: ReminderRecurrence?
    @StateObject private var customMode = Box(false)

    private var weekdayOrder: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { ((first - 1 + $0) % 7) + 1 }
    }

    var body: some View {
        let activePreset = customMode.value && recurrence != nil
            ? ReminderRecurrence.Preset.custom
            : ReminderRecurrence.Preset.of(recurrence)

        Picker("Repeat", selection: Binding(
            get: { activePreset },
            set: { preset in
                if preset == .custom {
                    customMode.value = true
                    recurrence = preset.make(preserving: recurrence)
                } else {
                    customMode.value = false
                    recurrence = preset.make(preserving: recurrence)
                }
            }
        )) {
            ForEach(ReminderRecurrence.Preset.allCases) { preset in
                Text(preset.title).tag(preset)
            }
        }

        if let rec = recurrence, (customMode.value || ReminderRecurrence.Preset.of(rec) == .custom) {
            if rec.isComplex {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Custom Apple Reminders rule: \(rec.summary)")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Replace with Custom Rule") {
                        customMode.value = true
                        recurrence = ReminderRecurrence(
                            frequency: rec.frequency,
                            interval: rec.interval,
                            endDate: rec.endDate,
                            occurrenceCount: rec.occurrenceCount
                        )
                    }
                }
            } else {
                Picker("Frequency", selection: Binding(
                    get: { rec.frequency },
                    set: { freq in
                        var updated = rec
                        updated.frequency = freq
                        if freq != .weekly { updated.weekdays = [] }
                        recurrence = updated
                    }
                )) {
                    ForEach(ReminderRecurrence.Frequency.allCases, id: \.self) { freq in
                        Text(freq.label).tag(freq)
                    }
                }
                Stepper(
                    "Every \(rec.interval) \(rec.interval == 1 ? rec.frequency.unit : rec.frequency.pluralUnit)",
                    value: Binding(
                        get: { max(1, rec.interval) },
                        set: { value in
                            var updated = rec
                            updated.interval = max(1, value)
                            recurrence = updated
                        }
                    ),
                    in: 1...99
                )
                if rec.frequency == .weekly {
                    #if os(macOS)
                    LabeledContent("On") { weekdayButtons(rec) }
                    #else
                    // The whole row, so each of the seven days is wide enough for a thumb.
                    weekdayButtons(rec)
                    #endif
                }
            }
        }

        if let rec = recurrence, !rec.isComplex {
            let endTag = rec.endDate != nil ? 1 : (rec.occurrenceCount != nil ? 2 : 0)
            Picker("End repeat", selection: Binding(
                get: { endTag },
                set: { tag in
                    var updated = rec
                    if tag == 0 {
                        updated.endDate = nil
                        updated.occurrenceCount = nil
                    } else if tag == 1 {
                        updated.endDate = updated.endDate ?? Calendar.current.date(byAdding: .month, value: 1, to: .now)!
                        updated.occurrenceCount = nil
                    }
                    recurrence = updated
                }
            )) {
                Text("Never").tag(0)
                Text("On Date").tag(1)
                if let count = rec.occurrenceCount {
                    Text("After \(count) time\(count == 1 ? "" : "s")").tag(2)
                }
            }
            if let endDate = rec.endDate {
                DatePicker(
                    "End date",
                    selection: Binding(
                        get: { endDate },
                        set: { date in
                            var updated = rec
                            updated.endDate = date
                            updated.occurrenceCount = nil
                            recurrence = updated
                        }
                    ),
                    displayedComponents: .date
                )
            }
        }
    }

    private func weekdayButtons(_ rec: ReminderRecurrence) -> some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        return HStack(spacing: 4) {
            ForEach(weekdayOrder, id: \.self) { day in
                let selected = rec.weekdays.contains(day)
                Button {
                    var updated = rec
                    var days = Set(updated.weekdays)
                    if selected { days.remove(day) } else { days.insert(day) }
                    updated.weekdays = days.sorted()
                    recurrence = updated
                } label: {
                    Text(symbols[day - 1])
                        .font(.caption.weight(.semibold))
                        #if os(macOS)
                        .frame(width: 24, height: 24)
                        #else
                        .frame(maxWidth: .infinity, minHeight: 44)
                        #endif
                        .foregroundStyle(selected ? Color.canvas : Color.parchment)
                        .background(selected ? Color.brass : Color.primary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// On a time-block event: what it was booked for.
struct LinkedItemSection: View {
    let block: Timeblock
    let open: (Card) -> Void
    let markDone: () -> Void
    @EnvironmentObject var store: Store

    var body: some View {
        if block.cardId.isEmpty {
            // Nothing to open or finish: the reminder is checked off where reminders are.
            Section { LabeledContent("Reminder", value: block.reminderTitle ?? "Reminder") }
        } else {
            let card = store.allCards.first { $0.id == block.cardId }
            let name = card?.name ?? block.cardName ?? "Trello card"
            let done = block.completed == true || card?.dueComplete == true
            Section("Linked card") {
                #if os(macOS)
                LabeledContent(name) {
                    if let card { Button("Open") { open(card) } }
                    if done { Text("Done").foregroundStyle(Color.personal) } else { Button("Mark Done", action: markDone) }
                }
                #else
                Text(name)
                if done {
                    Label("Done", systemImage: "checkmark.square.fill").foregroundStyle(Color.personal)
                } else {
                    Button("Mark done", systemImage: "square", action: markDone)
                }
                if let card { Button("Open card", systemImage: "rectangle.portrait.on.rectangle.portrait") { open(card) } }
                #endif
            }
        }
    }
}

/// What Quick capture holds and does. Each app lays it out its own way.
@MainActor
final class CaptureModel: ObservableObject {
    @Published var kind: CaptureKind
    @Published var draft: EventDraft
    /// The Quick sentence.
    @Published var line: String
    @Published var listID: String
    @Published var hasDue = false
    @Published var reminderAllDay = false
    @Published var recurrence: ReminderRecurrence?
    @Published var saving = false
    /// How the server reads the typed line.
    @Published var preview = ""
    /// Items read from a Quick sentence, waiting to be confirmed.
    @Published var review: [CaptureItem] = []

    init(kind: CaptureKind, draft: EventDraft, line: String = "") {
        self.kind = kind
        self.draft = draft
        self.line = line
        listID = kind == .reminder ? NewItemDefaults.reminderList ?? "" : ""
    }

    private var title: String { kind == .quick ? line : draft.title }

    var ready: Bool {
        !saving && (kind == .ooo || !title.trimmingCharacters(in: .whitespaces).isEmpty) && (kind != .card || !listID.isEmpty)
            && !(kind == .quick && review.contains { $0.kind == .card && $0.listID == nil })
    }

    /// Quick uses the on-device model when there is one, and the server's parser otherwise.
    /// Tags other than the account keep the server's exact meaning.
    var smart: Bool { SmartCapture.isAvailable && !line.contains("#") && preview.isEmpty }

    var saveLabel: String {
        if saving { return "Working…" }
        if kind != .quick { return "Save" }
        if !review.isEmpty { return "Add \(review.count)" }
        return smart ? "Review" : "Save"
    }

    func switched(to new: CaptureKind) {
        draft.switchOOO(new == .ooo)
        listID = new == .reminder ? NewItemDefaults.reminderList ?? "" : ""
    }

    /// The line changed, so what was read from it no longer holds.
    func lineChanged() {
        review = []
        preview = ""
    }

    /// Shows how the server reads the typed line, before anything is saved (Self-Hosted mode).
    func readBack() async {
        guard LumettoMode.current == .selfHosted else { preview = ""; return }
        let text = line.trimmingCharacters(in: .whitespaces)
        preview = ""
        guard !text.isEmpty else { return }
        struct Parsed: Decodable { var title: String; var summary: String }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let raw = try await API.send("POST", "/capture/parse", body: ["text": text, "defaultAccount": NewItemDefaults.account])
            let parsed = try JSONDecoder().decode(Parsed.self, from: raw)
            try Task.checkCancellation()
            preview = "\(parsed.title) — \(parsed.summary)"
        } catch {}
    }

    private func readSentence(_ store: Store, reviewing: @escaping () -> Void) {
        let text = line
        saving = true
        Task {
            var items = (try? await SmartCapture.parse(text)) ?? []
            for i in items.indices where items[i].kind == .card { items[i].listID = store.boards.first?.lists?.first?.id }
            saving = false
            guard text == line else { return }
            review = items
            // If the model can't read it, offer the server's reading instead.
            if items.isEmpty { await readBack() } else { reviewing() }
        }
    }

    /// Safe ID-keyed binding so shrinking or clearing `review` during Form teardown cannot crash with index-out-of-range.
    func binding(for item: CaptureItem) -> Binding<CaptureItem> {
        Binding(
            get: { [weak self] in
                self?.review.first(where: { $0.id == item.id }) ?? item
            },
            set: { [weak self] updated in
                guard let self, let index = self.review.firstIndex(where: { $0.id == item.id }) else { return }
                self.review[index] = updated
            }
        )
    }

    /// `reviewing` runs when items are waiting to be confirmed, `done` once everything is saved.
    func save(_ store: Store, reviewing: @escaping () -> Void = {}, done: @escaping () -> Void) {
        if kind == .quick {
            if !review.isEmpty {
                saving = true
                let pending = review
                Task {
                    let failed = await store.add(pending)
                    saving = false
                    if failed.isEmpty {
                        done()
                    } else {
                        review = failed
                    }
                }
                return
            }
            if smart { return readSentence(store, reviewing: reviewing) }
        }
        if kind == .reminder && store.usingEventKit {
            saving = true
            Task {
                let ok = await store.createReminder(
                    title: draft.title,
                    listId: listID.isEmpty ? nil : listID,
                    due: hasDue ? draft.start : nil,
                    allDay: reminderAllDay,
                    recurrence: hasDue ? recurrence : nil
                )
                if ok { done() }
                saving = false
            }
            return
        }
        var path = "/calendar/events"
        var body: [String: Any]
        switch kind {
        case .quick:
            path = "/capture"
            body = ["text": line, "defaultAccount": NewItemDefaults.account]
        case .event, .ooo:
            var d = draft
            // The phone's form has no account choice for Out of Office.
            #if !os(macOS)
            if kind == .ooo { d.account = "work" }
            #endif
            body = d.body(ooo: kind == .ooo)
        case .reminder:
            path = "/reminders"
            body = ["title": draft.title]
            if !listID.isEmpty { body["listId"] = listID }
        case .card:
            path = "/trello/cards"
            body = ["name": draft.title, "listId": listID]
        }
        if (kind == .reminder || kind == .card) && hasDue { body["due"] = draft.start.ISO8601Format() }
        saving = true
        let saved = kind == .quick && !preview.isEmpty ? preview : title.isEmpty ? "Out of Office" : title
        Task {
            if await store.write("POST", path, body, success: "Saved “\(saved)”") { done() }
            saving = false
        }
    }
}

/// Another address for the server, and an API token, both optional.
struct ServerSettings: View {
    var changed: () -> Void
    @StateObject private var address = Box(API.credentials.server ?? "")
    @StateObject private var token = Box("")
    @StateObject private var hasToken = Box(API.credentials.token != nil)
    @StateObject private var message = Box<String?>(nil)

    var body: some View {
        Section {
            TextField("Address", text: $address.value, prompt: Text(ServerAddress.usual.host() ?? ""))
                .autocorrectionDisabled()
                #if !os(macOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            SecureField("API token", text: $token.value, prompt: Text(hasToken.value ? "Saved" : "Optional, starts lm_"))
            Button("Save server settings", action: save)
            if hasToken.value || API.credentials.server != nil {
                Button("Forget token and use the usual server", role: .destructive) {
                    address.value = ""
                    token.value = ""
                    API.update { $0 = Credentials() }
                    done("Back to the usual server. Sign in again if asked.")
                }
            }
        } header: {
            Text("Server")
        } footer: {
            Text(message.value ?? "Leave empty unless you reach Lumetto another way, such as over Tailscale.")
        }
    }

    private func save() {
        let typed = address.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = typed.isEmpty ? nil : ServerAddress.url(typed)
        guard typed.isEmpty || url != nil else {
            message.value = "Use https, or http only for a local or Tailscale address."
            return
        }
        let server = url.flatMap { $0 == ServerAddress.usual ? nil : $0.absoluteString }
        let new = token.value.trimmingCharacters(in: .whitespacesAndNewlines)
        API.update {
            // A cookie or token belongs to the server it was made for.
            if $0.server != server { ($0.cookie, $0.token) = (nil, nil) }
            $0.server = server
            if !new.isEmpty { $0.token = new }
        }
        address.value = server ?? ""
        token.value = ""
        done("Saved")
    }

    private func done(_ text: String) {
        hasToken.value = API.credentials.token != nil
        message.value = text
        changed()
    }
}

extension TaskItem {
    var notes: String? {
        switch self {
        case .reminder(let r): r.notes
        case .card(let c): c.desc
        }
    }
}

extension Store {
    /// The meeting going on, or the next one later today.
    func nextMeeting(after now: Date) -> Event? { events.nextMeeting(after: now) }

    /// Today's events and the newest overview, only reading: nothing waiting is sent and nothing
    /// on screen changes. Falls back to the saved copy. Nil when there is neither.
    func glance() async -> (events: [Event], overview: Overview)? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now), tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        if isLocalMode {
            if let fresh = try? await dataSource.fetchOverview(start: today, end: tomorrow, days: 1, force: false) {
                return (shown(fresh.calendar?.events ?? []), fresh)
            }
            if let saved = savedOverview() {
                return (shown(saved.calendar?.events ?? []), saved)
            }
            return nil
        }
        let query = ["allCalendars": "1", "days": "1", "start": today.ISO8601Format(), "end": tomorrow.ISO8601Format()]
        var fresh: Overview?
        if let raw = try? await API.send("GET", "/overview", query: query, timeout: 10) {
            fresh = try? JSONDecoder().decode(Overview.self, from: raw)
        }
        guard let overview = (fresh ?? savedOverview()).map(withPending) else { return nil }
        var found = overview.calendar?.events ?? []
        if useICloud { found += await iCloud.fetch(from: today, to: tomorrow).events }
        return (shown(found), overview)
    }

    /// What can be done with this many minutes, soonest first.
    func gotTime(_ budget: Int) -> (all: [TaskItem], now: [TaskItem], ahead: [TaskItem], unsure: [TaskItem]) {
        Store.gotTime(budget, reminders: reminders, cards: cards)
    }

    static func gotTime(_ budget: Int, reminders: [Reminder], cards: [Card])
        -> (all: [TaskItem], now: [TaskItem], ahead: [TaskItem], unsure: [TaskItem]) {
        let shortlist = reminders.map(TaskItem.reminder).filter { !GotTime.isShoppingList($0.context) }
        // A card with no date is usually reference material or backlog.
        let dated = cards.map(TaskItem.card).filter { $0.due != nil }
        let all = (shortlist + dated)
            .filter { !$0.done && GotTime.possible($0.title) }
            .sorted { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
        let horizon = Calendar.current.date(byAdding: .day, value: 14, to: .now)!
        let soon = all.filter { ($0.due ?? .distantFuture) <= horizon }
        let later = all.filter { ($0.due ?? .distantFuture) > horizon }
        let fits = { (task: TaskItem) in GotTime.fits(task.title, notes: task.notes, in: budget) }
        let now = soon.filter(fits)
        let ahead = now.count < 5 ? Array(later.filter(fits).prefix(8)) : []
        let unsure = soon.filter { GotTime.estimate($0.title, notes: $0.notes)?.minutes == GotTime.unknown }.prefix(5)
        return (all, now, ahead, Array(unsure))
    }
}

/// The openings for one task, and booking one of them.
@MainActor final class FindTimeModel: ObservableObject {
    struct Opening: Identifiable {
        var start: Date
        var end: Date
        var id: Date { start }
    }

    @Published var openings: [Opening]?
    @Published var problem: String?
    @Published var booking = false

    var days: [(day: Date, openings: [Opening])] {
        Dictionary(grouping: openings ?? []) { Calendar.current.startOfDay(for: $0.start) }
            .map { (day: $0.key, openings: $0.value) }.sorted { $0.day < $1.day }
    }

    func load(_ store: Store, minutes: Int, anyTime: Bool, close: () -> Void) async {
        openings = nil
        problem = nil
        if store.isLocalMode {
            let cal = Calendar.current
            let start = cal.startOfDay(for: .now)
            let until = cal.date(byAdding: .day, value: 15, to: start)!
            let fetched = await store.fetchLocalEvents(from: start, to: until)
            if Task.isCancelled { return }
            let res = SchedulingEngine.findFreeSlots(
                events: fetched.events.filter { store.isVisible($0) },
                timeZone: .current,
                startDate: start,
                days: 5,
                durationMinutes: minutes,
                workStartHour: anyTime ? 8 : 9,
                workEndHour: anyTime ? 22 : 16,
                includeWeekends: anyTime
            )
            let length = Double(minutes) * 60, stride = max(length, 2 * 3600)
            var perDay: [Date: Int] = [:]
            var found: [Opening] = []
            for slot in res.slots {
                var cursor = slot.start
                let limit = slot.start.addingTimeInterval(Double(slot.availableMinutes) * 60)
                while cursor.addingTimeInterval(length) <= limit {
                    let end = cursor.addingTimeInterval(length)
                    let day = cal.startOfDay(for: cursor)
                    if perDay[day, default: 0] < 4 {
                        found.append(Opening(start: cursor, end: end))
                        perDay[day, default: 0] += 1
                    }
                    cursor = cursor.addingTimeInterval(stride)
                }
            }
            openings = found
            return
        }
        var query = ["days": "5", "duration": String(minutes)]
        if anyTime { query.merge(["workStart": "8", "workEnd": "22", "includeWeekends": "true"]) { $1 } }
        do {
            struct Gap: Decodable { var start: String; var availableMinutes: Int }
            struct Found: Decodable { var slots: [Gap] }
            let raw = try await API.send("GET", "/calendar/free-slots", query: query)
            let gaps = try JSONDecoder().decode(Found.self, from: raw).slots
            let cal = Calendar.current
            // The server doesn't see iCloud calendars, so step around those events here.
            var busy: [(Date, Date)] = []
            if store.useICloud {
                let until = cal.date(byAdding: .day, value: 15, to: .now)!
                busy = await store.iCloud.fetch(from: cal.startOfDay(for: .now), to: until).events.compactMap {
                    guard $0.allDay != true, let start = $0.startDate, let end = $0.endDate else { return nil }
                    return (start.addingTimeInterval(-900), end.addingTimeInterval(900))
                }
                .sorted { $0.0 < $1.0 }
            }
            if Task.isCancelled { return }
            let length = Double(minutes) * 60, stride = max(length, 2 * 3600)
            var perDay: [Date: Int] = [:]
            var found: [Opening] = []
            for gap in gaps {
                guard var start = DateParser.parse(gap.start) else { continue }
                let limit = start.addingTimeInterval(Double(gap.availableMinutes) * 60)
                while start.addingTimeInterval(length) <= limit {
                    let end = start.addingTimeInterval(length)
                    if let clash = busy.first(where: { $0.0 < end && $0.1 > start }) {
                        start = Date(timeIntervalSinceReferenceDate: (clash.1.timeIntervalSinceReferenceDate / 900).rounded(.up) * 900)
                        continue
                    }
                    let day = cal.startOfDay(for: start)
                    if perDay[day, default: 0] < 4 {
                        found.append(Opening(start: start, end: end))
                        perDay[day, default: 0] += 1
                    }
                    start = start.addingTimeInterval(stride)
                }
            }
            openings = found
        } catch is NeedsSignIn {
            close()
            store.needsSignIn = true
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    /// A card gets a block linked to it; a reminder gets a plain event with its name.
    func book(_ opening: Opening, for task: TaskItem, on account: String, store: Store, close: @escaping () -> Void) {
        booking = true
        let start = opening.start.ISO8601Format(), end = opening.end.ISO8601Format()
        Task {
            defer { booking = false }
            if store.isLocalMode {
                let target = store.writableCalendars.first { $0.account == account } ?? store.writableCalendars.first
                let targetAccount = target?.account ?? account
                do {
                    let created = try await store.dataSource.createEvent(CalendarEventInput(
                        account: targetAccount,
                        calendarId: target?.id,
                        summary: task.title,
                        start: opening.start,
                        end: opening.end,
                        allDay: false
                    ))
                    let eventKey = "event:\(created.account ?? targetAccount):\(created.id)"
                    if case .card(let card) = task {
                        store.dataSource.saveTimeblockLink(Timeblock(
                            eventKey: eventKey, cardId: card.id, cardName: task.title, completed: false,
                            source: "trello", eventId: created.id, account: created.account ?? targetAccount,
                            calendarId: created.calendarId, summary: task.title, start: created.start, end: created.end
                        ))
                    }
                    close()
                    store.show("Blocked \(opening.start.formatted(.dateTime.weekday(.wide))) \(opening.start.clock)") {
                        store.dataSource.deleteTimeblockLink(eventKey: eventKey)
                        await store.write("DELETE", store.eventPath(created))
                    }
                    await store.refresh()
                } catch {
                    problem = error.localizedDescription
                    openings = []
                }
                return
            }
            do {
                let path: String, body: [String: Any]
                if case .card(let card) = task {
                    path = "/timeblocks"
                    body = ["cardId": card.id, "cardName": task.title, "account": account,
                            "start": start, "end": end, "summary": task.title]
                } else {
                    path = "/calendar/events"
                    body = ["account": account, "summary": task.title, "start": start, "end": end, "allDay": false]
                }
                let raw = try await API.send("POST", path, body: body)
                let reply = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
                var undo: (() async -> Void)?
                if let key = (reply?["link"] as? [String: Any])?["eventKey"] as? String {
                    undo = {
                        do {
                            _ = try await API.send("DELETE", "/timeblocks/\(API.escape(key))", query: ["deleteEvent": "true"])
                            await store.refresh()
                        } catch {
                            store.show(error.localizedDescription, isError: true)
                        }
                    }
                } else if let id = reply?["id"] as? String {
                    let calendar = reply?["calendarId"] as? String ?? "primary"
                    undo = { await store.write("DELETE", "/calendar/events/\(account)/\(API.escape(calendar))/\(API.escape(id))") }
                }
                close()
                store.show("Blocked \(opening.start.formatted(.dateTime.weekday(.wide))) \(opening.start.clock)", undo: undo)
                await store.refresh()
            } catch is NeedsSignIn {
                close()
                store.needsSignIn = true
            } catch {
                problem = error.localizedDescription
                openings = []
            }
        }
    }
}

extension Date {
    var clock: String { formatted(date: .omitted, time: .shortened) }
}
