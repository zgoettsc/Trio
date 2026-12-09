import CoreData
import SwiftUI

extension History.RootView {
    var mealsList: some View {
        List {
            HStack {
                Text("Type").foregroundStyle(.secondary)
                Spacer()
                filterFutureEntriesButton
            }
            MealLabelRows()
            if !carbEntryStored.isEmpty {
                ForEach(carbEntryStored.filter({ !showFutureEntries ? $0.date ?? Date() <= Date() : true })) { item in
                    mealView(item)
                }
            } else {
                ContentUnavailableView(
                    String(localized: "No data."),
                    systemImage: "fork.knife"
                )
            }
        }.listRowBackground(Color.chart)
    }

    @ViewBuilder func mealView(_ meal: CarbEntryStored) -> some View {
        VStack {
            HStack {
                if meal.isFPU {
                    Image(systemName: "circle.fill").foregroundColor(Color.orange.opacity(0.5))
                    Text("Fat / Protein")
                    Text(
                        (Formatter.decimalFormatterWithTwoFractionDigits.string(for: meal.carbs) ?? "0") +
                            String(localized: " g", comment: "gram of carbs")
                    )
                } else {
                    Image(systemName: "circle.fill").foregroundColor(Color.loopYellow)
                    Text("Carbs")
                    Text(
                        (Formatter.decimalFormatterWithTwoFractionDigits.string(for: meal.carbs) ?? "0") +
                            String(localized: " g", comment: "gram of carb equilvalents")
                    )
                }

                Spacer()

                Text(Formatter.dateFormatter.string(from: meal.date ?? Date()))
                    .moveDisabled(true)
            }
            if let note = meal.note, note != "" {
                HStack {
                    Image(systemName: "square.and.pencil")
                    Text(note)
                    Spacer()
                }.padding(.top, 5).foregroundColor(.secondary)
            }
            let tagIds = Set(meal.tagIDs)
            if !tagIds.isEmpty {
                let library = state.settingsManager.settings.mealTags
                let picked = library
                    .filter { tagIds.contains($0.id) }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                if !picked.isEmpty {
                    FlowLayoutWrap(spacing: 4) {
                        ForEach(picked) { tag in
                            Text(tag.name)
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.blue.opacity(0.15)))
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        // A tap opens the editor too; it was only behind a swipe or a long press.
        .contentShape(Rectangle())
        .onTapGesture {
            guard state.settingsManager.settings.useFPUconversion || !meal.isFPU else { return }
            state.carbEntryToEdit = meal
            state.showCarbEntryEditor = true
        }
        .contextMenu {
            Button(
                "Delete",
                systemImage: "trash.fill",
                role: .destructive,
                action: { requestDelete(.carbs(meal)) }
            ).tint(.red)

            Button(
                "Edit",
                systemImage: "pencil",
                role: .none,
                action: {
                    state.carbEntryToEdit = meal
                    state.showCarbEntryEditor = true
                }
            )
            .tint(!state.settingsManager.settings.useFPUconversion && meal.isFPU ? Color(.systemGray4) : Color.blue)
            .disabled(!state.settingsManager.settings.useFPUconversion && meal.isFPU)
        }
        .swipeActions {
            Button(
                "Delete",
                systemImage: "trash.fill",
                role: .none,
                action: { requestDelete(.carbs(meal)) }
            ).tint(.red)

            Button(
                "Edit",
                systemImage: "pencil",
                role: .none,
                action: {
                    state.carbEntryToEdit = meal
                    state.showCarbEntryEditor = true
                }
            )
            .tint(!state.settingsManager.settings.useFPUconversion && meal.isFPU ? Color(.systemGray4) : Color.blue)
            .disabled(!state.settingsManager.settings.useFPUconversion && meal.isFPU)
        }
    }
}

/// The Ate and "didn't eat" labels of the last 48 hours, newest first, with swipe to delete.
/// A label is a marker only; carbs entered for the same meal are their own rows below.
struct MealLabelRows: View {
    @ObservedObject private var store = WatchLabelStore.shared
    /// The label whose time is being changed, and the time picked for it.
    @State private var editing: WatchLabel?
    @State private var editedDate = Date()

    private func edit(_ label: WatchLabel) {
        editedDate = label.date
        editing = label
    }

    var body: some View {
        ForEach(store.labels.sorted { $0.date > $1.date }) { label in
            HStack {
                Image(systemName: "tag.fill").foregroundColor(Color.purple)
                Text("Label")
                Text(label.text)
                MineDot()
                Spacer()
                Text(Formatter.dateFormatter.string(from: label.date))
            }
            .contentShape(Rectangle())
            .onTapGesture { edit(label) }
            .swipeActions {
                Button("Delete", systemImage: "trash.fill", role: .none) {
                    WatchLabelStore.shared.delete(label)
                }.tint(.red)
                Button("Edit", systemImage: "pencil", role: .none) {
                    edit(label)
                }.tint(.blue)
            }
            .contextMenu {
                Button("Delete", systemImage: "trash.fill", role: .destructive) {
                    WatchLabelStore.shared.delete(label)
                }
                Button("Edit", systemImage: "pencil") { edit(label) }
            }
            // One sheet per row, shown only by the row being edited.
            .sheet(isPresented: Binding(
                get: { editing?.id == label.id },
                set: { if !$0 { editing = nil } }
            )) {
                labelEditor(label)
            }
        }
    }

    private func labelEditor(_ label: WatchLabel) -> some View {
            NavigationView {
                Form {
                    Section(
                        header: Text("When it was eaten"),
                        footer: Text(
                            "Moves the label only. Carbs and insulin for the meal are their own entries; change a carb entry's time from its own row."
                        )
                    ) {
                        DatePicker(
                            "Time",
                            selection: $editedDate,
                            in: ...Date(),
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                    Section {
                        HStack {
                            Text("Label")
                            Spacer()
                            Text(label.text).foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("Edit label")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { editing = nil }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") {
                            WatchLabelStore.shared.move(label, to: editedDate)
                            editing = nil
                        }
                    }
                }
            }
    }
}
