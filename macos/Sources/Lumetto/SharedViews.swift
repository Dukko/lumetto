// Views and view state both apps use. No AppKit or UIKit here.
import SwiftUI
import UniformTypeIdentifiers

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
        listID = kind == .reminder ? NewItemDefaults.reminderList ?? "" : (kind == .card ? NewItemDefaults.trelloListId ?? "" : "")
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
        listID = new == .reminder ? NewItemDefaults.reminderList ?? "" : (new == .card ? NewItemDefaults.trelloListId ?? "" : "")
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
            for i in items.indices where items[i].kind == .card { items[i].listID = store.defaultTrelloListID }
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

/// Another address for the server, an optional API token, and optional Cloudflare Access Service
/// Token credentials for permanent non-interactive login. Uses Box/@StateObject (no @State in SPM).
struct ServerSettings: View {
    var changed: () -> Void
    @StateObject private var address = Box(API.credentials.server ?? "")
    @StateObject private var token = Box("")
    @StateObject private var hasToken = Box(API.credentials.token != nil)
    @StateObject private var cfClientId = Box(API.credentials.cfAccessClientId ?? "")
    @StateObject private var cfClientSecret = Box("")
    @StateObject private var hasCFSecret = Box(API.credentials.cfAccessClientSecret != nil)
    @StateObject private var testing = Box(false)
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
        } header: {
            Text("Server")
        } footer: {
            Text("Leave empty unless you reach Lumetto another way, such as over Tailscale.")
        }

        Section {
            TextField("CF Client ID", text: $cfClientId.value, prompt: Text("Optional, ends .access"))
                .autocorrectionDisabled()
                #if !os(macOS)
                .textInputAutocapitalization(.never)
                #endif
            SecureField("CF Client Secret", text: $cfClientSecret.value, prompt: Text(hasCFSecret.value ? "Saved" : "Optional client secret"))
                .autocorrectionDisabled()
                #if !os(macOS)
                .textInputAutocapitalization(.never)
                #endif
            if API.credentials.hasCFAccessServiceToken {
                Label("Permanent Cloudflare Access token saved", systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(Color.personal)
            }
            Button {
                saveAndTest()
            } label: {
                HStack(spacing: 8) {
                    if testing.value { ProgressView().controlSize(.small) }
                    Text(testing.value ? "Saving & Testing…" : "Save & Test Server Settings")
                }
            }
            .disabled(testing.value)
            if hasCFSecret.value || !cfClientId.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Clear Cloudflare token", role: .destructive) {
                    cfClientId.value = ""
                    cfClientSecret.value = ""
                    API.update {
                        $0.cfAccessClientId = nil
                        $0.cfAccessClientSecret = nil
                    }
                    hasCFSecret.value = false
                    done("Cleared Cloudflare Access token. Browser sign-in will be used.")
                }
            }
            if hasToken.value || hasCFSecret.value || API.credentials.server != nil {
                Button("Forget token and use the usual server", role: .destructive) {
                    address.value = ""
                    token.value = ""
                    cfClientId.value = ""
                    cfClientSecret.value = ""
                    API.update { $0 = Credentials() }
                    done("Back to the usual server. Sign in again if asked.")
                }
            }
        } header: {
            Text("Cloudflare Access (Permanent Login)")
        } footer: {
            Text(message.value ?? "Paste a Cloudflare Zero Trust Service Token (Client ID & Secret) backed by a Service Auth policy to stay signed in without periodic browser logins.")
        }
    }

    private func saveAndTest() {
        let typed = address.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = typed.isEmpty ? nil : ServerAddress.url(typed)
        guard typed.isEmpty || url != nil else {
            message.value = "Use https, or http only for a local or Tailscale address."
            return
        }
        let server = url.flatMap { $0 == ServerAddress.usual ? nil : $0.absoluteString }
        let newToken = token.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedId = cfClientId.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSecret = cfClientSecret.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let serverChanged = API.credentials.server != server
        let existingSecret = serverChanged ? nil : API.credentials.cfAccessClientSecret
        let willHaveId = !typedId.isEmpty
        let willHaveSecret = !newSecret.isEmpty || (willHaveId && existingSecret != nil)
        if willHaveId != willHaveSecret {
            message.value = "Enter both CF Client ID and CF Client Secret."
            return
        }

        API.update {
            // Credentials belong to the server they were made for.
            if serverChanged {
                $0.cookie = nil
                $0.token = nil
                $0.cfAccessClientId = nil
                $0.cfAccessClientSecret = nil
            }
            $0.server = server
            if !newToken.isEmpty { $0.token = newToken }
            if typedId.isEmpty {
                $0.cfAccessClientId = nil
                $0.cfAccessClientSecret = nil
            } else {
                $0.cfAccessClientId = typedId
                if !newSecret.isEmpty { $0.cfAccessClientSecret = newSecret }
                $0.cookie = nil
            }
        }
        address.value = server ?? ""
        token.value = ""
        cfClientSecret.value = ""
        hasToken.value = API.credentials.token != nil
        hasCFSecret.value = API.credentials.cfAccessClientSecret != nil

        guard server != nil || API.credentials.hasCFAccessServiceToken else {
            done("Saved")
            return
        }
        testing.value = true
        message.value = "Testing connection…"
        Task { @MainActor in
            defer { testing.value = false }
            do {
                try await API.testConnection()
                WidgetBridge.reload()
                done("Saved & connected")
            } catch is NeedsSignIn {
                if API.credentials.hasCFAccessServiceToken {
                    done("Saved, but Cloudflare asked to sign in — verify your Access app has a Service Auth policy for this token.")
                } else {
                    done("Saved — sign in when prompted.")
                }
            } catch {
                done("Saved — couldn’t reach server: \(error.localizedDescription)")
            }
        }
    }

    private func done(_ text: String) {
        hasToken.value = API.credentials.token != nil
        hasCFSecret.value = API.credentials.cfAccessClientSecret != nil
        message.value = text
        changed()
    }
}

