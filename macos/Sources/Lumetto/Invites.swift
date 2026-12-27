// Calendar invitations: who is coming, and answering Yes, Maybe or No. Shared with the iOS app,
// so no AppKit or UIKit here.
import SwiftUI

/// The reply choices, as Google names them.
private let replies = [("accepted", "Yes", "checkmark"), ("tentative", "Maybe", "questionmark"), ("declined", "No", "xmark")]

private func status(_ response: String?) -> String {
    switch response {
    case "accepted": "Going"
    case "tentative": "Maybe"
    case "declined": "Declined"
    default: "Not answered"
    }
}

extension Event {
    var isUnanswered: Bool { isInvite && myResponse == "needsAction" }
    var isTentative: Bool { isInvite && myResponse == "tentative" }
    /// iCloud replies can only be given in the Calendar app.
    var canReply: Bool { isInvite && !isReadOnly && account != ICloudCalendars.account }
    var isInSeries: Bool { recurringEventId != nil }
}

extension Store {
    /// Google emails the organizer and guests, so there is no undo.
    func reply(to event: Event, _ response: String, all: Bool) async {
        await write("POST", eventPath(event) + "/rsvp", ["response": response, "scope": all ? "all" : "this"],
                    success: "Reply sent: \(status(response))")
    }
}

/// Yes, Maybe and No in an event's right-click or long-press menu.
struct InviteMenu: View {
    let event: Event
    @EnvironmentObject var store: Store

    var body: some View {
        if event.canReply {
            Menu("Reply to Invite", systemImage: "envelope") {
                ForEach(replies, id: \.0) { value, label, symbol in
                    if event.isInSeries {
                        Menu(label, systemImage: symbol) {
                            Button("This Event") { send(value, all: false) }
                            Button("All Events") { send(value, all: true) }
                        }
                    } else {
                        Button(label, systemImage: symbol) { send(value, all: false) }
                    }
                }
            }
        }
    }

    private func send(_ value: String, all: Bool) {
        Task { await store.reply(to: event, value, all: all) }
    }
}

private final class ReplyState: ObservableObject {
    /// A reply to a repeating event, waiting to hear which dates it is for.
    @Published var pending: String?
    @Published var sending = false
}

/// The invitation part of an event's details.
struct InviteSection: View {
    let event: Event
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    // Not @State: see build.sh about the macro. This file is shared with the iPhone app.
    @StateObject private var state = ReplyState()

    var body: some View {
        // The freshest copy, so the chosen reply shows once it is saved.
        let event = store.find(self.event) ?? self.event
        if event.isInvite {
            Section("Invitation · \(status(event.myResponse))") {
                if let who = event.organizer?.label { LabeledContent("From", value: who) }
                if event.canReply {
                    HStack {
                        ForEach(replies, id: \.0) { value, label, symbol in
                            Button { choose(value, for: event) } label: {
                                Label(label, systemImage: event.myResponse == value ? "\(symbol).circle.fill" : symbol)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(event.myResponse == value ? .brass : nil)
                            .accessibilityAddTraits(event.myResponse == value ? .isSelected : [])
                        }
                    }
                    .disabled(state.sending)
                    .confirmationDialog("Reply to a repeating event", isPresented: Binding(get: { state.pending != nil }, set: { if !$0 { state.pending = nil } }),
                                        titleVisibility: .visible, presenting: state.pending) { value in
                        Button("This event") { send(value, for: event, all: false) }
                        Button("All events") { send(value, for: event, all: true) }
                    }
                } else if event.account == ICloudCalendars.account {
                    Button("Reply in Calendar", systemImage: "calendar") {
                        #if os(iOS)
                        let url = URL(string: "calshow:\(Int((event.startDate ?? .now).timeIntervalSinceReferenceDate))")
                        #else
                        let url = URL(string: "ical://")
                        #endif
                        if let url { openURL(url) }
                    }
                }
                if let guests = event.attendees, !guests.isEmpty {
                    DisclosureGroup("\(guests.count) guest\(guests.count == 1 ? "" : "s")") {
                        ForEach(guests, id: \.self) { guest in
                            LabeledContent(guest.isSelf == true ? "You" : guest.label ?? "Guest", value: status(guest.responseStatus))
                        }
                    }
                }
            }
        }
    }

    private func choose(_ value: String, for event: Event) {
        if event.isInSeries { state.pending = value } else if value != event.myResponse { send(value, for: event, all: false) }
    }

    private func send(_ value: String, for event: Event, all: Bool) {
        state.sending = true
        Task {
            await store.reply(to: event, value, all: all)
            state.sending = false
        }
    }
}

extension View {
    /// Declined events are faded and struck through; unanswered and maybe ones get a dashed edge.
    func inviteStyle(_ event: Event, radius: CGFloat = 7) -> some View {
        strikethrough(event.isDeclined)
            .opacity(event.isDeclined ? 0.45 : 1)
            .overlay {
                if event.isUnanswered || event.isTentative {
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(event.tint, style: StrokeStyle(lineWidth: event.isUnanswered ? 1.5 : 1, dash: [4, 3]))
                        .allowsHitTesting(false)
                }
            }
    }
}
