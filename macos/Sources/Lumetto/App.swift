import Combine
import SwiftUI

@main
struct LumettoApp: App {
    @StateObject private var store: Store
    @AppStorage("menuBarExtra") private var inMenuBar = true

    /// A button on an alert can be what launches the app, so this listens from the start.
    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
        Alerts.shared.openLink = { NSWorkspace.shared.open($0) }
        Alerts.shared.attach(store)
    }

    var body: some Scene {
        Window("Lumetto", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 980, minHeight: 600)
        }
        .defaultSize(width: 1320, height: 860)
        // A widget tap reuses the open window.
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Quick Capture…") { store.editor = .capture(.quick, title: "", start: nil) }.keyboardShortcut("n")
                Button("New Out of Office…") { store.editor = .capture(.ooo, title: "", start: nil) }.keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button("Import .ics File…") {
                    NotificationCenter.default.post(name: .lumettoOpenICSImporter, object: nil)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandMenu("Calendar") {
                Button("Today") { store.jump(to: .now) }.keyboardShortcut("t")
                Button("Previous") { store.shift(days: -store.dayCount) }.keyboardShortcut("[")
                Button("Next") { store.shift(days: store.dayCount) }.keyboardShortcut("]")
                Divider()
                ForEach([1, 3, 5, 7], id: \.self) { n in
                    Button("\(n) Day\(n == 1 ? "" : "s")") { store.setDayCount(n) }.keyboardShortcut(KeyEquivalent(Character("\(n)")))
                }
                Divider()
                Button("Refresh") { Task { await store.forceRefresh(showFeedback: true) } }
                    .keyboardShortcut("r", modifiers: [.command])
                    .disabled(store.isRefreshing)
                Button("Force Refresh") { Task { await store.forceRefresh(showFeedback: true) } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(store.isRefreshing)
                Button("Assistant") { store.togglePanel(agent: true) }.keyboardShortcut("j")
                Button("Organize My Day…") { store.editor = .plan(.day(window: nil)) }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Search Markdown Vault…") { store.editor = .vault }.keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Search & Jump to Date…") { store.editor = .search }.keyboardShortcut("k", modifiers: [.command])
                Button("Got Time?…") { store.editor = .gotTime }.keyboardShortcut("g", modifiers: [.command, .shift])
                Divider()
                Button("Subscribe to iCal Calendar…") { store.editor = .subscribeCalendar }
                Button("Manage Calendars…") { store.editor = .manageCalendars }
            }
            CommandGroup(replacing: .help) {
                Button("Setup Assistant…") { store.editor = .setupAssistant }
                Button("What’s New & Changelog…") { store.editor = .changelog }
                Button("Keyboard Shortcuts") { store.editor = .shortcuts }
                Divider()
                Button("Lumetto Support") { NSWorkspace.shared.open(EntitlementStore.supportURL) }
                Button("Privacy Policy") { NSWorkspace.shared.open(EntitlementStore.privacyPolicyURL) }
                Button("Terms of Use") { NSWorkspace.shared.open(EntitlementStore.termsOfUseURL) }
            }
        }

        MenuBarExtra("Lumetto", systemImage: "calendar.day.timeline.left", isInserted: $inMenuBar) {
            MenuBarView().environmentObject(store)
        }
        .menuBarExtraStyle(.window)

        // Adds Settings… to the app menu, on ⌘,.
        Settings {
            SettingsView().environmentObject(store)
        }
    }
}

/// A class, so that noting the width during a resize doesn't redraw anything.
private final class Room {
    var width: CGFloat = 0
    var sidebar = false, rail = false
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var keys = Box<Any?>(nil)
    @AppStorage(Prefs.theme.key) private var theme = AppTheme.dark
    @AppStorage(Prefs.firstHour.key) private var firstHour = Prefs.firstHour.value
    @AppStorage(Prefs.lastHour.key) private var lastHour = Prefs.lastHour.value
    @AppStorage(Prefs.hourHeight.key) private var hourHeight = Prefs.hourHeight.value
    /// The window's width, and which panels were closed to make room for the days.
    @StateObject private var room = Box(Room())
    @StateObject private var icsDropTargeted = Box(false)
    @StateObject private var showingICSImporter = Box(false)
    private let timer = Timer.publish(every: 120, on: .main, in: .common).autoconnect()

