import SwiftUI

/// Quick capture: type one line, or fill in an event, Out of Office, reminder or card.
struct CaptureSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.dismiss) private var dismiss
    @SwiftUI.FocusState private var focused: Bool
    @StateObject private var model: CaptureModel
    @State private var detent = PresentationDetent.large
    @State private var asking = false

    /// Something typed or dictated, or items waiting to be confirmed.
    private var dirty: Bool {
        !model.review.isEmpty || [model.line, model.draft.title, model.draft.location, model.draft.notes].contains { !$0.isEmpty }
    }

    init(kind: CaptureKind, day: Date?, at: Date? = nil) {
        var d = EventDraft()
        let cal = Calendar.current
        let hour = cal.component(.hour, from: .now) + 1
        // The next full hour today, or 9 AM on another day.
        let base = day ?? .now
        d.start = at ?? cal.date(bySettingHour: cal.isDateInToday(base) ? min(hour, 23) : 9, minute: 0, second: 0, of: base)!
        d.end = d.start.addingTimeInterval(Double(NewItemDefaults.minutes) * 60)
        d.account = NewItemDefaults.account
        _model = StateObject(wrappedValue: CaptureModel(kind: kind, draft: d))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(CaptureKind.allCases, id: \.self) { kind in
                                let selected = model.kind == kind
                                Button {
                                    model.kind = kind
                                    model.switched(to: kind)
                                    detent = .large
                                } label: {
                                    Text(kind.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(selected ? Color.canvas : Color.parchment)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(selected ? Color.brass : Color.surface, in: Capsule())
                                        .overlay(Capsule().strokeBorder(selected ? Color.brass : Color.hairline, lineWidth: 0.75))
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                switch model.kind {
                case .quick:
                    Section {
                        TextField("Dentist Tuesday at 3, remind me the day before", text: $model.line, axis: .vertical)
                            .lineLimit(1...4)
                            .focused($focused)
                            .onChange(of: model.line) {
                                model.lineChanged()
                                if !model.line.isEmpty { detent = .large }
                            }
                            .task(id: model.line) { if !model.smart { await model.readBack() } }
                    } footer: {
                        if model.review.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                if !model.preview.isEmpty {
                                    HStack(spacing: 8) {
                                        Image(systemName: "sparkles")
                                            .foregroundStyle(Color.brass)
                                        Text(model.preview)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(Color.parchment)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.brass.opacity(0.45), lineWidth: 0.75))
                                } else if model.smart {
                                    Text("Type or dictate several things at once. You can check them before anything is saved.")
                                }
                                if !model.smart {
                                    Text("Tags: @work, #rem, #trello, #ooo. Dates like tomorrow 9am or Dec 28-30.")
                                }
                            }
                        }
                    }
                    ForEach(model.review) { item in
                        ReviewRow(item: model.binding(for: item)) { model.review.removeAll { $0.id == item.id } }
                    }
                case .event, .ooo:
                    EventFields(draft: $model.draft, ooo: model.kind == .ooo, isNew: true)
                    if model.kind == .event && model.draft.title.isEmpty && !model.draft.allDay && model.draft.end > model.draft.start {
                        Section {
                            Button("Fill this time with tasks", systemImage: "wand.and.stars") {
                                mobile.route = .plan(.day(window: DateInterval(start: model.draft.start, end: model.draft.end)))
                            }
                        }
                    }
                case .reminder, .card:
                    Section {
                        TextField("Title", text: $model.draft.title).focused($focused)
                        Picker("List", selection: $model.listID) {
                            Text(model.kind == .reminder ? "Default list" : "Choose a list").tag("")
                            if model.kind == .reminder {
                                ForEach(store.lists) { Text($0.title).tag($0.id) }
                            } else {
                                ForEach(store.boards) { board in
                                    ForEach(board.lists ?? []) { Text("\(board.name) — \($0.name)").tag($0.id) }
                                }
                            }
                        }
                        Toggle("Due date", isOn: $model.hasDue)
                            .onChange(of: model.hasDue) { _, on in if !on { model.recurrence = nil } }
                        if model.hasDue {
                            if model.kind == .reminder && store.usingEventKit {
                                Toggle("All day", isOn: $model.reminderAllDay)
                                DatePicker("Due", selection: $model.draft.start,
                                           displayedComponents: model.reminderAllDay ? .date : [.date, .hourAndMinute])
                                RecurrenceEditor(recurrence: $model.recurrence)
                            } else {
                                DatePicker("Due", selection: $model.draft.start)
                            }
                        }
                    }
                }
            }
            .navigationTitle("New")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { if dirty { asking = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) { Button(model.saveLabel) {
                    model.save(store, reviewing: { focused = false; detent = .large }) { dismiss() }
                }
                .disabled(!model.ready) }
            }
        }
        .guardsEdits(dirty, asking: $asking) { dismiss() }
        .presentationDetents([.medium, .large], selection: $detent)
        .onAppear {
            if model.draft.calendarID.isEmpty {
                let role: Store.CalendarRole = model.kind == .ooo || NewItemDefaults.account == "work" ? .work : .personal
                if let def = store.defaultCalendar(for: role) {
                    model.draft.account = def.account
                    model.draft.calendarID = def.id
                }
            }
            if model.kind == .card && model.listID.isEmpty, let listId = store.defaultTrelloListID {
                model.listID = listId
            }
            focused = true
        }
    }
}

