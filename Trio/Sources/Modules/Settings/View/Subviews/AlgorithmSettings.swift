//
//  FeatureSettingsView.swift
//  Trio
//
//  Created by Deniz Cengiz on 26.07.24.
//
import Charts
import Foundation
import SwiftUI
import Swinject

struct AlgorithmSettings: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Oref Algorithm"),
                content: {
                    Text("Super Micro Bolus (SMB)").navigationLink(to: .smbSettings, from: self)
                    Text("Autosens").navigationLink(to: .autosensSettings, from: self)
                    Text("Dynamic ISF").navigationLink(to: .dynamicISF, from: self)
                    Text("Target Behavior").navigationLink(to: .targetBehavior, from: self)
                    SettingsMenuRow(title: "Advanced", detail: "Safety multipliers, insulin curve, carb impact")
                        .navigationLink(to: .algorithmAdvancedSettings, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Your Additions"),
                content: {
                    SettingsMenuRow(title: "Smart Sense", detail: "Garmin-informed sensitivity", mark: .mine)
                        .navigationLink(to: .smartSenseSettings, from: self)
                }
            )
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Automation")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/// Eating, boluses for food, and carbs for lows.
struct MealsRescueView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel
    /// The photo carb settings page is opened from here directly, so its model is kept here.
    @StateObject private var photoState = AIInsightsConfig.StateModel()

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Bolusing for Food"),
                content: {
                    SettingsMenuRow(title: "Bolus Calculator", detail: "Presets, reduced and super bolus, tough meal", mark: .some)
                        .navigationLink(to: .bolusCalculatorConfig, from: self)
                    SettingsMenuRow(title: "Meal Entry", detail: "Limits per entry, fat and protein")
                        .navigationLink(to: .mealSettings, from: self)
                    NavigationLink(destination: AIInsightsConfig.PhotoCarbSettingsView(state: photoState)) {
                        SettingsMenuRow(title: "Photo Carb Estimates", detail: "Default portion and the instructions used", mark: .mine)
                    }
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Lows"),
                content: {
                    NavigationLink(destination: RescuePresetsConfigView()) {
                        SettingsMenuRow(title: "Rescue Carb Presets", detail: "The amounts offered on the phone and watch", mark: .mine)
                    }
                    NavigationLink(destination: MealPresetsSettingsView()) {
                        SettingsMenuRow(title: "Meal Presets", detail: "A dosing profile per named meal, starred onto the watch", mark: .mine)
                    }
                    NavigationLink(destination: RescueHoldSettingsView()) {
                        SettingsMenuRow(title: "Rescue Hold", detail: "No automatic boluses for a while after rescue carbs", mark: .mine)
                    }
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Your Additions"),
                content: {
                    NavigationLink(destination: MealPlanSettingsView(resolver: resolver, part: .meals)) {
                        SettingsMenuRow(title: "Meal Sizes and Slow Meals", detail: "Carbs per size, carbs and a bolus offered, later portions", mark: .mine)
                    }
                    NavigationLink(destination: HeldBolusSettingsView()) {
                        SettingsMenuRow(title: "Held Meal Bolus", detail: "Hold a meal bolus until glucose rises", mark: .mine)
                    }
                    NavigationLink(destination: LowGuardSettingsView()) {
                        SettingsMenuRow(title: "Low Guards", detail: "Stale carbs, falling into a meal, old carbs written off", mark: .mine)
                    }
                    NavigationLink(destination: StrategySuggestionsSettingsView()) {
                        SettingsMenuRow(title: "Strategy Suggestions", detail: "The meal judge: limits, cost, unusual meals", mark: .mine)
                    }
                    NavigationLink(destination: MealPlanSettingsView(resolver: resolver, part: .watch)) {
                        SettingsMenuRow(title: "Bolus on the Watch", detail: "How to confirm on the watch, bolus check", mark: .mine)
                    }
                    NavigationLink(destination: EatingModeTuningView()) {
                        SettingsMenuRow(title: "Eating Mode Tuning", detail: "Meal detection", mark: .mine)
                    }
                    NavigationLink(destination: MealClassifierRulesView()) {
                        SettingsMenuRow(title: "Classification Rules", detail: "Meal detection", mark: .mine)
                    }
                    SettingsMenuRow(title: "Physio Testing", detail: "Absorption tests and their results", mark: .mine)
                        .navigationLink(to: .physioTesting, from: self)
                }
            )
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .onAppear {
            if photoState.isInitial {
                photoState.resolver = resolver
                photoState.isInitial = false
            }
        }
        .navigationTitle("Meals and Rescue")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/// A meal bolus held until glucose rises: the switch and every number of its rule.
/// Settings > Algorithm > Low Guards: three rules against lows that follow a bolus, each with
/// its own switch and numbers, and one switch that makes all of them record-only.
struct LowGuardSettingsView: View {
    @AppStorage(LowGuardConfig.recordOnlyKey) private var recordOnly: Bool = false
    @AppStorage(LowGuardConfig.staleKey) private var stale: Bool = true
    @AppStorage(LowGuardConfig.staleMinCarbsKey) private var staleMinCarbs: Int = LowGuardConfig.staleMinCarbsDefault
    @AppStorage(LowGuardConfig.staleFall30Key) private var staleFall30: Int = LowGuardConfig.staleFall30Default
    @AppStorage(LowGuardConfig.staleCountedKey) private var staleCounted: Int = LowGuardConfig.staleCountedDefault
    @AppStorage(LowGuardConfig.fallingKey) private var falling: Bool = true
    @AppStorage(LowGuardConfig.fallingFall15Key) private var fallingFall15: Int = LowGuardConfig.fallingFall15Default
    @AppStorage(LowGuardConfig.fallingIOBTenthsKey) private var fallingIOBTenths: Int = LowGuardConfig.fallingIOBTenthsDefault
    @AppStorage(LowGuardConfig.fallingHeldKey) private var fallingHeld: Int = LowGuardConfig.fallingHeldDefault
    @AppStorage(LowGuardConfig.writeOffKey) private var writeOff: Bool = true
    @AppStorage(LowGuardConfig.writeOffHoursKey) private var writeOffHours: Int = LowGuardConfig.writeOffHoursDefault
    @AppStorage(LowGuardConfig.writeOffBelowKey) private var writeOffBelow: Int = LowGuardConfig.writeOffBelowDefault
    @AppStorage(HeldBolusConfig.enabledKey) private var heldEnabled: Bool = false

    var body: some View {
        Form {
            Section(
                footer: Text(
                    "Three rules against lows that follow a bolus. Each only ever takes insulin off or delays it, says so on the dose step before you confirm, and is written to the record every time it acts. With Record only on, nothing is changed: the record shows what each rule would have done."
                )
            ) {
                Toggle("Record only (change no dose)", isOn: $recordOnly)
            }
            Section(
                header: Text("1. Stale carbs at bolus time"),
                footer: Text(
                    "The recommendation normally charges for every gram still on board from earlier meals. When glucose has been falling through them, they count for less. You can still type any bolus you like."
                )
            ) {
                Toggle("On", isOn: $stale)
                if stale {
                    Stepper("At least \(staleMinCarbs) g on board from earlier", value: $staleMinCarbs, in: 5 ... 40, step: 5)
                    Stepper("Glucose down \(staleFall30) or more in 30 min", value: $staleFall30, in: 5 ... 40, step: 5)
                    Stepper("Earlier carbs then count at \(staleCounted)%", value: $staleCounted, in: 0 ... 100, step: 25)
                }
            }
            Section(
                header: Text("2. Falling into a meal"),
                footer: Text(
                    heldEnabled
                        ? "On the dose step, \"Hold bolus until rising\" comes on by itself with the reason under it. You can flip it off there, or hold all of it. The held part is given when glucose is rising above its line, exactly as a held meal bolus is (Held Meal Bolus has the line, the rise and the time limit). No automatic boluses while it waits; rescue carbs drop it."
                        : "Needs Held Meal Bolus switched on: it does the waiting and the giving. While that is off, this rule only writes down what it would have done."
                )
            ) {
                Toggle("On", isOn: $falling)
                if falling {
                    Stepper("Glucose down \(fallingFall15) or more in 15 min", value: $fallingFall15, in: 5 ... 40, step: 5)
                    Stepper(
                        "And \(String(format: "%.1f", Double(fallingIOBTenths) / 10)) U or more on board",
                        value: $fallingIOBTenths, in: 0 ... 50, step: 5
                    )
                    Stepper("Starts on \(fallingHeld)% of the bolus held", value: $fallingHeld, in: 25 ... 75, step: 25)
                }
            }
            Section(
                header: Text("3. Old carbs written off"),
                footer: Text(
                    "After a reading under the line, or rescue carbs, carb entries older than this stop counting for the loop, so it does not dose for carbs that never showed up once you turn back up. The entries stay in History. It only moves forward: entries written off stay written off."
                )
            ) {
                Toggle("On", isOn: $writeOff)
                if writeOff {
                    Stepper("A reading under \(writeOffBelow)", value: $writeOffBelow, in: 60 ... 90, step: 5)
                    Stepper("Writes off carbs older than \(writeOffHours) h", value: $writeOffHours, in: 2 ... 5)
                }
            }
        }
        .navigationTitle("Low Guards")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HeldBolusSettingsView: View {
    @AppStorage(HeldBolusConfig.enabledKey) private var enabled: Bool = false
    @AppStorage(HeldBolusConfig.preselectKey) private var preselect: Bool = true
    @AppStorage(HeldBolusConfig.floorKey) private var floor: Int = HeldBolusConfig.floorDefault
    @AppStorage(HeldBolusConfig.overStartKey) private var overStart: Int = HeldBolusConfig.overStartDefault
    @AppStorage(HeldBolusConfig.rise15Key) private var rise15: Int = HeldBolusConfig.rise15Default
    @AppStorage(HeldBolusConfig.expiryMinutesKey) private var expiry: Int = HeldBolusConfig.expiryMinutesDefault

    private func note(_ text: String) -> some View {
        Text(text).lineLimit(nil).font(.footnote).foregroundColor(.secondary)
    }

    var body: some View {
        Form {
            Group {
                Section {
                    Toggle(isOn: $enabled) { MineLabel("Offer to hold a meal bolus until glucose rises") }
                    note(
                        "Off: nothing changes. On: the bolus screen shows \"Hold until glucose rises\" when you enter carbs with a bolus. The carbs are entered at once; the bolus you approve is not given, and Trio gives no automatic boluses while it waits (temp basals still follow glucose). It is given later, with nobody confirming, when the rule below is met. The amount is then the lesser of what you approved and what is needed at that moment (carbs on board over your ratio, plus the correction, less insulin on board), never more than Max Bolus."
                    )
                    Toggle(isOn: $preselect) { MineLabel("Switch it on for me for a slow meal while glucose is not rising") }
                    note("Off: the switch on the bolus screen always starts off and you choose each time.")
                }
                Section(header: Text("When It Is Given")) {
                    Stepper(value: $floor, in: 90 ... 180, step: 5) { MineLabel("Glucose at least \(floor)") }
                    Stepper(value: $overStart, in: 0 ... 50, step: 5) { MineLabel("And at least \(overStart) over where it started") }
                    note("Both must hold: the higher of the two is the line. Higher numbers wait longer and are safer against a false start; lower numbers give the insulin sooner.")
                    Stepper(value: $rise15, in: 3 ... 30) { MineLabel("Risen at least \(rise15) in 15 minutes") }
                    note("The last reading must be up as well. On 2026-12-05 three rising readings (73 to 91) came just before a fall to 48, which is why turning up alone is not enough.")
                }
                Section(header: Text("When It Is Dropped")) {
                    Stepper(value: $expiry, in: 30 ... 240, step: 15) { MineLabel("Not given within \(expiry) minutes") }
                    note("Also dropped after rescue carbs. Never given on a reading older than 10 minutes, with the loop open, or during a low alert. One at a time: a new one replaces what was held. The main screen shows a banner with Cancel while it waits, and the watch and phone say when it is given.")
                }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .navigationTitle("Held Meal Bolus")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Meal presets: the list, the switch that makes them dose, and the limits for all of them.
struct MealPresetsSettingsView: View {
    @AppStorage(MealPresetConfig.enabledKey) private var enabled: Bool = false
    @AppStorage(MealPresetConfig.smallerKey) private var smaller: Int = MealPresetConfig.smallerDefault
    @AppStorage(MealPresetConfig.biggerKey) private var bigger: Int = MealPresetConfig.biggerDefault
    @AppStorage(MealPresetConfig.ceilingKey) private var ceiling: Int = MealPresetConfig.ceilingDefault
    @AppStorage(MealPlanConfig.suggestEnabledKey) private var stage2: Bool = false
    @AppStorage(MealPlanConfig.autoEnabledKey) private var stage3: Bool = false
    @State private var presets: [MealPreset] = MealPresetStore.shared.presets
    @AppStorage("MealPreset.editsStatus") private var editsStatus: String = "not looked yet"
    @State private var newMealId = ""
    @State private var showNewMeal = false

    private func note(_ text: String) -> some View {
        Text(text).lineLimit(nil).font(.footnote).foregroundColor(.secondary)
    }

    private func presetRow(_ preset: MealPreset) -> some View {
        NavigationLink(destination: MealPageView(mealId: preset.id, onUseOnce: nil)) {
            HStack {
                Image(systemName: preset.starred ? "star.fill" : "star")
                    .foregroundColor(preset.starred ? Color.yellow : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name)
                    Text(summary(preset)).font(.footnote).foregroundColor(.secondary)
                }
            }
        }
    }

    private func summary(_ preset: MealPreset) -> String {
        var text = "\(preset.carbsNow) g now"
        if preset.carbsLater > 0 { text += ", \(preset.carbsLater) g later" }
        return text + " · " + preset.usedText
    }

    /// The same order as the Meal tab's list and the Z-Score meals page: starred first, then by name.
    private var ordered: [MealPreset] {
        presets.sorted { a, b in
            if a.starred != b.starred { return a.starred }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var body: some View {
        Form {
            Group {
                Section {
                    Toggle(isOn: $enabled) { MineLabel("Use presets for dosing") }
                    note(
                        "On: your starred meals appear on the watch (Meal) and on the treatment page. Picking one enters the carbs it counts now and offers the calculator's bolus for them, as a size does; its later carbs are entered as carbs when released, under the release rule in Meal Sizes and Slow Meals. Nothing is entered without your confirmation. Off: presets are not offered anywhere."
                    )
                    if enabled, !stage2 {
                        note("Needs \"Offer carbs and a bolus\" (stage 2) in Meal Sizes and Slow Meals, which is off.")
                    }
                    if enabled, !stage3 {
                        note("Later carbs are recorded only until \"Enter later portions as carbs\" (stage 3) is on in Meal Sizes and Slow Meals.")
                    }
                }
                Section(header: Text("Meals")) {
                    ForEach(ordered) { preset in
                        presetRow(preset)
                    }
                    .onDelete { offsets in
                        let gone = Set(offsets.map { ordered[$0].id })
                        presets.removeAll { gone.contains($0.id) }
                    }
                    Button {
                        // A new meal opens straight on its name and dosing.
                        let meal = MealPreset()
                        MealPresetStore.shared.save(meal)
                        presets = MealPresetStore.shared.presets
                        newMealId = meal.id
                        showNewMeal = true
                    } label: { Label("Add a meal", systemImage: "plus") }
                    note("Up to \(MealPresetConfig.maxStarred) starred meals go to the watch, most used first. Starred meals are listed first, then the rest by name. Swipe a meal to delete it.")
                    note("Changes made on Z-Score arrive here within a few minutes, each checked with your authenticator code before it is accepted. Last look: \(editsStatus).")
                }
                Section(header: Text("For All Presets")) {
                    Stepper(value: $ceiling, in: 0 ... 200, step: 10) { MineLabel("Ceiling on later carbs: \(ceiling) g") }
                    note("No preset can schedule more later carbs than this, whatever its own limit says. Lower is more cautious.")
                    Stepper(value: $smaller, in: 40 ... 95, step: 5) { MineLabel("Smaller portion: \(smaller)%") }
                    Stepper(value: $bigger, in: 105 ... 200, step: 5) { MineLabel("Bigger portion: \(bigger)%") }
                    note("\"Portion today\" on the watch and the phone: Smaller and Bigger scale every carb number of the meal by these.")
                    note(
                        "Each later portion is also held to the per-portion limit (\(MealPlanConfig.current.capPortion) g) in Meal Sizes and Slow Meals. How often a preset has been used is shown beside it; it limits nothing."
                    )
                }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .navigationTitle("Meal Presets")
        .navigationBarTitleDisplayMode(.automatic)
        .onChange(of: presets) { _, new in
            if new != MealPresetStore.shared.presets { MealPresetStore.shared.presets = new }
        }
        .onAppear { presets = MealPresetStore.shared.presets }
        .navigationDestination(isPresented: $showNewMeal) { MealDosingEditView(mealId: newMealId) }
    }
}

/// One preset: the whole dosing profile of a meal on a page.
struct MealPresetEditView: View {
    @Binding var preset: MealPreset
    let ceiling: Int

    private func note(_ text: String) -> some View {
        Text(text).lineLimit(nil).font(.footnote).foregroundColor(.secondary)
    }

    private var times: String {
        guard preset.portions > 0 else { return "No later carbs: everything is counted at the meal." }
        let first = preset.laterStart
        let last = preset.laterStart + (preset.portions - 1) * preset.portionMinutes
        func clock(_ m: Int) -> String { m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min" }
        let split = MealPlanPolicy.split(preset: preset, portion: "usual", MealPlanConfig.current)
        let entered = Int(split.later.reduce(0) { $0 + $1.grams }.rounded())
        var text = "Later carbs from \(clock(first)) to \(clock(last)) after the meal: \(preset.carbsTotal) g in all."
        if entered < preset.carbsLater { text += " With the limits as they are, \(entered) g of the \(preset.carbsLater) g would be entered." }
        return text
    }

    var body: some View {
        Form {
            Group {
                Section {
                    TextField("Name", text: $preset.name)
                    Toggle(isOn: $preset.starred) { MineLabel("Starred") }
                    Picker("Size", selection: Binding(get: { preset.sizeTag }, set: { preset.size = $0 })) {
                        Text("Small").tag("small")
                        Text("Medium").tag("medium")
                        Text("Large").tag("large")
                    }
                    Picker("Speed", selection: Binding(get: { preset.speedTag }, set: { preset.speed = $0 })) {
                        Text("Fast").tag("fast")
                        Text("Normal").tag("normal")
                        Text("Slow").tag("slow")
                    }
                    note("Size and speed are tags: they say what kind of meal this is, for the record and for comparing meals. The dosing is the numbers below, whatever the tags say.")
                    note("Confirmed with carbs: \(preset.usedText).")
                }
                Section(header: Text("At the Meal")) {
                    Stepper(value: $preset.carbsNow, in: 0 ... 150, step: 5) { MineLabel("Counted now: \(preset.carbsNow) g") }
                    note("The carbs entered at the meal. The bolus offered is the calculator's amount for these. More carbs here means more insulin up front.")
                }
                Section(header: Text("Later Carbs")) {
                    Stepper(value: $preset.portions, in: 0 ... 8) { MineLabel("Portions: \(preset.portions)") }
                    if preset.portions > 0 {
                        Stepper(value: $preset.portionGrams, in: 5 ... 30, step: 1) { MineLabel("Each: \(preset.portionGrams) g") }
                        Stepper(value: $preset.laterStart, in: 15 ... 360, step: 15) { MineLabel("First one after \(preset.laterStart) min") }
                        Stepper(value: $preset.portionMinutes, in: 15 ... 90, step: 5) { MineLabel("Then every \(preset.portionMinutes) min") }
                        Stepper(value: $preset.giveUpHours, in: 3 ... 12) { MineLabel("Give up after \(preset.giveUpHours) h") }
                        Stepper(value: $preset.capLater, in: 0 ... max(ceiling, 10), step: 10) { MineLabel("Most later carbs: \(preset.capLater) g") }
                    }
                    note(times)
                    note(
                        "Each later portion is entered as carbs when its time comes and glucose is not falling; Trio then doses for it as for any carbs. A portion held because glucose was falling waits and goes in on the next rise. More or bigger portions, or an earlier start, mean more insulin and sooner."
                    )
                }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .navigationTitle(preset.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// No automatic boluses for a while after rescue carbs.
struct RescueHoldSettingsView: View {
    @AppStorage(RescueHoldConfig.enabledKey) private var enabled: Bool = false
    @AppStorage(RescueHoldConfig.minutesKey) private var minutes: Int = RescueHoldConfig.minutesDefault
    @AppStorage(RescueHoldConfig.endAboveKey) private var endAbove: Int = RescueHoldConfig.endAboveDefault
    @AppStorage(RescueHoldConfig.mealEndsKey) private var mealEnds: Bool = true

    private func note(_ text: String) -> some View {
        Text(text).lineLimit(nil).font(.footnote).foregroundColor(.secondary)
    }

    var body: some View {
        Form {
            Group {
                Section {
                    Toggle(isOn: $enabled) { MineLabel("Hold automatic boluses after rescue carbs") }
                    note(
                        "On: after rescue carbs are logged, on the phone or the watch, Trio gives no automatic boluses (SMBs) for the time below. The climb back from a low is then not treated as a meal. Basal still adjusts as usual, and a bolus you give yourself is never blocked. Each new rescue starts the time again."
                    )
                    note(
                        "Off: nothing changes in dosing, but Trio still records when the hold would have applied, so it can be judged first."
                    )
                }
                Section(header: Text("How Long")) {
                    Stepper(value: $minutes, in: 30 ... 180, step: 15) { MineLabel("For \(minutes) minutes after the rescue") }
                }
                Section(header: Text("Ending It Early")) {
                    Stepper(value: $endAbove, in: 120 ... 300, step: 10) { MineLabel("Not while glucose is \(endAbove) mg/dL or more") }
                    Toggle(isOn: $mealEnds) { MineLabel("A meal logged after the rescue ends it") }
                    note(
                        "At or above the line automatic boluses are allowed again, so a real high is not left alone; back under it within the time, the hold applies again. Carbs logged as a meal after the rescue (or a later portion of a slow meal) end the hold: normal dosing for that meal."
                    )
                }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .navigationTitle("Rescue Hold")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/// Settings for turning an "Ate" label into carbs. Stage 1: record only.
struct MealPlanSettingsView: View {
    /// The settings were one page named for the watch; most of them are about meals wherever
    /// they are entered. `.meals`: sizes, slow meals and later portions. `.watch`: what is only on the watch.
    enum Part { case meals, watch }

    let resolver: Resolver
    var part: Part = .meals

    @AppStorage(MealPlanConfig.suggestEnabledKey) private var suggest: Bool = false
    @AppStorage(MealPlanConfig.autoEnabledKey) private var auto: Bool = false
    @AppStorage(MealPlanConfig.capPortionKey) private var capPortion: Int = MealPlanConfig.capPortionDefault
    @AppStorage(MealPlanConfig.capLaterKey) private var capLater: Int = MealPlanConfig.capLaterDefault
    @AppStorage(MealPlanConfig.rescueCancelsKey) private var rescueCancels: Bool = false
    @AppStorage(MealPlanConfig.portionNoticeKey) private var portionNotice: Bool = true
    @State private var pendingText: String = ""
    @AppStorage(BolusCheckConfig.enabledKey) private var bolusCheck: Bool = false
    @AppStorage(WatchConfirmConfig.modeKey) private var confirmMode: String = WatchConfirmConfig.modeDefault
    @AppStorage(WatchConfirmConfig.holdTenthsKey) private var confirmHold: Int = WatchConfirmConfig.holdTenthsDefault
    @AppStorage(BolusCheckConfig.gapMinutesKey) private var checkGap: Int = BolusCheckConfig.gapMinutesDefault
    @AppStorage(BolusCheckConfig.floorKey) private var checkFloor: Int = BolusCheckConfig.floorDefault
    @AppStorage(MealPlanConfig.heldRiseKey) private var heldRise: Int = MealPlanConfig.heldRiseDefault
    @AppStorage(MealPlanConfig.earlyEnabledKey) private var earlyEnabled: Bool = false
    @AppStorage(MealPlanConfig.earlyAtKey) private var earlyAt: Int = MealPlanConfig.earlyAtDefault
    @AppStorage(MealPlanConfig.earlyRiseKey) private var earlyRise: Int = MealPlanConfig.earlyRiseDefault
    @AppStorage(MealPlanConfig.earlyAfterMealKey) private var earlyAfterMeal: Int = MealPlanConfig.earlyAfterMealDefault
    @AppStorage(MealPlanConfig.earlyGapKey) private var earlyGap: Int = MealPlanConfig.earlyGapDefault
    @AppStorage(MealPlanConfig.enabledKey) private var enabled: Bool = true
    @AppStorage(MealPlanConfig.gramsSmallKey) private var gramsSmall: Int = MealPlanConfig.gramsSmallDefault
    @AppStorage(MealPlanConfig.gramsMediumKey) private var gramsMedium: Int = MealPlanConfig.gramsMediumDefault
    @AppStorage(MealPlanConfig.gramsLargeKey) private var gramsLarge: Int = MealPlanConfig.gramsLargeDefault
    @AppStorage(MealPlanConfig.slowNowPercentKey) private var slowNow: Int = MealPlanConfig.slowNowPercentDefault
    @AppStorage(MealPlanConfig.slowExtraPercentKey) private var slowExtra: Int = MealPlanConfig.slowExtraPercentDefault
    @AppStorage(MealPlanConfig.portionsKey) private var portions: Int = MealPlanConfig.portionsDefault
    @AppStorage(MealPlanConfig.portionMinutesKey) private var portionMinutes: Int = MealPlanConfig.portionMinutesDefault
    @AppStorage(MealPlanConfig.releaseAtKey) private var releaseAt: Int = MealPlanConfig.releaseAtDefault
    @AppStorage(MealPlanConfig.heldReleaseAtKey) private var heldReleaseAt: Int = MealPlanConfig.heldReleaseAtDefault
    @AppStorage(MealPlanConfig.expiryHoursKey) private var expiryHours: Int = MealPlanConfig.expiryHoursDefault

    private func note(_ text: String) -> some View {
        Text(text).lineLimit(nil).font(.footnote).foregroundColor(.secondary)
    }

    private var example: String {
        var v = MealPlanConfig.Values()
        v.gramsSmall = gramsSmall
        v.gramsMedium = gramsMedium
        v.gramsLarge = gramsLarge
        v.slowNowPercent = slowNow
        v.slowExtraPercent = slowExtra
        v.portions = portions
        v.portionMinutes = portionMinutes
        v.capPortion = capPortion
        v.capLater = capLater
        let split = MealPlanPolicy.split(size: "medium", speed: "slow", v)
        guard let first = split.later.first else {
            return "A medium slow meal: \(Int(split.now)) g at once, nothing later."
        }
        let times = split.later.map { "+\($0.minutes)" }.joined(separator: ", ")
        let each = first.grams == first.grams.rounded() ? "\(Int(first.grams))" : String(format: "%.1f", first.grams)
        return "A medium slow meal: \(Int(split.now)) g at once, then \(each) g at \(times) min."
    }

    var body: some View {
        Form {
            if part == .meals {
                Group {
                Section(header: Text("Stage 1: Record")) {
                    Toggle(isOn: $enabled) { MineLabel("Record what an Ate label would count") }
                    note(
                        "With this alone, nothing is entered or dosed: Trio writes down the carbs an Ate label would have counted and when each later portion would have been released or held. Stage 3 needs it on."
                    )
                }
                Section(header: Text("Stage 2: Carbs and a Bolus to Confirm")) {
                    Toggle(isOn: $suggest) { MineLabel("Offer carbs and a bolus on the watch") }
                    note(
                        "Off: an Ate label is a label only. On: after an Ate label, the watch shows the carbs for its size and the bolus this app's calculator recommends for them, the same as typing those carbs into the bolus screen. For a meal eaten 15 to 60 minutes ago the carbs are entered at that time and the bolus covers what is still on board, as the bolus screen does when you set an earlier time. Confirm on the watch to enter the carbs and give that bolus, or choose carbs only, or leave it as a label. Nothing is entered or given without that confirmation."
                    )
                }
                Section(header: Text("Stage 3: Later Portions of Slow Meals")) {
                    Toggle(isOn: $auto) { MineLabel("Enter later portions as carbs") }
                    Stepper(value: $capPortion, in: 5 ... 60, step: 5) { MineLabel("At most per portion: \(capPortion) g") }
                    Stepper(value: $capLater, in: 5 ... 150, step: 5) { MineLabel("At most later per meal: \(capLater) g") }
                    Toggle(isOn: $rescueCancels) { MineLabel("Rescue carbs cancel what is still to come") }
                    Toggle(isOn: $portionNotice) { MineLabel("Tell me when a portion is entered") }
                    note(
                        "Needs stage 2. On: when you confirm a slow meal on the watch, its later portions are entered as real carbs when the release rule below lets them go, with nobody confirming, and the loop doses for them as for any carbs. Each one is announced on the watch (headed MEAL, two light buzzes) and the phone unless you switch that off. Never entered: on a reading older than 10 minutes, with the loop open, while a meal window is active, or within 30 minutes of the portion before. Rescue carbs hold what is left (or cancel it, with the switch above). On the phone: a meal entered on the bolus screen with a size and Slow chosen is split the same way from the carbs you type; the screen shows how much counts now."
                    )
                    note("While portions are still to come, the main screen shows a banner with a Cancel button.")
                    if !pendingText.isEmpty {
                        Text(pendingText)
                        Button("Cancel what is still to come", role: .destructive) {
                            (resolver.resolve(GarminManager.self) as? BaseGarminManager)?
                                .cancelPendingMealPortions(source: "phone")
                            refreshPending()
                        }
                    }
                }
                }
                .listRowBackground(Color.chart)
                Group {
                Section(header: Text("Carbs per Size")) {
                    Stepper(value: $gramsSmall, in: 5 ... 150, step: 5) { MineLabel("Small: \(gramsSmall) g") }
                    Stepper(value: $gramsMedium, in: 5 ... 200, step: 5) { MineLabel("Medium: \(gramsMedium) g") }
                    Stepper(value: $gramsLarge, in: 5 ... 250, step: 5) { MineLabel("Large: \(gramsLarge) g") }
                }
                Section(header: Text("Slow Meals")) {
                    Stepper(value: $slowNow, in: 10 ... 100, step: 5) { MineLabel("Counted at once: \(slowNow)%") }
                    Stepper(value: $slowExtra, in: 0 ... 100, step: 5) { MineLabel("Later portions bigger by: \(slowExtra)%") }
                    note("0% enters the later carbs as counted; 100% doubles them. The caps in stage 3 apply after this.")
                    Stepper(value: $portions, in: 1 ... 6) { MineLabel("Later portions: \(portions)") }
                    Stepper(value: $portionMinutes, in: 15 ... 90, step: 5) { MineLabel("Minutes between portions: \(portionMinutes)") }
                    note(example + " Fast and normal meals count everything at once.")
                }
                Section(header: Text("Releasing a Later Portion")) {
                    Stepper(value: $releaseAt, in: 80 ... 160, step: 5) { MineLabel("When due: glucose at least \(releaseAt)") }
                    Stepper(value: $heldReleaseAt, in: 80 ... 160, step: 5) { MineLabel("After a hold: glucose at least \(heldReleaseAt)") }
                    Stepper(value: $heldRise, in: 1 ... 20) { MineLabel("After a hold: risen at least \(heldRise) in 15 min") }
                    Stepper(value: $expiryHours, in: 2 ... 8) { MineLabel("Give up after \(expiryHours) hours") }
                    note(
                        "A portion is released when it is due, glucose is at least the first number and is not lower than 15 minutes ago. Otherwise it is held, not dropped: it goes once glucose is at least the second number and has risen by the third number over 15 minutes. A hold has no time limit of its own; a portion still held when the give-up time is reached is dropped. Under 70, or after rescue carbs, everything still to come is held the same way."
                    )
                }
                Section(header: Text("Early Release (Aggressive)")) {
                    Toggle(isOn: $earlyEnabled) { MineLabel("Release the next portion early on a fast rise") }
                    note(
                        "AGGRESSIVE. On: when glucose is high and climbing fast after a slow meal, the next waiting portion is entered before its time, so Trio gives insulin for it sooner. It brings insulin forward; it adds none: the portions, their sizes and the caps above stay the same. If the climb then stops short, that insulin is already in, which is the risk. It works on meals with later portions entered as carbs (stage 3); for other slow meals it is recorded only. Never after rescue carbs or under 70."
                    )
                    if earlyEnabled {
                        Stepper(value: $earlyAt, in: 110 ... 220, step: 5) { MineLabel("Glucose at least \(earlyAt)") }
                        note("Lower is more aggressive (acts on smaller rises). Higher is less aggressive.")
                        Stepper(value: $earlyRise, in: 10 ... 60, step: 5) { MineLabel("Risen at least \(earlyRise) in 15 min") }
                        note("Lower is more aggressive (acts on slower climbs). Higher is less aggressive.")
                        Stepper(value: $earlyAfterMeal, in: 5 ... 60, step: 5) { MineLabel("Not in the first \(earlyAfterMeal) min after the meal") }
                        note("Shorter is more aggressive (acts before the meal bolus has started working). Longer is less aggressive.")
                        Stepper(value: $earlyGap, in: 10 ... 60, step: 5) { MineLabel("At least \(earlyGap) min between releases") }
                        note(
                            "Shorter is more aggressive: with \(portions) portions and \(earlyGap) minutes, everything can be in within about \(earlyAfterMeal + (portions - 1) * earlyGap) minutes of the meal. Longer is less aggressive."
                        )
                    }
                }
                }
                .listRowBackground(Color.chart)
            } else {
                Group {
                Section(header: Text("Confirming on the Watch")) {
                    Picker(selection: $confirmMode) {
                        Text("Hold START").tag("hold")
                        Text("Press START twice").tag("tap2")
                        Text("Press START 3 times").tag("tap3")
                    } label: {
                        MineLabel("To confirm")
                    }
                    if confirmMode == "hold" {
                        Stepper(value: $confirmHold, in: 10 ... 50, step: 5) {
                            MineLabel("Hold for \(String(format: "%.1f", Double(confirmHold) / 10)) s")
                        }
                    }
                    note(
                        "How a bolus, carbs, or an override is confirmed on the watch. With presses, the screen ignores START for its first second, so a press meant for the screen before cannot confirm, and the presses must follow each other within about half a second. The watch picks up a change the next time it talks to Trio (open the watch app once)."
                    )
                }
                Section(header: Text("Bolus Check on the Watch")) {
                    Toggle(isOn: $bolusCheck) { MineLabel("Bolus check on the watch") }
                    Stepper(value: $checkGap, in: 0 ... 60, step: 5) { MineLabel("At least \(checkGap) min between boluses") }
                    Stepper(value: $checkFloor, in: 70 ... 150, step: 5) { MineLabel("Not under glucose \(checkFloor)") }
                    note(
                        "On: \"Bolus check\" in the watch menu asks this app's calculator what it recommends with no new carbs, the same as opening the bolus screen and typing nothing. The watch shows glucose, insulin and carbs on board and the amount; confirm on the watch to give it. Refused when the last reading is older than 10 minutes, the loop has not run for 15, glucose is under the number above, or a bolus was given this way too recently."
                    )
                }
                }
                .listRowBackground(Color.chart)
            }
        }
        .trioSettingsBackground()
        .navigationTitle(part == .meals ? "Meal Sizes and Slow Meals" : "Bolus on the Watch")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshPending() }
    }

    private func refreshPending() {
        let p = MealPlanShadow.shared.pending()
        guard p.portions >= 1 else {
            pendingText = ""
            return
        }
        let grams = Int(p.grams.rounded())
        pendingText = p.live > 0
            ? "Still to come: \(p.portions) portions, \(grams) g (\(p.live) will be entered)"
            : "Still to come: \(p.portions) portions, \(grams) g (record only)"
    }
}

/// The meal judge's settings: whether it suggests, what a proposal may do, what it may cost, and
/// what counts as an unusual meal. Sent to the server when the page is left; enforced there.
struct StrategySuggestionsSettingsView: View {
    @AppStorage("Judge.enabled") private var enabled = true
    @AppStorage("Judge.useAI") private var useAI = true
    @AppStorage("Judge.mealsNeeded") private var mealsNeeded = 2
    @AppStorage("Judge.monthlyLimitUSD") private var monthlyLimit = 20
    @AppStorage("Judge.capPercent") private var capPercent = 50
    @AppStorage("Judge.maxLater") private var maxLater = 8
    @AppStorage("Judge.startedLow") private var startedLow = 80
    @AppStorage("Judge.startedHigh") private var startedHigh = 160
    @AppStorage("Judge.iobBeforeTenths") private var iobTenths = 10
    @AppStorage("Judge.rescueBeforeMin") private var rescueBefore = 90
    @AppStorage("Judge.workoutBeforeH") private var workoutBefore = 3
    @AppStorage("Judge.dosedLateMin") private var dosedLate = 30
    @AppStorage("Judge.otherMealH") private var otherMeal = 3
    @AppStorage("Judge.sensorGapMin") private var sensorGap = 30
    @AppStorage("Judge.earlyMinutes") private var earlyMinutes = 90
    @AppStorage("Judge.confirm") private var confirm = true
    @AppStorage("Judge.batch") private var batch = true

    var body: some View {
        Form {
            Section(
                footer: Text(
                    "A day after a saved meal you have eaten before, its results are judged and a new strategy may be proposed. You see it only when you pick that meal again, and nothing changes unless you accept it."
                )
            ) {
                Toggle("Suggest strategies", isOn: $enabled)
                NavigationLink("Proposals and results") { JudgeResultsView() }
                if enabled {
                    Toggle("Use the AI judge", isOn: $useAI)
                    Stepper("Meals needed before judging: \(mealsNeeded)", value: $mealsNeeded, in: 2 ... 6)
                }
            }
            if enabled {
                Section(
                    header: Text("Early and late"),
                    footer: Text(
                        "A meal is judged in two phases. Early, up to this many minutes after eating, is decided by the carbs counted up front and whether the bolus is held. Late, from then to 8 hours, is decided by the later carb entries. A change here applies from the next time each meal is judged, a day after you next eat it; proposals already made keep the split they were judged with."
                    )
                ) {
                    Stepper("Early phase: the first \(earlyMinutes) min", value: $earlyMinutes, in: 45 ... 180, step: 15)
                }
                Section(header: Text("Limits on a proposal"), footer: Text("Checked on the server: a proposal over these is never shown.")) {
                    Stepper("Most total carbs: highest for that meal +\(capPercent)%", value: $capPercent, in: 0 ... 150, step: 10)
                    Stepper("Most later entries: \(maxLater)", value: $maxLater, in: 0 ... 8)
                }
                if useAI {
                    Section(
                        header: Text("Cost"),
                        footer: Text(
                            "When the month reaches the limit, the fixed rules take over until the next month. Checking twice asks for a second, separate answer and shows a proposal only if both point the same way; it doubles the cost of a proposal, not of a \"no change\". Half-price answers are collected on a later hourly check, so a proposal takes two or three hours longer. About $0.18 for no change and $0.35 for a proposal with both on."
                        )
                    ) {
                        Toggle("Check each proposal twice", isOn: $confirm)
                        Toggle("Half-price answers (slower)", isOn: $batch)
                        Stepper("Monthly limit: $\(monthlyLimit)", value: $monthlyLimit, in: 0 ... 100, step: 5)
                        HStack {
                            Text("Spent this month")
                            Spacer()
                            Text(JudgeStore.shared.spendText.isEmpty ? "nothing yet" : JudgeStore.shared.spendText)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section(
                    header: Text("What counts as an unusual meal"),
                    footer: Text(
                        "The fixed rules leave unusual meals out. The AI sees every meal with these marks on it and decides how much weight each deserves."
                    )
                ) {
                    Stepper("Started low: under \(startedLow)", value: $startedLow, in: 60 ... 110, step: 5)
                    Stepper("Started high: over \(startedHigh)", value: $startedHigh, in: 120 ... 250, step: 10)
                    Stepper(
                        "Insulin already on board: over \(String(format: "%.1f", Double(iobTenths) / 10)) U",
                        value: $iobTenths, in: 0 ... 50, step: 5
                    )
                    Stepper("After a rescue: within \(rescueBefore) min", value: $rescueBefore, in: 15 ... 240, step: 15)
                    Stepper("After a workout: within \(workoutBefore) h", value: $workoutBefore, in: 1 ... 12)
                    Stepper("Dosed late: bolus over \(dosedLate) min after eating", value: $dosedLate, in: 10 ... 120, step: 5)
                    Stepper("Another meal within \(otherMeal) h after", value: $otherMeal, in: 1 ... 6)
                    Stepper("Sensor gap: over \(sensorGap) min missing", value: $sensorGap, in: 10 ... 120, step: 5)
                }
            }
        }
        .navigationTitle("Strategy Suggestions")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { JudgeConfig.send() }
    }
}

// MARK: - Proposals and results (2026-12-10)

/// How one strategy of a meal has gone, from the results Trio keeps for each use.
struct JudgeSide {
    let letter: String
    let uses: [MealUse]

    var scored: [MealUse] { uses.filter(\.scored) }
    var meals: Int { scored.count }
    var lows: Int { scored.filter { ($0.lowest ?? 100) < 70 }.count }
    var lowest: Int? { scored.compactMap(\.lowest).min().map { Int($0) } }
    var averagePeak: Int? { meals == 0 ? nil : Int((scored.compactMap(\.peak).reduce(0, +) / Double(meals)).rounded()) }
    var averageAbove: Int? { meals == 0 ? nil : scored.compactMap(\.minutesAbove180).reduce(0, +) / meals }
}

/// The verdict on an accepted proposal. Fixed rules, not the AI: the scorecard is kept
/// independent of what it scores.
enum JudgeVerdict {
    case tooEarly, better, noBetter

    static func of(before: JudgeSide, after: JudgeSide) -> JudgeVerdict {
        guard after.meals >= 2 else { return .tooEarly }
        let was = before.meals == 0 ? 1.0 : Double(before.lows) / Double(before.meals)
        let now = Double(after.lows) / Double(after.meals)
        let aboveOK = (after.averageAbove ?? 0) <= (before.averageAbove ?? 0) + 15
        let fewerLows = now < was || (was == 0 && now == 0 && (after.averageAbove ?? 0) < (before.averageAbove ?? 0))
        return fewerLows && aboveOK ? .better : .noBetter
    }

    var text: String {
        switch self {
        case .tooEarly: return "Too early"
        case .better: return "Better"
        case .noBetter: return "No better"
        }
    }

    var color: Color {
        switch self {
        case .tooEarly: return Color.secondary
        case .better: return Color.green
        case .noBetter: return Color.red
        }
    }
}

/// Settings > Strategy Suggestions > Proposals and results: every proposal, what was done with
/// it, and how the meal has gone since against how it went before.
struct JudgeResultsView: View {
    @State private var filter = 0
    @State private var records: [JudgeRecord] = []
    @State private var waiting: [JudgeProposal] = []
    /// The waiting proposal opened from this page, to be decided here.
    @State private var opened: JudgeProposal?
    @State private var kept: [String] = []

    private func meal(_ name: String) -> MealPreset? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return MealPresetStore.shared.all.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
    }

    private func sides(_ record: JudgeRecord) -> (before: JudgeSide, after: JudgeSide)? {
        guard let to = record.to, let found = meal(record.meal) else { return nil }
        return (JudgeSide(letter: record.from, uses: found.usesOf(record.from)), JudgeSide(letter: to, uses: found.usesOf(to)))
    }

    /// The newest record for each meal.
    private var latest: [JudgeRecord] {
        var seen = Set<String>()
        return records.reversed().filter { seen.insert($0.meal.lowercased()).inserted }
    }

    private var accepted: [JudgeRecord] { latest.filter(\.accepted) }

    private var lowsLine: String {
        var before = (0, 0), after = (0, 0)
        for record in accepted {
            guard let pair = sides(record) else { continue }
            before = (before.0 + pair.before.lows, before.1 + pair.before.meals)
            after = (after.0 + pair.after.lows, after.1 + pair.after.meals)
        }
        return "\(before.0) of \(before.1) \u{2192} \(after.0) of \(after.1)"
    }

    private func reload() {
        records = JudgeStore.shared.history
        waiting = JudgeStore.shared.waiting
        let handled = Set(records.map { $0.meal.lowercased() })
        let pending = Set(waiting.map { $0.meal.lowercased() })
        kept = JudgeStore.shared.judgedMeals.filter { !handled.contains($0) && !pending.contains($0) }.sorted()
    }

    private func tile(_ value: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.title2.weight(.bold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        List {
            Section {
                HStack {
                    tile(records.count + waiting.count, "proposed")
                    tile(records.filter(\.accepted).count, "accepted")
                    tile(waiting.count, "waiting")
                    tile(records.filter { $0.choice == "notNow" }.count, "not now")
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lows on accepted strategies")
                        Text("meals that went under 70, before and after").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(lowsLine).fontWeight(.semibold)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review")
                        Text("after 10 accepted proposals").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(accepted.count) of 10").foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("", selection: $filter) {
                    Text("All").tag(0)
                    Text("Waiting").tag(1)
                    Text("Accepted").tag(2)
                    Text("Not now").tag(3)
                }
                .pickerStyle(.segmented)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            Section {
                if filter == 0 || filter == 1 {
                    ForEach(waiting, id: \.meal) { proposal in
                        Button { opened = proposal } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(proposal.meal).foregroundStyle(Color.primary)
                                    Text(proposal.headline).font(.caption).foregroundStyle(.secondary)
                                    Text("Tap to see why and decide").font(.caption.weight(.semibold)).foregroundStyle(Color.purple)
                                }
                                Spacer()
                                Text("\u{2726} waiting").font(.caption.weight(.semibold)).foregroundStyle(Color.purple)
                            }
                        }
                    }
                }
                ForEach(latest.filter { filter == 0 || (filter == 2 && $0.accepted) || (filter == 3 && !$0.accepted) }) { record in
                    if record.accepted, let pair = sides(record) {
                        let verdict = JudgeVerdict.of(before: pair.before, after: pair.after)
                        NavigationLink {
                            JudgeMealResultView(record: record)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.meal)
                                    Text(
                                        "\(record.from) \u{2192} \(record.to ?? "?") \u{00B7} lows \(pair.before.lows) of \(pair.before.meals) \u{2192} \(pair.after.lows) of \(pair.after.meals)"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(verdict.text).font(.caption.weight(.semibold)).foregroundStyle(verdict.color)
                            }
                        }
                    } else {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.meal)
                                Text("you chose not now \u{00B7} " + record.date.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("Not now").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if filter == 0 {
                    ForEach(kept, id: \.self) { name in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(meal(name)?.name ?? name)
                                Text("judged: nothing to change").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("Keep").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if records.isEmpty, waiting.isEmpty, kept.isEmpty {
                    Text("Nothing has been judged yet. A saved meal is judged a day after you eat it for the second time.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Proposals and Results")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .sheet(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            if let proposal = opened {
                JudgeWhyView(
                    proposal: proposal,
                    onDefault: { JudgeStore.shared.accept(proposal, makeDefault: true); reload() },
                    onOnce: { JudgeStore.shared.accept(proposal, makeDefault: false); reload() },
                    onNotNow: { JudgeStore.shared.handle(proposal, action: "notNow"); reload() },
                    onceLabel: "Add it, but keep my current default"
                )
            }
        }
    }
}

/// One accepted proposal: the strategy it replaced against the one it became, on the same
/// measures, with the glucose of each meal on one chart.
struct JudgeMealResultView: View {
    let record: JudgeRecord

    @Environment(\.dismiss) private var dismiss
    @State private var meal: MealPreset?
    @State private var points: [Point] = []
    @State private var wentBack = false

    struct Point: Identifiable {
        let id: String
        let series: String
        let after: Bool
        let minute: Double
        let glucose: Double
    }

    private var before: JudgeSide { JudgeSide(letter: record.from, uses: meal?.usesOf(record.from) ?? []) }
    private var after: JudgeSide { JudgeSide(letter: record.to ?? "", uses: meal?.usesOf(record.to ?? "") ?? []) }

    private func load() async {
        let key = record.meal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let found = MealPresetStore.shared.all.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
        meal = found
        guard let found, let to = record.to else { return }
        let uses = found.usesOf(record.from).map { ($0, false) } + found.usesOf(to).map { ($0, true) }
        guard let earliest = uses.map({ $0.0.date }).min() else { return }
        let readings = await MealGlucose.load(since: earliest)
        var made: [Point] = []
        for (use, isAfter) in uses {
            for reading in readings where reading.date >= use.date && reading.date <= use.date.addingTimeInterval(4 * 3600) {
                let minute = reading.date.timeIntervalSince(use.date) / 60
                made.append(Point(
                    id: use.id + "-" + String(Int(minute)), series: use.id, after: isAfter, minute: minute, glucose: reading.value
                ))
            }
        }
        points = made
    }

    private func row(_ label: String, _ was: String, _ now: String, good: Bool? = nil) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(was).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
            Text(now)
                .fontWeight(.semibold)
                .foregroundStyle(good == nil ? Color.primary : (good == true ? Color.green : Color.red))
                .frame(width: 70, alignment: .trailing)
        }
        .font(.subheadline)
    }

    private func headline(_ verdict: JudgeVerdict) -> String {
        let name = record.to ?? "the new strategy"
        switch verdict {
        case .tooEarly:
            return "Too early: \(after.meals) finished " + (after.meals == 1 ? "meal" : "meals") + " on \(name) so far."
        case .better:
            return "Better so far: \(after.lows) " + (after.lows == 1 ? "low" : "lows") + " in \(after.meals) meals on \(name)."
        case .noBetter:
            return "No better on \(name) so far."
        }
    }

    private func text(_ value: Int?, _ unit: String = "") -> String { value.map { "\($0)" + unit } ?? "\u{2013}" }

    var body: some View {
        let verdict = JudgeVerdict.of(before: before, after: after)
        List {
            Section {
                Text(headline(verdict))
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(verdict.color.opacity(verdict == .tooEarly ? 0.12 : 0.2))

            Section {
                row("", record.from + " (before)", (record.to ?? "") + " (now)")
                row("Meals", "\(before.meals)", "\(after.meals)")
                row("Went under 70", "\(before.lows)", "\(after.lows)", good: after.meals == 0 ? nil : after.lows <= before.lows)
                row("Lowest", text(before.lowest), text(after.lowest))
                row("Average peak", text(before.averagePeak), text(after.averagePeak))
                row("Min above 180", text(before.averageAbove), text(after.averageAbove))
            }

            if !points.isEmpty {
                Section(footer: Text("Dashed grey: meals on \(record.from). Purple: meals on \(record.to ?? "the new strategy").")) {
                    Chart {
                        RectangleMark(yStart: .value("Low", 70), yEnd: .value("High", 180))
                            .foregroundStyle(Color.green.opacity(0.10))
                        ForEach(points) { point in
                            LineMark(
                                x: .value("Minutes", point.minute),
                                y: .value("Glucose", point.glucose),
                                series: .value("Meal", point.series)
                            )
                            .foregroundStyle(point.after ? Color.purple : Color.gray)
                            .lineStyle(StrokeStyle(lineWidth: point.after ? 2.6 : 1.6, dash: point.after ? [] : [4, 4]))
                        }
                    }
                    .chartXScale(domain: 0 ... 240)
                    .chartXAxis {
                        AxisMarks(values: [0.0, 60.0, 120.0, 180.0, 240.0]) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let minutes = value.as(Double.self) { Text(minutes == 0 ? "meal" : "+\(Int(minutes / 60)) h") }
                            }
                        }
                    }
                    .frame(height: 190)
                }
            }

            Section(header: Text("What happened")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(record.to ?? "A strategy") proposed" + (record.source == "ai" ? " by the judge" : " by the fixed rules"))
                        Text(record.words).font(.caption).foregroundStyle(.secondary)
                        Text(record.headline).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Date(timeIntervalSince1970: record.at / 1000).formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(record.choice == "default" ? "You made it the default" : "You used it once")
                    Spacer()
                    Text(record.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                }
            }

            if let meal, meal.currentLetter != record.from, meal.strategy(record.from)?.deleted == false {
                Section(footer: Text(wentBack ? "\(record.from) is the default again." : "Nothing is switched for you. This makes \(record.from) what Trio fills in for this meal.")) {
                    Button("Go back to \(record.from)") {
                        var changed = meal
                        changed.makeDefaultStrategy(record.from)
                        MealPresetStore.shared.save(changed)
                        FoodLog.changed("strategy", meal: changed, strategy: record.from, changes: ["default back to \(record.from)"])
                        self.meal = changed
                        wentBack = true
                    }
                    .disabled(wentBack)
                }
            }
        }
        .navigationTitle(record.meal)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }
}