    var body: some View {
        // Before any child draws. The .id below redraws them all when another theme is picked;
        // light and dark switch by themselves, leaving sheets and scrolling alone.
        ThemeStore.set(theme)
        return NavigationSplitView(columnVisibility: Binding(
            get: { store.showSidebar ? .all : .detailOnly },
            set: { store.showSidebar = $0 != .detailOnly }
        )) {
            SidebarView().navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            CalendarView()
                .overlay(alignment: .bottom) { ToastView().padding(16) }
                .inspector(isPresented: $store.showRail) {
                    InspectorRailView()
                        .inspectorColumnWidth(min: 292, ideal: 348, max: 440)
                }
                .navigationTitle(store.rangeTitle)
                .navigationSubtitle(store.rangeSubtitle)
                .toolbar { toolbar }
        }
        .id("\(theme.rawValue) \(firstHour) \(lastHour) \(hourHeight)")
        .tint(.brass)
        .onChange(of: theme, initial: true) { NSApp.appearance = theme.appearance }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room.value.width = $0; makeRoom() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { _ in makeRoom() }
        .onChange(of: store.dayCount) { makeRoom() }
        // Reopened by hand, so it's no longer one to bring back later.
        .onChange(of: store.showSidebar) { _, shown in if shown { room.value.sidebar = false } }
        .onChange(of: store.showRail) { _, shown in if shown { room.value.rail = false } }
        .sheet(item: $store.editor) { EditorSheet(editor: $0).environmentObject(store) }
        .sheet(item: $entitlements.paywallFeature) { feature in
            PaywallSheet(highlightedFeature: feature).environmentObject(store)
        }
        .confirmationDialog(store.pendingDelete?.title ?? "", isPresented: Binding(
            get: { store.pendingDelete != nil }, set: { if !$0 { store.pendingDelete = nil } }
        ), presenting: store.pendingDelete) { pending in
            if case .event(let e) = pending, e.isInSeries {
                Button("Delete This Event", role: .destructive) {
                    Task { _ = await store.deleteEvent(e, scope: .thisEvent) }
                }
                Button("Delete Entire Series", role: .destructive) {
                    Task { _ = await store.deleteEvent(e, scope: .allEvents) }
                }
            } else {
                Button(pending.button, role: .destructive) {
                    // Passed along, because the dialog clears the store's copy as it closes.
                    Task { await store.confirmDelete(pending) }
                }
            }
        }
        .sheet(isPresented: $store.needsSignIn) {
            VStack(spacing: 0) {
                SignInSheetContent {
                    store.needsSignIn = false
                    Task { await store.refresh() }
                }
                Divider()
                HStack {
                    // The way out when the address or token in Settings is wrong.
                    if API.credentials.server != nil || API.credentials.token != nil || API.credentials.hasCFAccessServiceToken {
                        Button("Use Usual Server") {
                            API.update { $0 = Credentials() }
                            store.needsSignIn = false
                            Task { await store.refresh() }
                        }
                    }
                    Spacer()
                    Button("Cancel") { store.needsSignIn = false }.keyboardShortcut(.cancelAction)
                }.padding(8)
            }
            .frame(width: 520, height: 640)
        }
        .task { await store.refresh() }
        .task { await store.startEventKit() }
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            let defaults = UserDefaults.standard
            let isFresh = defaults.data(forKey: "calendars") == nil
                && defaults.object(forKey: "dayCount") == nil
                && defaults.object(forKey: "theme") == nil
                && !defaults.bool(forKey: WhatsNewState.launchedKey)
            let macOnboarded = defaults.object(forKey: MacSetupAssistantView.completedKey) as? Bool
                ?? (!isFresh || API.credentials.cookie != nil || API.credentials.token != nil || API.credentials.hasCFAccessServiceToken)
            if macOnboarded {
                defaults.set(true, forKey: MacSetupAssistantView.completedKey)
            }
            defaults.set(true, forKey: WhatsNewState.launchedKey)
            if !store.isDemoMode && store.editor == nil {
                if !macOnboarded {
                    store.editor = .setupAssistant
                } else if let release = WhatsNewState.pendingRelease(isFreshInstall: isFresh) {
                    store.editor = .whatsNew(release)
                }
            }
        }
        .task(id: store.dataMode) { await store.followChanges() }
        .onReceive(timer) { _ in
            Task {
                await store.refresh()
                await store.runScheduledMirrorIfEnabled()
                await Alerts.shared.sync()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            Task {
                await store.refresh()
                await store.runScheduledMirrorIfEnabled()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    await store.refresh()
                    if store.usingEventKit { await store.reloadEventKit() }
                }
            }
        }
        .onOpenURL { url in
            if url.isFileURL || ICalParser.isICSURL(url) {
                openICS(url)
            } else if let link = DeepLink(url) {
                open(link)
            }
        }
        .onDrop(of: ICSFileDropHelper.dropTypes, isTargeted: $icsDropTargeted.value) { providers in
            ICSFileDropHelper.loadICSFromDrop(providers: providers) { outcome in
                handleICSOutcome(outcome)
            }
        }
        .overlay {
            if icsDropTargeted.value {
                ZStack {
                    Color.canvas.opacity(0.72)
                    VStack(spacing: 10) {
                        Image(systemName: "calendar.badge.plus")
                            .font(.largeTitle)
                            .foregroundStyle(Color.brass)
                        Text("Drop .ics file to import event")
                            .font(.headline)
                            .foregroundStyle(Color.parchment)
                    }
                    .padding(24)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.brass, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
                }
                .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lumettoOpenICSImporter)) { _ in
            showingICSImporter.value = true
        }
        .fileImporter(isPresented: $showingICSImporter.value, allowedContentTypes: ICSFileDropHelper.pickerTypes) { result in
            if case .success(let url) = result { openICS(url) }
        }
        .onAppear(perform: watchKeys)
        // Otherwise closing and reopening the window leaves two, and each shortcut acts twice.
        .onDisappear {
            if let monitor = keys.value { NSEvent.removeMonitor(monitor) }
            keys.value = nil
        }
    }

    private func openICS(_ url: URL) {
        NSApp.activate()
        do {
            let parsed = try ICalParser.parseImport(from: url)
            if parsed.events.isEmpty {
                handleICSOutcome(.failure(ICSImportError.noEvents(parsed.fileName)))
            } else {
                handleICSOutcome(.success(parsed))
            }
        } catch {
            handleICSOutcome(.failure(error))
        }
    }

    private func handleICSOutcome(_ outcome: Result<ICSImportResult, Error>) {
        NSApp.activate()
        switch outcome {
        case .success(let result):
            store.editor = .importICS(result)
        case .failure(let error):
            store.show(error.localizedDescription, isError: true)
        }
    }

    /// Where a tap on a widget lands.
    private func open(_ link: DeepLink) {
        if case .join(let url) = link {
            NSWorkspace.shared.open(url)
            return
        }
        NSApp.activate()
        // Something being written stays on screen.
        guard store.editor == nil else { return }
        switch link {
        case .today: store.jump(to: .now)
        case .tasks: store.showPanel(agent: false)
        case .capture: store.editor = .capture(.quick, title: "", start: nil)
        case .day(let date): store.jump(to: date)
        case .event(let key):
            if let event = store.event(key: key) {
                if let start = event.startDate { store.jump(to: start) }
                store.editor = .event(event)
            }
        case .task(let id):
            store.showPanel(agent: false)
            if let r = store.allReminders.first(where: { "reminder:" + $0.id == id }) { store.editor = .reminder(r) }
            else if let c = store.allCards.first(where: { "trello:" + $0.id == id }) { store.editor = .card(c) }
        case .join: break
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            ControlGroup {
                Button { store.shift(days: -store.dayCount) } label: {
                    Label("Previous", systemImage: "chevron.left").labelStyle(.iconOnly)
                }
                .help("Previous ([ or ⌘[)")
                Button("Today") { store.jump(to: .now) }
                    .help("Jump to today (T or ⌘T)")
                Button { store.shift(days: store.dayCount) } label: {
                    Label("Next", systemImage: "chevron.right").labelStyle(.iconOnly)
                }
                .help("Next (] or ⌘])")
            }
        }
        ToolbarItem(placement: .principal) {
            Picker("Days", selection: Binding(get: { store.dayCount }, set: { store.setDayCount($0) })) {
                ForEach([1, 3, 5, 7], id: \.self) { Text("\($0)d").tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Days shown (1, 3, 5, 7)")
        }
        ToolbarItem {
            Button {
                store.editor = .search
            } label: {
                Label("Search", systemImage: "magnifyingglass")
            }
            .help("Search & jump to date (F or ⌘K)")
        }
        ToolbarItem {
            Button {
                withAnimation(.snappy) { store.toggleLampFocus() }
            } label: {
                Label("Lamp Focus", systemImage: store.lampFocus ? "lamp.desk.fill" : "lamp.desk")
                    .foregroundStyle(store.lampFocus ? Color.brass : .primary)
            }
            .help(store.lampFocus ? "Turn off Lamp Focus (L)" : "Lamp Focus — spotlight next 3 hours (L)")
            .accessibilityValue(store.lampFocus ? "On, next 3 hours" : "Off")
        }
        ToolbarItem {
            Menu {
                Button {
                    Task { await store.forceRefresh(showFeedback: true) }
                } label: {
                    Label(store.isRefreshing ? "Refreshing…" : "Refresh Now", systemImage: "arrow.clockwise")
                }
                .disabled(store.isRefreshing)
                Menu("More Day Counts", systemImage: "calendar.day.timeline.left") {
                    ForEach([2, 4, 10, 14], id: \.self) { n in
                        Button("\(n) days") { store.setDayCount(n) }
                    }
                }
                Divider()
                Button("Out of Office…", systemImage: "airplane") { store.editor = .capture(.ooo, title: "", start: nil) }
                Button(entitlements.has(.vaultIntegration) ? "Search Markdown Vault…" : "Search Markdown Vault… (Pro)", systemImage: "book.closed") {
                    store.editor = .vault
                }
                Button(entitlements.has(.busyMirroring) ? "Busy Mirroring…" : "Busy Mirroring… (Pro)", systemImage: "eye.slash") {
                    store.editor = .mirror
                }
                Button("Got Time?…", systemImage: "hourglass") { store.editor = .gotTime }
                Divider()
                if !entitlements.isPro {
                    Button("Upgrade to Lumetto Pro…", systemImage: "sun.horizon.fill") {
                        entitlements.paywallFeature = .smartScheduling
                    }
                }
                ConnectionsButton(title: "Manage Connections…")
            } label: { Label("More", systemImage: "ellipsis") }
                .help("Refresh, Out of Office, Vault, Busy Mirroring")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Button { store.editor = .capture(.quick, title: "", start: nil) } label: { Label("New", systemImage: "plus") }
                .buttonStyle(.glassProminent)
                .help("Quick capture (⌘N)")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Button { store.showRail.toggle() } label: {
                Label("Tasks & Assistant", systemImage: "sidebar.right")
            }
            .help("Toggle Tasks & Assistant panel (. or ⌘J)")
        }
    }

    /// Closes the sidebar, then the task list, when the days would get too thin to read, and
    /// reopens them when there is room again.
    private func makeRoom() {
        let width = room.value.width
        // Panels wait until the edge is let go: opening or closing one mid-drag stalls it.
        guard width > 0, !NSApp.windows.contains(where: \.inLiveResize) else { return }
        func column(_ sidebar: Bool, _ rail: Bool) -> CGFloat {
            (width - (sidebar ? 230 : 0) - (rail ? 348 : 0) - 56) / CGFloat(store.dayCount)
        }
        let wantSidebar = store.showSidebar || room.value.sidebar
        let wantRail = store.showRail || room.value.rail
        var sidebar = wantSidebar, rail = wantRail
        if column(sidebar, rail) < 95 { sidebar = false }
        if column(sidebar, rail) < 95 { rail = false }
        room.value.sidebar = wantSidebar && !sidebar
        room.value.rail = wantRail && !rail
        // Publishing redraws the whole window, and this runs on every step of a resize.
        if store.showSidebar != sidebar { store.showSidebar = sidebar }
        if store.showRail != rail { store.showRail = rail }
    }

    /// The web app's single-key shortcuts, ignored while typing or in a sheet.
    private func watchKeys() {
        guard keys.value == nil else { return }
        keys.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let key = event.charactersIgnoringModifiers?.lowercased()
            // ⌘Z takes back the last dragged event, after its pop-up has gone too.
            let undo = mods == .command && key == "z" && store.undoMove != nil
            guard undo || mods.subtracting(.shift).isEmpty,
                  let window = NSApp.keyWindow, !(window.firstResponder is NSText),
                  window.sheetParent == nil, window.attachedSheet == nil,
                  // Not in the settings window.
                  window.identifier?.rawValue.hasPrefix("main") == true else { return event }
            if undo, let back = store.undoMove {
                store.toast = nil
                Task { await back() }
                return nil
            }
            switch key {
            case "n": store.editor = .capture(.quick, title: "", start: nil)
            case "c": store.editor = .capture(.event, title: "", start: nil)
            case "o": store.editor = .capture(.ooo, title: "", start: nil)
            case "s", "/": store.editor = .vault
            case "f": store.editor = .search
            case "g": store.editor = .gotTime
            case "l": withAnimation(.snappy) { store.toggleLampFocus() }
            case "?": store.editor = .shortcuts
            case "r": Task { await store.forceRefresh(showFeedback: true) }
            case "t": store.jump(to: .now)
            case "1", "d": store.setDayCount(1)
            case "3": store.setDayCount(3)
            case "5": store.setDayCount(5)
            case "7", "w": store.setDayCount(7)
            case "\\": store.showSidebar.toggle()
            case ".": store.togglePanel(agent: false)
            case "a": store.togglePanel(agent: true)
            case "[": store.shift(days: -store.dayCount)
            case "]": store.shift(days: store.dayCount)
            case "j": store.shift(days: 1)
            case "k": store.shift(days: -1)
            default: return event
            }
            return nil
        }
    }
}

extension Store {
    func showPanel(agent: Bool) {
        showAgent = agent
        showRail = true
    }

    /// Closes the panel if it already shows this, otherwise shows it.
    func togglePanel(agent: Bool) {
        if showRail && showAgent == agent { showRail = false } else { showPanel(agent: agent) }
    }
}

struct ToastView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if let toast = store.toast {
            HStack(spacing: 12) {
                if toast.isError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.danger) }
                Text(toast.message).lineLimit(3)
                if let undo = toast.undo {
                    Button("Undo") {
                        store.toast = nil
                        Task { await undo() }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

private extension Notification.Name {
    static let lumettoOpenICSImporter = Notification.Name("app.lumetto.client.openICSImporter")
}
