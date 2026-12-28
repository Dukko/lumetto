import Foundation

/// The data in the approved drawings, for the widget gallery.
enum Sample {
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }
    static var now: Date { at(13, 10, 12) }

    private static func event(_ title: String, _ day: Int, _ from: (Int, Int), _ to: (Int, Int), work: Bool = true,
                              place: String = "", join: String? = nil, allDay: Bool = false, ooo: Bool = false) -> WidgetEvent {
        WidgetEvent(id: "\(day)\(title)", title: title, start: allDay ? at(day, 0) : at(day, from.0, from.1),
                    end: allDay ? at(day + 1, 0) : at(day, to.0, to.1), allDay: allDay, ooo: ooo,
                    account: work ? "Work" : "Personal", work: work, place: place,
                    join: join.flatMap(URL.init(string:)),
                    physicalPlace: Event(id: "", location: place).physicalLocation)
    }

    private static func task(_ title: String, card: Bool, _ day: Int, _ hour: Int?, _ source: String,
                             progress: (Int, Int)? = nil) -> WidgetTask {
        WidgetTask(id: (card ? "trello:" : "reminder:") + title, title: title, card: card, due: at(day, hour ?? 9),
                   allDay: hour == nil, source: source, filterKey: "", progress: progress)
    }

    static var snapshot: Snapshot {
        Snapshot(events: [
            event("Advisor check-in", 13, (9, 30), (10, 30), join: "https://work.zoom.us/j/1"),
            event("Lab meeting", 13, (11, 0), (12, 0), place: "Room 214"),
            event("Office hours", 13, (13, 0), (14, 30), work: false),
            event("Seminar", 14, (9, 0), (10, 30), place: "Room 310"),
            event("Lunch with Sam", 14, (12, 0), (13, 0), work: false),
            event("Writing block", 14, (14, 0), (16, 0), work: false),
            event("Review", 14, (16, 0), (17, 0)),
            event("Abstract deadline", 15, (0, 0), (0, 0), allDay: true),
            event("1:1 with RA", 15, (10, 0), (11, 0)),
            event("Committee", 15, (14, 0), (15, 30)),
            event("Climbing", 16, (10, 0), (12, 0), work: false),
            event("Holiday", 18, (0, 0), (0, 0), allDay: true, ooo: true),
        ], tasks: [
            task("Email the IRB", card: false, 12, nil, "Reminders"),
            task("Renew parking permit", card: false, 11, nil, "Errands"),
            task("Revise grant budget", card: true, 13, 17, "Lab grants", progress: (2, 5)),
            task("Send recommendation letter", card: true, 13, nil, "Teaching"),
            task("Pick up prescription", card: false, 13, 18, "Errands"),
            task("Figures for R01", card: true, 14, nil, "Lab grants"),
            task("Abstract deadline", card: false, 15, nil, "Reminders"),
        ])
    }
}
