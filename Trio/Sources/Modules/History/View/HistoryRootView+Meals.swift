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
            MealLabelRows(state: state, carbs: Array(carbEntryStored))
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
                    // Purple dot: these carbs were entered with a meal (a purple row above).
                    if WatchLabelStore.shared.label(forCarbsAt: meal.date) != nil {
                        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundColor(Color.purple)
                    }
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
            // Carbs that belong to a meal open the meal, so the two cannot drift apart.
            if !meal.isFPU, let label = WatchLabelStore.shared.label(forCarbsAt: meal.date) {
                WatchLabelStore.shared.editing = label
                return
            }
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

/// The Ate and "didn't eat" labels of the last 48 hours, newest first. A label is the meal: a tap
/// (or Edit) opens the meal page, and deleting it asks first and removes its carbs with it.
/// (2026-12-10: a label deleted to log the meal again left its carbs on board, and the meal was
/// bolused twice.)
struct MealLabelRows: View {
    let state: History.StateModel
    let carbs: [CarbEntryStored]
    @ObservedObject private var store = WatchLabelStore.shared
    @State private var deleting: WatchLabel?

    /// The carb entry made with this label: same moment, not fat or protein.
    private func entry(for label: WatchLabel) -> CarbEntryStored? {
        carbs.first { !$0.isFPU && abs(($0.date ?? .distantPast).timeIntervalSince(label.date)) <= 2 }
    }

    private func remove(_ label: WatchLabel) {
        if let entry = entry(for: label) {
            state.invokeCarbDeletionTask(entry.objectID, isFpuOrComplexMeal: entry.fat > 0 || entry.protein > 0)
        }
        WatchLabelStore.shared.delete(label)
    }

    private func grams(_ label: WatchLabel) -> Int? {
        entry(for: label).map { Int($0.carbs.rounded()) }
    }

    var body: some View {
        ForEach(store.labels.sorted { $0.date > $1.date }) { label in
            HStack {
                Image(systemName: "tag.fill").foregroundColor(Color.purple)
                Text("Meal")
                Text(label.text)
                MineDot()
                Spacer()
                Text(Formatter.dateFormatter.string(from: label.date))
            }
            .contentShape(Rectangle())
            .onTapGesture { store.editing = label }
            .swipeActions {
                Button("Delete", systemImage: "trash.fill", role: .none) { deleting = label }.tint(.red)
                Button("Edit", systemImage: "pencil", role: .none) { store.editing = label }.tint(.blue)
            }
            .contextMenu {
                Button("Delete", systemImage: "trash.fill", role: .destructive) { deleting = label }
                Button("Edit", systemImage: "pencil") { store.editing = label }
            }
            // One sheet per row, shown only by the row being edited.
            .sheet(isPresented: Binding(
                get: { store.editing?.id == label.id },
                set: { if !$0 { store.editing = nil } }
            )) {
                MealLabelEditor(label: label, entry: entry(for: label), state: state) { remove(label) }
            }
            .confirmationDialog(
                "Delete \(label.text)?",
                isPresented: Binding(get: { deleting?.id == label.id }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible
            ) {
                Button(grams(label).map { "Delete meal and its \($0) g of carbs" } ?? "Delete meal", role: .destructive) {
                    remove(label)
                    deleting = nil
                }
                Button("Change the meal instead") {
                    deleting = nil
                    store.editing = label
                }
                Button("Cancel", role: .cancel) { deleting = nil }
            } message: {
                Text(
                    grams(label) != nil
                        ? "Its carbs are removed with it. Insulin already given stays, and Trio then counts that insulin with no carbs. If you are logging it again, change the meal instead so it is not dosed twice."
                        : "No carbs were entered with this label."
                )
            }
        }
    }
}

/// The meal page in History: what it was, its carbs and its time, changed in place.
struct MealLabelEditor: View {
    let label: WatchLabel
    let entry: CarbEntryStored?
    let state: History.StateModel
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picked = false
    @State private var grams = 0
    @State private var date = Date()
    @State private var loaded = false
    @State private var choosing = false
    @State private var askDelete = false
    @State private var after: String?

    private var before: Int { entry.map { Int($0.carbs.rounded()) } ?? 0 }
    private var changed: Bool {
        picked || grams != before || abs(date.timeIntervalSince(label.date)) >= 30
    }