/// Compact Service Token form shown inside the Sign-In sheet on macOS and iOS.
/// Uses Box/@StateObject (no @State in SPM targets).
struct ServiceTokenSignInView: View {
    let onSignedIn: () -> Void
    @StateObject private var clientId = Box(API.credentials.cfAccessClientId ?? "")
    @StateObject private var clientSecret = Box("")
    @StateObject private var busy = Box(false)
    @StateObject private var message = Box<String?>(nil)

    private var hasSavedSecret: Bool { API.credentials.cfAccessClientSecret != nil }

    var body: some View {
        Form {
            Section {
                TextField("CF Client ID", text: $clientId.value, prompt: Text("Ends in .access"))
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("CF Client Secret", text: $clientSecret.value, prompt: Text(hasSavedSecret ? "Saved — paste to replace" : "Client secret"))
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button {
                    connect()
                } label: {
                    HStack(spacing: 8) {
                        if busy.value { ProgressView().controlSize(.small) }
                        Text(busy.value ? "Verifying…" : "Save & Connect")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.brass)
                .disabled(busy.value)
            } header: {
                Text("Cloudflare Access Service Token")
            } footer: {
                Text(message.value ?? "Create a Service Token in Cloudflare Zero Trust, attach it to your Lumetto Access app with a Service Auth policy, and paste both values here to stay permanently signed in.")
                    .foregroundStyle(message.value != nil ? Color.danger : .secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func connect() {
        let id = clientId.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = clientSecret.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalSecret = secret.isEmpty ? API.credentials.cfAccessClientSecret : secret
        guard !id.isEmpty, let finalSecret, !finalSecret.isEmpty else {
            message.value = "Enter both CF Client ID and CF Client Secret."
            return
        }
        API.update {
            $0.cfAccessClientId = id
            $0.cfAccessClientSecret = finalSecret
            $0.cookie = nil
        }
        busy.value = true
        message.value = nil
        Task { @MainActor in
            defer { busy.value = false }
            do {
                try await API.testConnection()
                clientSecret.value = ""
                WidgetBridge.reload()
                onSignedIn()
            } catch is NeedsSignIn {
                message.value = "Cloudflare rejected this token. Confirm your Access app has a Service Auth policy (not Allow) covering this Service Token."
            } catch {
                message.value = "Could not connect: \(error.localizedDescription)"
            }
        }
    }
}

/// Sign-in sheet picker allowing switch between Browser Sign In and permanent Service Token.
struct SignInSheetContent: View {
    let onSignedIn: () -> Void
    @StateObject private var mode = Box(API.credentials.hasCFAccessServiceToken ? 1 : 0)

    var body: some View {
        VStack(spacing: 0) {
            Picker("Sign-in method", selection: $mode.value) {
                Text("Browser Sign In").tag(0)
                Text("Service Token").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            if mode.value == 0 {
                SignInView(onSignedIn: onSignedIn)
            } else {
                ServiceTokenSignInView(onSignedIn: onSignedIn)
            }
        }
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

    /// A Trello card updates its due time directly (no calendar event); a reminder gets a plain event.
    func book(_ opening: Opening, for task: TaskItem, on account: String, store: Store, close: @escaping () -> Void) {
        booking = true
        let start = opening.start.ISO8601Format(), end = opening.end.ISO8601Format()
        Task {
            defer { booking = false }
            if case .card(let card) = task {
                let path = "/trello/cards/\(API.escape(card.id))"
                let oldDue: Any = card.due ?? NSNull()
                let ok = await store.write(
                    "PATCH",
                    path,
                    ["due": start],
                    success: "Scheduled \(opening.start.formatted(.dateTime.weekday(.wide))) \(opening.start.clock)"
                ) {
                    await store.write("PATCH", path, ["due": oldDue])
                }
                if ok {
                    close()
                } else {
                    problem = store.error ?? "Couldn’t update card due time."
                }
                return
            }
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
                let path = "/calendar/events"
                let body: [String: Any] = ["account": account, "summary": task.title, "start": start, "end": end, "allDay": false]
                let raw = try await API.send("POST", path, body: body)
                let reply = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
                var undo: (() async -> Void)?
                if let id = reply?["id"] as? String {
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

#if !WIDGET
/// Brief warm-brass ember burst rendered over a checkbox when a task is completed.
struct TaskSparkBurst: View {
    let trigger: Int
    var tint: Color = .brass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var phase = Box<CGFloat>(0)
    @StateObject private var visible = Box(false)

    var body: some View {
        ZStack {
            if visible.value {
                if reduceMotion {
                    Circle()
                        .fill(tint.opacity(0.36 * (1 - phase.value)))
                        .frame(width: 24, height: 24)
                } else {
                    Circle()
                        .strokeBorder(tint.opacity(0.85 * (1 - phase.value)), lineWidth: 1.5)
                        .scaleEffect(0.45 + 1.3 * phase.value)
                        .frame(width: 20, height: 20)
                    ForEach(0..<6, id: \.self) { index in
                        Capsule()
                            .fill(tint.opacity(0.95 * (1 - phase.value)))
                            .frame(width: 2.2, height: 5.5)
                            .offset(y: -(5.5 + 9.5 * phase.value))
                            .rotationEffect(.degrees(Double(index) * 60.0))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) { _, newValue in
            guard newValue > 0 else { return }
            phase.value = 0
            visible.value = true
            let duration: Double = reduceMotion ? 0.28 : 0.40
            withAnimation(.easeOut(duration: duration)) {
                phase.value = 1
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(duration * 1000) + 40))
                if phase.value >= 1 { visible.value = false }
            }
        }
    }
}

/// Quiet breathing warm-brass dot anchored at the leading edge of the current-time rule.
struct NowEmberDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var bright = Box(false)

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.brass.opacity(reduceMotion ? 0.22 : (bright.value ? 0.34 : 0.14)))
                .frame(width: 14, height: 14)
            Circle()
                .fill(Color.brass)
                .frame(width: 7, height: 7)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 3.6).repeatForever(autoreverses: true)) {
                bright.value = true
            }
        }
    }
}

/// Soft study-lamp spotlight dimming everything outside `[now - 15m, now + 3h]` on Today.
struct LampBeamOverlay: View {
    let day: Date
    let firstHour: Int
    let lastHour: Int
    let hourHeight: CGFloat
    let active: Bool
    var gutter: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if active {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                GeometryReader { geo in
                    let width = max(0, geo.size.width - gutter)
                    let height = geo.size.height
                    Group {
                        if let range = LampFocusWindow.minuteRange(on: day, now: context.date, firstHour: firstHour, lastHour: lastHour) {
                            let topY = max(0, CGFloat(range.lowerBound - firstHour * 60) / 60 * hourHeight)
                            let bottomY = min(height, CGFloat(range.upperBound - firstHour * 60) / 60 * hourHeight)
                            let beamH = max(0, bottomY - topY)
                            ZStack(alignment: .topLeading) {
                                if topY > 0 {
                                    LinearGradient(
                                        colors: [Color.canvas.opacity(0.62), Color.canvas.opacity(0.56), Color.canvas.opacity(0.28)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    .frame(width: width, height: topY)
                                }
                                if beamH > 0 {
                                    ZStack(alignment: .bottomTrailing) {
                                        LinearGradient(
                                            colors: [Color.brass.opacity(0.11), Color.brass.opacity(0.055), Color.brass.opacity(0.02)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                        Text("+3h")
                                            .font(.caption2.weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(Color.brass.opacity(0.86))
                                            .padding(.trailing, 8)
                                            .padding(.bottom, 5)
                                    }
                                    .frame(width: width, height: beamH)
                                    .overlay(alignment: .top) {
                                        Color.brass.opacity(0.32).frame(height: 1)
                                    }
                                    .overlay(alignment: .bottom) {
                                        Color.brass.opacity(0.28).frame(height: 1)
                                    }
                                    .offset(y: topY)
                                }
                                if bottomY < height {
                                    LinearGradient(
                                        colors: [Color.canvas.opacity(0.28), Color.canvas.opacity(0.56), Color.canvas.opacity(0.62)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    .frame(width: width, height: height - bottomY)
                                    .offset(y: bottomY)
                                }
                            }
                            .offset(x: gutter)
                        } else {
                            Color.canvas.opacity(0.56)
                                .frame(width: width, height: height)
                                .offset(x: gutter)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .opacity.animation(.easeOut(duration: 0.25)))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Grounded landing shadow rendered underneath a dragged task, Trello card, or calendar event.
struct DropLandingShadow: View {
    let tint: Color
    let timeLabel: String
    var title: String? = nil
    var isTask: Bool = false
    var isCard: Bool = false
    var flipPillBelow: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        shape
            .fill(Color.canvas.opacity(0.62))
            .overlay(shape.fill(tint.opacity(0.16)))
            .shadow(color: Color.black.opacity(0.16), radius: 6, x: 0, y: 3)
            .overlay {
                shape.strokeBorder(
                    tint.opacity(0.85),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                )
            }
            .overlay(alignment: .topLeading) {
                if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 4) {
                        if isTask && isCard {
                            RoundedRectangle(cornerRadius: 2)
                                .strokeBorder(tint.opacity(0.85), lineWidth: 1.25)
                                .frame(width: 8, height: 8)
                        } else if isTask {
                            Circle()
                                .strokeBorder(tint.opacity(0.85), lineWidth: 1.25)
                                .frame(width: 8, height: 8)
                        } else {
                            Circle()
                                .fill(tint.opacity(0.85))
                                .frame(width: 6, height: 6)
                        }
                        Text(title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.parchment.opacity(0.68))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
            }
            .overlay(alignment: flipPillBelow ? .bottomLeading : .topLeading) {
                Text(timeLabel)
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundStyle(Color.canvas)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(tint, in: Capsule())
                    .shadow(color: Color.black.opacity(0.18), radius: 3, x: 0, y: 1)
                    .offset(x: 4, y: flipPillBelow ? 11 : -11)
            }
            .allowsHitTesting(false)
    }
}

/// Inline status strip shown while Lamp Focus is active.
struct LampFocusBanner: View {
    @EnvironmentObject var store: Store

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            HStack(spacing: 8) {
                Image(systemName: "lamp.desk.fill")
                    .foregroundStyle(Color.brass)
                Text("Lamp Focus · Next 3 hours")
                    .fontWeight(.semibold)
                Text(LampFocusWindow.windowLabel(now: context.date))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Button("Turn Off") {
                    withAnimation(.snappy) { store.lampFocus = false }
                }
                #if os(macOS)
                .buttonStyle(.link)
                #else
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.brass)
                #endif
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.brass.opacity(0.11))
        }
    }
}

#if os(macOS)
/// Calm brass-tinted strip offering one-click Join for a meeting happening now or starting within 15 minutes.
struct LiveMeetingStrip: View {
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    @StateObject private var copied = Box(false)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            if let event = store.events.joinableImminentMeeting(at: now, within: 15 * 60),
               let url = event.meetingURL,
               let start = event.startDate,
               let end = event.endDate {
                let live = start <= now
                let mins = max(1, Int((start.timeIntervalSince(now) / 60).rounded(.up)))
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.brass)
                        .frame(width: 7, height: 7)
                    Button {
                        store.editor = .event(event)
                    } label: {
                        HStack(spacing: 6) {
                            Text(event.summary ?? "Untitled meeting")
                                .fontWeight(.semibold)
                                .lineLimit(1)
                            Text(live ? "Now · until \(end.clock)" : "Starts in \(mins) min")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 8)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        copied.value = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1500))
                            copied.value = false
                        }
                    } label: {
                        Image(systemName: copied.value ? "checkmark" : "doc.on.doc")
                            .foregroundStyle(copied.value ? Color.brass : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(copied.value ? "Copied meeting link" : "Copy meeting link")
                    .accessibilityLabel(copied.value ? "Copied meeting link" : "Copy meeting link")
                    Button {
                        openURL(url)
                    } label: {
                        Label(event.meetingShortJoinLabel, systemImage: "video.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.brass)
                    .controlSize(.small)
                    .help(event.meetingJoinLabel)
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.brass.opacity(0.11))
            }
        }
    }
}
#endif

/// Quiet warm desk-lamp empty state when nothing remains due today.
struct AllClearLampView: View {
    var title: String = "All clear for today"
    var subtitle: String = "Nothing left on your desk — enjoy the quiet."

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.brass.opacity(0.24), Color.brass.opacity(0)],
                            center: .center,
                            startRadius: 2,
                            endRadius: 34
                        )
                    )
                    .frame(width: 68, height: 68)
                Image(systemName: "lamp.desk.fill")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(Color.brass)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.parchment)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }
}

/// Persists which What's New build highlight sheet has been acknowledged on this device.
@MainActor
enum WhatsNewState {
    static let seenKey = "whatsNew.lastSeenBuild"
    static let launchedKey = "lumetto.hasLaunchedBefore"

    static func markSeen(build: Int = ReleaseNotes.currentBuild) {
        let defaults = UserDefaults.standard
        defaults.set(max(build, defaults.integer(forKey: seenKey)), forKey: seenKey)
        defaults.set(true, forKey: launchedKey)
    }

    static func pendingRelease(isFreshInstall: Bool) -> ReleaseEntry? {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: seenKey) == nil {
            if isFreshInstall {
                markSeen()
                return nil
            }
            return ReleaseNotes.shouldPresentWhatsNew(lastSeenBuild: 0, isFreshInstall: false)
        }
        let lastSeen = defaults.integer(forKey: seenKey)
        return ReleaseNotes.shouldPresentWhatsNew(lastSeenBuild: lastSeen, isFreshInstall: false)
    }
}

/// Post-update What's New highlight sheet, also replayable from the Changelog view.
struct WhatsNewView: View {
    let release: ReleaseEntry
    var onTryAction: ((String) -> Void)? = nil
    var onOpenChangelog: (() -> Void)? = nil
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [Color.brass.opacity(0.28), Color.brass.opacity(0)],
                                        center: .center,
                                        startRadius: 2,
                                        endRadius: 42
                                    )
                                )
                                .frame(width: 84, height: 84)
                            Image(systemName: "lamp.desk.fill")
                                .font(.system(size: 32, weight: .regular))
                                .foregroundStyle(Color.brass)
                        }
                        Text(release.displayVersion)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.brass)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(Color.brass.opacity(0.14), in: Capsule())
                        Text(release.headline ?? "What’s New in Lumetto")
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                        if let subtitle = release.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.top, 12)

                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(release.highlights) { item in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color.brass)
                                    .frame(width: 36, height: 36)
                                    .background(Color.brass.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                    Text(item.summary)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let action = item.action, let label = item.actionLabel, let onTryAction {
                                        Button(label) { onTryAction(action) }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .tint(.brass)
                                            .padding(.top, 4)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
            Divider()
            HStack {
                if let onOpenChangelog {
                    Button("Full Changelog", action: onOpenChangelog)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Continue", action: onDismiss)
                    .buttonStyle(.borderedProminent)
                    .tint(.brass)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(Color.canvas)
    }
}

/// Chronological in-app release notes viewer backed by `ReleaseNotes.entries`.
struct ChangelogView: View {
    var onShowWhatsNew: ((ReleaseEntry) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let latest = ReleaseNotes.latestHighlightRelease, let onShowWhatsNew {
                        Button { onShowWhatsNew(latest) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "sparkles")
                                    .font(.title3)
                                    .foregroundStyle(Color.brass)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("What’s New in \(latest.displayVersion)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.parchment)
                                    Text(latest.headline ?? "Replay the feature highlights splash")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .background(Color.brass.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.brass.opacity(0.32), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }

                    ForEach(ReleaseNotes.entries) { entry in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.displayVersion)
                                    .font(.headline)
                                    .monospacedDigit()
                                if entry.build == ReleaseNotes.currentBuild {
                                    Text("Current")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.brass)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.brass.opacity(0.14), in: Capsule())
                                }
                                Spacer()
                                Text("\(entry.date) · \(entry.tag)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            changelogGroup("Added", items: entry.added, tint: .brass)
                            changelogGroup("Fixed", items: entry.fixed, tint: .personal)
                            changelogGroup("Changed", items: entry.changed, tint: .muted)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hairline, lineWidth: 0.75))
                    }
                }
                .padding(16)
            }
            if let onClose {
                Divider()
                HStack {
                    Spacer()
                    Button("Done", action: onClose)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .background(Color.canvas)
    }

    @ViewBuilder
    private func changelogGroup(_ title: String, items: [String], tint: Color) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(title.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                ForEach(items, id: \.self) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(tint.opacity(0.8))
                            .frame(width: 4, height: 4)
                            .padding(.top, 6)
                        Text(line)
                            .font(.callout)
                            .foregroundStyle(Color.parchment)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

// MARK: - .ics Import Sheet & Drop Helper

enum ICSFileDropHelper {
    static let dropTypes: [UTType] = {
        var types: [UTType] = [.fileURL]
        if let ics = UTType("com.apple.ical.ics") {
            types.append(ics)
        }
        return types
    }()

    static let pickerTypes: [UTType] = {
        var types: [UTType] = []
        if let ics = UTType("com.apple.ical.ics") { types.append(ics) }
        if let ext = UTType(filenameExtension: "ics"), !types.contains(ext) { types.append(ext) }
        return types.isEmpty ? [.item] : types
    }()

    static func loadICSFromDrop(
        providers: [NSItemProvider],
        completion: @escaping @MainActor (Result<ICSImportResult, Error>) -> Void
    ) -> Bool {
        let icsType = UTType("com.apple.ical.ics")
        if let icsType, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(icsType.identifier) }) {
            provider.loadDataRepresentation(forTypeIdentifier: icsType.identifier) { data, error in
                Task { @MainActor in
                    if let error {
                        completion(.failure(error))
                        return
                    }
                    guard let data, let text = ICalParser.decodeICSText(data) else {
                        completion(.failure(ICSImportError.unreadableFile("invite.ics")))
                        return
                    }
                    let result = ICalParser.parseImport(text, fileName: provider.suggestedName ?? "invite.ics")
                    if result.events.isEmpty {
                        completion(.failure(ICSImportError.noEvents(result.fileName)))
                    } else {
                        completion(.success(result))
                    }
                }
            }
            return true
        }

        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                Task { @MainActor in
                    if let error {
                        completion(.failure(error))
                        return
                    }
                    let url: URL? = {
                        if let u = item as? URL { return u }
                        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
                        if let str = item as? String { return URL(string: str) }
                        return nil
                    }()
                    guard let url else {
                        completion(.failure(ICSImportError.unsupportedFile))
                        return
                    }
                    do {
                        let parsed = try ICalParser.parseImport(from: url)
                        if parsed.events.isEmpty {
                            completion(.failure(ICSImportError.noEvents(parsed.fileName)))
                        } else if !ICalParser.isICSURL(url) {
                            // Verify content header when file extension isn't .ics.
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            let raw = (try? Data(contentsOf: url)).flatMap(ICalParser.decodeICSText) ?? ""
                            if raw.contains("BEGIN:VCALENDAR") {
                                completion(.success(parsed))
                            } else {
                                completion(.failure(ICSImportError.unsupportedFile))
                            }
                        } else {
                            completion(.success(parsed))
                        }
                    } catch {
                        completion(.failure(error))
                    }
                }
            }
            return true
        }

        return false
    }
}

