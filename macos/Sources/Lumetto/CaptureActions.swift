// The parts of Quick capture that need the app's own types. The parser is in LumettoCore.
import Foundation

extension Store {
    /// Saves confirmed items one by one and returns the ones that failed, so a retry can't duplicate.
    func add(_ items: [CaptureItem]) async -> [CaptureItem] {
        var failed: [CaptureItem] = []
        for item in items {
            if item.kind == .reminder && usingEventKit {
                let ok = await createReminder(
                    title: item.title,
                    listId: item.listID,
                    due: item.hasDate ? item.start : nil,
                    allDay: item.allDay,
                    notes: item.notes.isEmpty ? nil : item.notes
                )
                if !ok { failed.append(item) }
                continue
            }
            let (path, body) = item.request
            if !(await write("POST", path, body)) { failed.append(item) }
        }
        if failed.isEmpty { show("Added \(items.count) item\(items.count == 1 ? "" : "s")") }
        return failed
    }
}

extension CaptureItem {
    /// The next full hour when no day was named, 9:00 on the day when it was.
    mutating func scheduleForTimeBlock() {
        if !hasDate {
            start = Calendar.current.nextDate(after: .now, matching: DateComponents(minute: 0),
                                              matchingPolicy: .nextTime) ?? .now
        }
        allDay = false
        hasDate = true
    }
}
