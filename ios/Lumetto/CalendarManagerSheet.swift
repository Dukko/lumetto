import SwiftUI

private func hexString(from color: Color) -> String {
    let rgb = color.resolve(in: EnvironmentValues())
    let byte = { (part: Float) in Int((min(max(part, 0), 1) * 255).rounded()) }
    return String(format: "#%02x%02x%02x", byte(rgb.red), byte(rgb.green), byte(rgb.blue))
}

struct SubscribeCalendarSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var url = ""
    @State private var name = ""
    @State private var color = Color.personal
    @State private var errorMessage: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https:// or webcal:// URL", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Name (optional — auto-detected)", text: $name)
                    ColorPicker("Color", selection: $color, supportsOpacity: false)
                } footer: {
                    Text("Lumetto fetches and caches the iCal (.ics) feed on this device and refreshes it automatically.")
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Color.danger)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("Subscribe to iCal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Subscribe", action: submit)
                            .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onAppear {
                let suggested = store.localDataSource.subscriptions.nextSuggestedColor()
                color = Color(hexString: suggested) ?? .personal
            }
        }
    }

    private func submit() {
        busy = true
        errorMessage = nil
        let chosenColor = hexString(from: color)
        Task {
            do {
                _ = try await store.subscribeToCalendar(
                    url: url,
                    name: name.isEmpty ? nil : name,
                    colorHex: chosenColor
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }
}

struct NewCalendarSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var sourceId = ""
    @State private var color = Color.personal
    @State private var errorMessage: String?
    @State private var busy = false

    private var sources: [CalendarSourceInfo] {
        store.writableCalendarSources()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Calendar name", text: $title)
                    if sources.count > 1 {
                        Picker("Account", selection: $sourceId) {
                            ForEach(sources) { src in
                                Text(src.title).tag(src.id)
                            }
                        }
                    } else if let only = sources.first {
                        LabeledContent("Account", value: only.title)
                    }
                    ColorPicker("Color", selection: $color, supportsOpacity: false)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Color.danger)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("New Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Create", action: submit)
                            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sources.isEmpty)
                    }
                }
            }
            .onAppear {
                if sourceId.isEmpty, let first = sources.first {
                    sourceId = first.id
                }
                color = Color(hexString: ICalSubscriptionService.defaultColors[1]) ?? .reminder
            }
        }
    }

    private func submit() {
        busy = true
        errorMessage = nil
        let chosenColor = hexString(from: color)
        Task {
            do {
                _ = try await store.createLocalCalendar(
                    title: title,
                    sourceId: sourceId.isEmpty ? sources.first?.id : sourceId,
                    colorHex: chosenColor
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }
}

struct EditCalendarSheet: View {
    let calendar: CalendarInfo
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var url = ""
    @State private var color = Color.personal
    @State private var errorMessage: String?
    @State private var busy = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    if calendar.isLumettoSubscription {
                        TextField("iCal URL", text: $url)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else if let source = calendar.sourceTitle {
                        LabeledContent("Account", value: source)
                    }
                    ColorPicker("Color", selection: $color, supportsOpacity: false)
                } footer: {
                    if calendar.isLumettoSubscription {
                        if let err = calendar.lastError, !err.isEmpty {
                            Text("Last refresh failed: \(err)").foregroundStyle(.orange)
                        } else if let synced = calendar.lastSyncedAt {
                            Text("Last synced \(synced.formatted(date: .abbreviated, time: .shortened)).")
                        }
                    }
                }

                if calendar.isLumettoSubscription {
                    Section {
                        Button("Refresh Now", systemImage: "arrow.triangle.2.circlepath") {
                            busy = true
                            Task {
                                await store.refreshSubscribedCalendars()
                                busy = false
                                dismiss()
                            }
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(Color.danger)
                    }
                }

                Section {
                    Button(
                        calendar.isLumettoSubscription ? "Delete Subscription" : "Delete Calendar",
                        role: .destructive
                    ) {
                        confirmDelete = true
                    }
                }
            }
            .disabled(busy)
            .navigationTitle(calendar.isLumettoSubscription ? "Edit Subscription" : "Edit Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (calendar.isLumettoSubscription && url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
            }
            .confirmationDialog(
                calendar.isLumettoSubscription
                    ? "Remove “\(calendar.name)”?"
                    : "Delete “\(calendar.name)”?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button(calendar.isLumettoSubscription ? "Delete Subscription" : "Delete Calendar", role: .destructive) {
                    deleteCalendar()
                }
            } message: {
                Text(calendar.isLumettoSubscription
                     ? "Lumetto will stop syncing this feed and remove its cached events from this device."
                     : "All events in this calendar will be permanently deleted from its account.")
            }
            .onAppear {
                name = calendar.name
                url = calendar.subscriptionURL ?? ""
                color = store.color(account: calendar.account, calendar: calendar.id)
            }
        }
    }

    private func save() {
        busy = true
        errorMessage = nil
        let chosenColor = hexString(from: color)
        Task {
            do {
                if calendar.isLumettoSubscription {
                    try await store.updateSubscribedCalendar(
                        id: calendar.id,
                        name: name,
                        url: url,
                        colorHex: chosenColor
                    )
                } else {
                    try await store.updateLocalCalendar(
                        id: calendar.id,
                        title: name,
                        colorHex: chosenColor
                    )
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }

    private func deleteCalendar() {
        busy = true
        errorMessage = nil
        Task {
            do {
                if calendar.isLumettoSubscription {
                    await store.deleteSubscribedCalendar(id: calendar.id)
                } else {
                    try await store.deleteLocalCalendar(id: calendar.id)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                busy = false
            }
        }
    }
}