@MainActor
final class ICSImportModel: ObservableObject {
    let result: ICSImportResult
    @Published var draft: EventDraft
    @Published var selectedIDs: Set<String>
    @Published var account: String
    @Published var calendarID = ""
    @Published var saving = false
    @Published var errorMessage: String?

    var isSingleEvent: Bool { result.events.count == 1 }
    var selectedEvents: [ICSImportEvent] { result.events.filter { selectedIDs.contains($0.id) } }

    var primaryButtonLabel: String {
        if saving { return "Adding…" }
        if isSingleEvent { return "Add Event" }
        let n = selectedEvents.count
        return n == 1 ? "Add 1 Event" : "Add \(n) Events"
    }

    var canSubmit: Bool {
        guard !saving else { return false }
        if isSingleEvent {
            return !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !selectedEvents.isEmpty
    }

    init(result: ICSImportResult) {
        self.result = result
        let first = result.events.first ?? ICSImportEvent(title: "Untitled event", start: .now, end: .now.addingTimeInterval(3600))
        self.draft = EventDraft(imported: first)
        self.selectedIDs = Set(result.events.map(\.id))
        self.account = NewItemDefaults.account
    }

    func prepareDefaults(in store: Store) {
        let role: Store.CalendarRole = NewItemDefaults.account == "work" ? .work : .personal
        if let def = store.defaultCalendar(for: role) ?? store.writableCalendars.first {
            if calendarID.isEmpty { calendarID = def.id }
            if draft.calendarID.isEmpty { draft.calendarID = def.id }
            account = def.account
            draft.account = def.account
        } else if !store.isLocalMode {
            account = NewItemDefaults.account
            draft.account = NewItemDefaults.account
        }
    }

    func importSelected(into store: Store) async -> Date? {
        saving = true
        errorMessage = nil
        defer { saving = false }

        if isSingleEvent {
            var d = draft
            d.account = account
            d.calendarID = calendarID
            let ok = await store.write("POST", "/calendar/events", d.body(ooo: false), success: "Added “\(d.title)”")
            return ok ? d.start : nil
        }

        let toAdd = selectedEvents
        guard !toAdd.isEmpty else { return nil }
        var added = 0
        var earliest: Date?
        for item in toAdd {
            var d = EventDraft(imported: item)
            d.account = account
            d.calendarID = calendarID
            let ok = await store.write("POST", "/calendar/events", d.body(ooo: false), success: nil)
            if ok {
                added += 1
                if earliest == nil || item.start < earliest! { earliest = item.start }
            }
        }
        guard added > 0 else {
            errorMessage = store.error ?? "Couldn’t add the selected events."
            return nil
        }
        let failed = toAdd.count - added
        let suffix = failed > 0 ? " · \(failed) failed" : ""
        store.show("Added \(added) event\(added == 1 ? "" : "s") from \(result.fileName)\(suffix)", isError: failed > 0)
        await store.refresh()
        return earliest
    }
}

struct ICSImportSheet: View {
    let result: ICSImportResult
    var onImported: (Date) -> Void = { _ in }
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ICSImportModel