/// One item the model read, open to correction before saving.
private struct ReviewRow: View {
    @Binding var item: CaptureItem
    let remove: () -> Void
    @EnvironmentObject var store: Store

    var body: some View {
        Section {
            TextField("Title", text: $item.title, axis: .vertical).bold()
            Picker("Type", selection: Binding(get: { item.kind }, set: { kind in
                // List ids don't carry over between reminders and Trello.
                item.listID = kind == .card ? store.defaultTrelloListID : nil
                item.kind = kind
            })) {
                ForEach(CaptureItem.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if item.kind != .event { Toggle("Has date", isOn: $item.hasDate) }
            if item.kind == .event || item.hasDate {
                if item.kind != .card { Toggle("All day", isOn: $item.allDay) }
                DatePicker("When", selection: $item.start,
                           displayedComponents: item.allDay && item.kind != .card ? .date : [.date, .hourAndMinute])
            }
            switch item.kind {
            case .event:
                if !item.allDay { Stepper("\(item.minutes) min", value: $item.minutes, in: 15...720, step: 15) }
                if store.isLocalMode && !store.writableCalendars.isEmpty {
                    Picker("Calendar", selection: Binding(
                        get: { item.calendarID ?? store.writableCalendars.first?.id ?? "" },
                        set: { id in
                            item.calendarID = id
                            if let cal = store.writableCalendars.first(where: { $0.id == id }) {
                                item.account = cal.account
                            }
                        }
                    )) {
                        ForEach(store.writableCalendars) { cal in
                            Text("\(cal.name) (\(cal.sourceTitle ?? cal.account.capitalized))").tag(cal.id)
                        }
                    }
                    .onAppear {
                        if item.calendarID == nil || item.calendarID?.isEmpty == true {
                            let match = store.writableCalendars.first(where: { $0.account == item.account })
                                ?? store.writableCalendars.first
                            if let match {
                                item.calendarID = match.id
                                item.account = match.account
                            }
                        }
                    }
                } else {
                    Picker("Account", selection: $item.account) {
                        Text("Work").tag("work")
                        Text("Personal").tag("personal")
                        if !store.iCloudTargets.isEmpty || item.account == ICloudCalendars.account {
                            Text("iCloud").tag(ICloudCalendars.account)
                        }
                    }
                }
            case .reminder:
                Picker("List", selection: $item.listID) {
                    Text("Default list").tag(String?.none)
                    ForEach(store.lists) { Text($0.title).tag(String?.some($0.id)) }
                }
            case .card:
                Picker("Board & list", selection: $item.listID) {
                    Text("Choose a list").tag(String?.none)
                    ForEach(store.boards) { board in
                        ForEach(board.lists ?? []) { Text("\(board.name) — \($0.name)").tag(String?.some($0.id)) }
                    }
                }
            }
            Button("Remove", systemImage: "xmark.circle", role: .destructive, action: remove)
        }
    }
}
