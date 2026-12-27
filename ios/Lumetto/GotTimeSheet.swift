import SwiftUI

/// Pick how long you have and get the tasks that fit, soonest first.
struct GotTimeSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var mobile: Mobile
    @Environment(\.dismiss) private var dismiss
    @AppStorage("gotTimeMinutes") private var budget = 15
    /// Raised when an estimate changes, so the list is worked out again.
    @State private var changes = 0

    var body: some View {
        let _ = changes
        let (all, now, ahead, unsure) = store.gotTime(budget)

        NavigationStack {
            List {
                section("Fits now", now)
                section("Get ahead", ahead)
                section("Not sure how long", unsure)
            }
            .canvasBackground()
            .overlay {
                if now.isEmpty && ahead.isEmpty && unsure.isEmpty {
                    ContentUnavailableView("Nothing fits \(budget) minutes", systemImage: "hourglass")
                }
            }
            .safeAreaBar(edge: .top) {
                Picker("Time you have", selection: $budget) {
                    ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.bottom, 8)
            }
            .navigationTitle("Got time?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        // One at a time: the list fills in as the guesses arrive.
        .task(id: all.map(\.id)) {
            for task in all {
                if Task.isCancelled { return }
                if GotTime.estimate(task.title, notes: task.notes) == nil {
                    await GotTime.guess(task.title, notes: task.notes)
                    changes += 1
                }
            }
        }
        .sensoryFeedback(.success, trigger: mobile.ticks)
    }

    @ViewBuilder private func section(_ title: String, _ tasks: [TaskItem]) -> some View {
        if !tasks.isEmpty {
            Section(title) {
                ForEach(tasks) { task in
                    HStack(spacing: 0) {
                        TaskCell(task: task)
                        estimateMenu(task)
                    }
                    .listRowBackground(Color.surface)
                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 12))
                }
            }
        }
    }

    /// The estimate, tapped to correct it.
    private func estimateMenu(_ task: TaskItem) -> some View {
        let known = GotTime.estimate(task.title, notes: task.notes)
        return Menu {
            ForEach([5, 15, 30, 60, GotTime.long], id: \.self) { minutes in
                Button(minutes == GotTime.long ? "Over an hour" : "\(minutes) minutes") {
                    GotTime.choose(minutes, for: task.title)
                    changes += 1
                }
            }
        } label: {
            Text(known.map { GotTime.label($0.minutes, guess: $0.guess) } ?? "…")
                .font(.subheadline).monospacedDigit().foregroundStyle(Color.brass)
                .frame(minWidth: 52, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Time estimate for \(task.title)")
    }
}