    init(result: ICSImportResult, onImported: @escaping (Date) -> Void = { _ in }) {
        self.result = result
        self.onImported = onImported
        _model = StateObject(wrappedValue: ICSImportModel(result: result))
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            VStack(spacing: 3) {
                Text(model.isSingleEvent ? "Import Event" : "Import \(result.events.count) Events")
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.top, 16)
            .padding(.horizontal)

            Form { formContent }
                .formStyle(.grouped)
                .overlay(alignment: .bottom) { ToastView().padding(8) }

            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(model.primaryButtonLabel) { submit() }
                    .buttonStyle(.borderedProminent)
                    .tint(.brass)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSubmit)
            }
            .padding([.horizontal, .bottom], 16)
            .padding(.top, 12)
        }
        .frame(width: 480)
        .frame(minHeight: 360, maxHeight: 640)
        .onAppear { model.prepareDefaults(in: store) }
        #else
        NavigationStack {
            Form { formContent }
                .navigationTitle(model.isSingleEvent ? "Import Event" : "Import \(result.events.count) Events")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(model.primaryButtonLabel) { submit() }
                            .fontWeight(.semibold)
                            .disabled(!model.canSubmit)
                    }
                }
        }
        .onAppear { model.prepareDefaults(in: store) }
        .presentationDetents([.large])
        #endif
    }

    private var subtitle: String {
        if let calName = result.calendarName, !calName.isEmpty {
            return "\(calName) · \(result.fileName)"
        }
        return result.fileName
    }

    @ViewBuilder
    private var formContent: some View {
        Section {
            calendarPicker
        } header: {
            Text("Add to calendar")
        } footer: {
            #if !os(macOS)
            Text("From \(subtitle)")
            #endif
        }

        if model.isSingleEvent {
            Section("Event details") {
                #if os(macOS)
                SheetField(label: "Title", text: $model.draft.title)
                SheetField(label: "Location", text: $model.draft.location)
                #else
                TextField("Title", text: $model.draft.title)
                TextField("Location", text: $model.draft.location)
                #endif
                Toggle("All day", isOn: $model.draft.wholeDay)
                DatePicker("Start", selection: $model.draft.movingStart, displayedComponents: model.draft.allDay ? .date : [.date, .hourAndMinute])
                DatePicker(model.draft.allDay ? "Last day" : "End", selection: $model.draft.end, displayedComponents: model.draft.allDay ? .date : [.date, .hourAndMinute])
            }
            Section("Notes") {
                TextField("Notes", text: $model.draft.notes, axis: .vertical)
                    .lineLimit(3...8)
            }
        } else {
            Section {
                ForEach(result.events) { item in
                    let isSelected = model.selectedIDs.contains(item.id)
                    Button {
                        if isSelected { model.selectedIDs.remove(item.id) } else { model.selectedIDs.insert(item.id) }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.brass : Color.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.parchment)
                                Text(eventTimeLabel(item))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                if !item.location.isEmpty {
                                    Text(item.location)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if item.isRecurring {
                                    Text("Recurring — imports first occurrence")
                                        .font(.caption2)
                                        .foregroundStyle(Color.brass)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                HStack {
                    Text("\(model.selectedIDs.count) of \(result.events.count) selected")
                    Spacer()
                    Button(model.selectedIDs.count == result.events.count ? "None" : "Select All") {
                        if model.selectedIDs.count == result.events.count {
                            model.selectedIDs.removeAll()
                        } else {
                            model.selectedIDs = Set(result.events.map(\.id))
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }

        if let error = model.errorMessage {
            Section {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.danger)
            }
        }
    }

    @ViewBuilder
    private var calendarPicker: some View {
        if store.isLocalMode && !store.writableCalendars.isEmpty {
            Picker("Calendar", selection: $model.calendarID) {
                ForEach(store.writableCalendars) { cal in
                    Text("\(cal.name) (\(cal.sourceTitle ?? cal.account.capitalized))").tag(cal.id)
                }
            }
            .onChange(of: model.calendarID) { _, newId in
                if let chosen = store.writableCalendars.first(where: { $0.id == newId }) {
                    model.account = chosen.account
                    model.draft.account = chosen.account
                    model.draft.calendarID = chosen.id
                }
            }
        } else {
            Picker("Account", selection: $model.account) {
                Text("Work").tag("work")
                Text("Personal").tag("personal")
                if !store.iCloudTargets.isEmpty || model.account == ICloudCalendars.account {
                    Text("iCloud").tag(ICloudCalendars.account)
                }
            }
            .onChange(of: model.account) { _, newAccount in
                model.draft.account = newAccount
                if newAccount == ICloudCalendars.account {
                    if let first = store.iCloudTargets.first {
                        model.calendarID = first.id
                        model.draft.calendarID = first.id
                    }
                } else {
                    model.calendarID = ""
                    model.draft.calendarID = ""
                }
            }
            if model.account == ICloudCalendars.account && !store.iCloudTargets.isEmpty {
                Picker("Calendar", selection: $model.calendarID) {
                    ForEach(store.iCloudTargets) { Text($0.name).tag($0.id) }
                }
                .onChange(of: model.calendarID) { _, id in model.draft.calendarID = id }
            }
        }
    }

    private func eventTimeLabel(_ item: ICSImportEvent) -> String {
        let day = item.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
        if item.allDay {
            let last = item.inclusiveEndDay
            if Calendar.current.isDate(item.start, inSameDayAs: last) {
                return "\(day) · All day"
            }
            return "\(day) – \(last.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · All day"
        }
        return "\(day) · \(item.start.clock) – \(item.end.clock)"
    }

    private func submit() {
        Task {
            if let date = await model.importSelected(into: store) {
                onImported(date)
                dismiss()
            }
        }
    }
}
#endif