    private func save() {
        let moved = abs(date.timeIntervalSince(label.date)) >= 30
        if let entry, grams != before || moved {
            state.updateEntry(
                entry.objectID,
                newCarbs: Decimal(grams),
                newFat: Decimal(entry.fat),
                newProtein: Decimal(entry.protein),
                newNote: entry.note ?? "",
                newDate: date,
                newTagIDs: entry.tagIDs
            )
        }
        WatchLabelStore.shared.change(label, date: date, text: picked ? name : nil)
        if picked {
            // The name Z-Score and "What I ate" use for this meal, at its (new) time.
            AteNames.shared.mark(key: AteNames.key(date), name: name, state: nil)
        }
        if entry != nil, grams > before {
            after =
                "Carbs went from \(before) g to \(grams) g. Insulin already given is unchanged. For the extra \(grams - before) g, open the + page: its calculator counts what is already on board and suggests only what is still needed."
        } else if entry != nil, grams < before {
            after =
                "Carbs went from \(before) g to \(grams) g. Insulin already given is unchanged, so it now covers \(before - grams) g more than the meal. Watch for a low."
        } else {
            dismiss()
        }
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("What it was")) {
                    Button { choosing = true } label: {
                        HStack {
                            Text("Meal").foregroundStyle(Color.primary)
                            Spacer()
                            Text(name).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if entry != nil {
                    Section(
                        header: Text("Carbs"),
                        footer: Text("Changes the carb entry made with this meal. It was \(before) g.")
                    ) {
                        Stepper(value: $grams, in: 1 ... 250, step: 5) {
                            Text("\(grams) g")
                        }
                    }
                } else {
                    Section(footer: Text("No carb entry was made with this label, so there are no carbs to change here.")) {}
                }
                Section(header: Text("When it was eaten")) {
                    DatePicker("Time", selection: $date, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                }
                Section(footer: Text("Insulin already given cannot be changed here.")) {
                    Button("Delete meal", role: .destructive) { askDelete = true }
                }
            }
            .navigationTitle("Meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Save") { save() }.disabled(!changed) }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                name = label.text
                grams = before
                date = label.date
            }
            .sheet(isPresented: $choosing) {
                MealLabelPicker(current: name, grams: grams) { chosen, carbs in
                    name = chosen
                    picked = true
                    if let carbs, entry != nil { grams = carbs }
                }
            }
            .confirmationDialog("Delete \(label.text)?", isPresented: $askDelete, titleVisibility: .visible) {
                Button(entry != nil ? "Delete meal and its \(before) g of carbs" : "Delete meal", role: .destructive) {
                    onDelete()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    entry != nil
                        ? "Its carbs are removed with it. Insulin already given stays, and Trio then counts that insulin with no carbs."
                        : "No carbs were entered with this label."
                )
            }
            .alert("Saved", isPresented: Binding(get: { after != nil }, set: { if !$0 { after = nil } })) {
                Button("OK") {
                    after = nil
                    dismiss()
                }
            } message: {
                Text(after ?? "")
            }
        }
    }
}

/// Saved meals for the meal page: search, starred first, then A to Z, or a new name.
struct MealLabelPicker: View {
    let current: String
    /// Carbs of the entry being edited: a new meal is saved with them.
    let grams: Int
    /// The meal's name and, for a saved meal, its carbs.
    let onPick: (String, Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    private let saved: [MealPreset] = MealPresetStore.shared.all

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func shown(starred: Bool) -> [MealPreset] {
        let q = query.lowercased()
        return saved
            .filter { $0.starred == starred && (q.isEmpty || $0.name.lowercased().contains(q)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func row(_ meal: MealPreset) -> some View {
        Button {
            onPick(meal.name, meal.carbsNow)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meal.name).foregroundStyle(Color.primary)
                    Text("\(meal.carbsNow) g").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if meal.name == current { Image(systemName: "checkmark").foregroundStyle(Color.purple) }
            }
        }
    }

    var body: some View {
        NavigationView {
            List {
                if !query.isEmpty, !saved.contains(where: { $0.name.caseInsensitiveCompare(query) == .orderedSame }) {
                    Section(footer: Text("Saved as a new meal with this entry's carbs.")) {
                        Button("New meal: \(query)") {
                            let name = String(query.prefix(MealPreset.nameLimit))
                            var made = MealPreset()
                            made.name = name
                            made.starred = false
                            made.portions = 0
                            if grams > 0 { made.carbsNow = min(max(grams, 5), 150) }
                            MealPresetStore.shared.save(made)
                            FoodLog.changed("added", meal: made, source: "named")
                            onPick(name, nil)
                            dismiss()
                        }
                    }
                }
                let starred = shown(starred: true)
                if !starred.isEmpty {
                    Section(header: Text("Starred")) { ForEach(starred) { row($0) } }
                }
                let rest = shown(starred: false)
                if !rest.isEmpty {
                    Section(header: Text("All meals")) { ForEach(rest) { row($0) } }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type a new name")
            .navigationTitle("What was it?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Back") { dismiss() } } }
        }
    }
}
