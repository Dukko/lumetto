import AppIntents
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    var date: Date
    var snap: Snapshot
    var source: TaskSource?
}

/// Now, every minute for an hour (countdowns and the now line), then each event start and end and
/// midnight. Entries cost nothing; only the reload, every half hour, spends the refresh budget.
func makeTimeline(_ snap: Snapshot, source: TaskSource? = nil) -> Timeline<Entry> {
    let now = Date.now
    let cal = Calendar.current
    let minute = cal.dateInterval(of: .minute, for: now)!.start
    var dates: Set<Date> = [now]
    for m in 1...60 { dates.insert(minute.addingTimeInterval(Double(m) * 60)) }
    let horizon = now.addingTimeInterval(24 * 3600)
    for e in snap.events where !e.allDay {
        for d in [e.start, e.end] where d > now && d < horizon { dates.insert(d) }
    }
    dates.insert(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!)
    for done in Checked.recent { dates.insert(done.at.addingTimeInterval(Checked.lingers + 1)) }
    return Timeline(entries: dates.sorted().map { Entry(date: $0, snap: snap, source: source) },
                    policy: .after(now.addingTimeInterval(30 * 60)))
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: Sample.now, snap: Sample.snapshot) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        // The gallery shows sample data.
        if context.isPreview { return completion(placeholder(in: context)) }
        Task { @MainActor in completion(Entry(date: .now, snap: await Snapshot.load())) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task { @MainActor in completion(makeTimeline(await Snapshot.load())) }
    }
}

struct TasksProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: Sample.now, snap: Sample.snapshot) }
    func snapshot(for settings: TasksSettings, in context: Context) async -> Entry {
        context.isPreview ? placeholder(in: context) : Entry(date: .now, snap: await Snapshot.load(), source: settings.source)
    }
    func timeline(for settings: TasksSettings, in context: Context) async -> Timeline<Entry> {
        makeTimeline(await Snapshot.load(), source: settings.source)
    }
}

/// The family and colors, and what a tap outside any button opens.
struct Frame<Content: View>: View {
    var link: DeepLink
    @ViewBuilder var content: (WidgetFamily) -> Content
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content(family)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .widgetURL(link.url)
            .containerBackground(for: .widget) { Look(scheme).p.surface }
    }
}

private extension WidgetConfiguration {
    func disfavorCarPlaySmall() -> some WidgetConfiguration {
        #if os(iOS)
        disfavoredLocations([.carPlay], for: [.systemSmall])
        #else
        self
        #endif
    }
}

struct UpNextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "upnext", provider: Provider()) { entry in
            Frame(link: entry.snap.signedOut ? .today : UpNext(entry.snap, entry.date).link) {
                UpNextView(snap: entry.snap, now: entry.date, family: $0)
            }
        }
        .configurationDisplayName("Up next")
        .description("The countdown to your next meeting, with Join when it starts.")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .accessoryRectangular, .accessoryCircular, .accessoryInline])
        #else
        .supportedFamilies([.systemSmall])
        #endif
    }
}

struct TasksWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "tasks", intent: TasksSettings.self, provider: TasksProvider()) { entry in
            Frame(link: entry.snap.signedOut ? .today : .tasks) {
                TasksWidgetView(snap: entry.snap, now: entry.date, family: $0,
                                source: entry.source.map { ($0.id, $0.name) })
            }
        }
        .configurationDisplayName("Tasks")
        .description("What is overdue and due today. Check things off here.")
        .disfavorCarPlaySmall()
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "today", provider: Provider()) { entry in
            Frame(link: .today) { TodayWidgetView(snap: entry.snap, now: entry.date, family: $0) }
        }
        .configurationDisplayName("Today")
        .description("Your meetings beside what is due.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct NextDaysWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "nextdays", provider: Provider()) { entry in
            Frame(link: .today) { _ in NextDaysView(snap: entry.snap, now: entry.date) }
        }
        .configurationDisplayName("Next days")
        .description("The five days after today.")
        .supportedFamilies([.systemLarge])
    }
}

struct ThreeDaysWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "threedays", provider: Provider()) { entry in
            Frame(link: .today) { _ in ThreeDaysView(snap: entry.snap, now: entry.date) }
        }
        .configurationDisplayName("Three days")
        .description("Today and the next two days, hour by hour.")
        .supportedFamilies([.systemExtraLarge])
    }
}

#if os(iOS)
/// The "+" never changes, so it loads nothing and is never refreshed.
struct StaticCaptureProvider: TimelineProvider {
    struct Entry: TimelineEntry { var date = Date.now }
    func placeholder(in context: Context) -> Entry { Entry() }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry()], policy: .never))
    }
}

/// Lock Screen "+".
struct CaptureWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "capture", provider: StaticCaptureProvider()) { _ in
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "plus").font(.title.weight(.semibold))
            }
            .accessibilityLabel("Quick capture")
            .widgetURL(DeepLink.capture.url)
            .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Quick capture")
        .description("Opens capture with the keyboard up.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct CaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "control.capture") {
            ControlWidgetButton(action: OpenCaptureIntent()) { Label("Quick capture", systemImage: "plus") }
        }
        .displayName("Quick capture")
        .description("Opens with the keyboard up.")
    }
}

#endif

@main
struct LumettoWidgets: WidgetBundle {
    var body: some Widget {
        UpNextWidget()
        #if os(iOS)
        DriveNextWidget()
        #endif
        TasksWidget()
        TodayWidget()
        NextDaysWidget()
        ThreeDaysWidget()
        #if os(iOS)
        CaptureWidget()
        CaptureControl()
        MeetingLiveActivity()
        #endif
    }
}
