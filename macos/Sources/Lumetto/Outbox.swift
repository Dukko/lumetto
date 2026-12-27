import SwiftUI

// Trello and calendar changes made without a connection. They are written to disk, shown on screen
// right away, and sent in order once the server answers again.

extension Store {
    private var hasSendable: Bool { pending.contains { $0.problem == nil && !$0.isWaiting } }

    /// Sends a change now, or keeps it for later. Returns true when it was kept.
    /// Throws what the server said when it refused.
    func deliver(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> Bool {
        var change = PendingChange(method: method, path: path,
                                   body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) })
        // A view opened before the server named something still has the stand-in.
        for (old, new) in renamed { change.rename(old, to: new) }
        guard PendingChange.canWait(change.path) else {
            _ = try await API.send(method, change.path, body: body)
            return false
        }
        // Behind anything already waiting, so changes arrive in the order they were made.
        if pending.contains(where: { $0.problem == nil }) || change.isWaiting {
            enqueue(change)
            await sendPending()
            guard let left = pending.first(where: { $0.id == change.id }) else { return false }
            if let problem = left.problem {
                discard(left)
                throw ServerError(errorDescription: problem)
            }
            return true
        }
        do {
            _ = try await API.send(method, change.path, body: change.body == nil ? nil : change.fields)
            return false
        } catch {
            guard PendingChange.isWorthRetrying(error, method: method) else { throw error }
            if error is NeedsSignIn { needsSignIn = true }
            enqueue(change)
            return true
        }
    }

    func enqueue(_ new: PendingChange) {
        var change = new
        if change.creates { change.tempID = PendingChange.tempPrefix + change.id.uuidString }
        change.title = title(of: change)
        var shown = data
        change.apply(to: &shown)
        if shown != data { data = shown }
        overviewETag = nil
        PendingChange.queue(change, into: &pending, sending: sendingID)
        keepSending()
    }

    private func title(of change: PendingChange) -> String {
        let p = change.parts
        let card = p.first == "trello" && p.count > 2 ? allCards.first { $0.id == p[2] }?.name : nil
        let event = p.first == "calendar" && p.count >= 5 ? data.calendar?.events?.first { $0.id == p[4] }?.summary : nil
        return change.title(card: card, event: event)
    }

    /// What the server said, with the changes it hasn't had yet on top.
    func withPending(_ overview: Overview) -> Overview {
        var out = overview
        for change in pending where change.problem == nil { change.apply(to: &out) }
        return out
    }

    /// Sends what is waiting. Anyone calling while it runs waits for the same run.
    func sendPending() async {
        if let sending { return await sending.value }
        let run = Task {
            await drain()
            sending = nil
        }
        sending = run
        await run.value
    }

    private func drain() async {
        var sent = 0
        while let change = PendingChange.nextSendable(in: pending) {
            sendingID = change.id
            defer { sendingID = nil }
            do {
                let reply = try await API.send(change.method, change.path, body: change.body == nil ? nil : change.fields)
                pending.removeAll { $0.id == change.id }
                if let temp = change.tempID { name(temp, from: reply) }
                sent += 1
            } catch {
                var stop = false
                switch change.failure(error) {
                case .done:
                    pending.removeAll { $0.id == change.id }
                    sent += 1
                case .retry(let signIn):
                    if signIn { needsSignIn = true }
                    stop = true
                case .refused(let problem):
                    if let i = pending.firstIndex(where: { $0.id == change.id }) {
                        pending[i].problem = problem
                        show("Couldn’t send \(pending[i].title)", isError: true)
                    }
                }
                if stop { break }
            }
        }
        guard sent > 0 else { return }
        show("Sent \(sent) saved change\(sent == 1 ? "" : "s")")
        overviewETag = nil
        await refresh()
    }

    /// Gives later changes the id the server chose for something just created.
    private func name(_ temp: String, from reply: Data) {
        let json = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
        guard let id = (json?["id"] ?? (json?["event"] as? [String: Any])?["id"]) as? String else { return }
        renamed[temp] = id
        for i in pending.indices { pending[i].rename(temp, to: id) }
    }

    /// Takes in what the share sheet left, then keeps trying until nothing is waiting.
    func keepSending() {
        for found in PendingChange.shared() {
            // Kept before the file goes. Enqueuing looks here again, hence the check.
            if !pending.contains(where: { $0.id == found.change.id }) { enqueue(found.change) }
            try? FileManager.default.removeItem(at: found.file)
        }
        guard retrying == nil, hasSendable else { return }
        retrying = Task {
            // Signed out, nothing can get through. The next load after signing in starts this again.
            while !Task.isCancelled && hasSendable && !needsSignIn {
                // The first try waits too: whatever queued this just failed to get through.
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
                await sendPending()
            }
            retrying = nil
        }
    }

    func sendNow() async {
        for i in pending.indices { pending[i].problem = nil }
        await sendPending()
        if hasSendable {
            show("Still can’t reach the server", isError: true)
            keepSending()
        }
    }

    func discard(_ change: PendingChange) {
        pending.removeAll { $0.id == change.id || change.tempID.map($0.mentions) == true }
        overviewETag = nil
        // Back to what the server last said, which also works without a connection.
        if let saved = savedOverview() { data = withPending(saved) }
        Task { await refresh() }
    }

    /// For signing out.
    func forgetPending() {
        retrying?.cancel()
        pending = []
        renamed = [:]
        PendingChange.emptyShareInbox()
    }
}

/// How many changes are waiting, with what each one is. Shows nothing when there are none.
struct OutboxStatus: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let refused = store.pending.filter { $0.problem != nil }.count
        let waiting = store.pending.count - refused
        let label = [waiting > 0 ? "\(waiting) change\(waiting == 1 ? "" : "s") waiting to send" : nil,
                     refused > 0 ? "\(refused) couldn’t be sent" : nil].compactMap { $0 }.joined(separator: " · ")
        if !store.pending.isEmpty {
            Menu {
                Button("Send Now", systemImage: "arrow.clockwise") { Task { await store.sendNow() } }
                Divider()
                ForEach(store.pending) { change in
                    Menu(change.problem == nil ? change.title : "Not sent: \(change.title)") {
                        if let problem = change.problem { Text(problem) }
                        Button("Discard", systemImage: "trash", role: .destructive) { store.discard(change) }
                    }
                }
            } label: {
                Label(label, systemImage: refused > 0 ? "exclamationmark.icloud" : "icloud.and.arrow.up")
            }
        }
    }
}
