//
//  FeatureSettingsView.swift
//  Trio
//
//  Created by Deniz Cengiz on 26.07.24.
//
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
                    NavigationLink(destination: RescueHoldSettingsView()) {
                        SettingsMenuRow(title: "Rescue Hold", detail: "No automatic boluses for a while after rescue carbs", mark: .mine)
                    }
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Your Additions"),
                content: {
                    NavigationLink(destination: MealPlanSettingsView(resolver: resolver)) {
                        SettingsMenuRow(title: "Meals and Bolus on the Watch", detail: "Ate label to carbs and a bolus, later portions, bolus check", mark: .mine)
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
    let resolver: Resolver

    @AppStorage(MealPlanConfig.suggestEnabledKey) private var suggest: Bool = false
    @AppStorage(MealPlanConfig.autoEnabledKey) private var auto: Bool = false
    @AppStorage(MealPlanConfig.capPortionKey) private var capPortion: Int = MealPlanConfig.capPortionDefault
    @AppStorage(MealPlanConfig.capLaterKey) private var capLater: Int = MealPlanConfig.capLaterDefault
    @AppStorage(MealPlanConfig.rescueCancelsKey) private var rescueCancels: Bool = false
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
                    note(
                        "Needs stage 2. On: when you confirm a slow meal on the watch, its later portions are entered as real carbs when the release rule below lets them go, with nobody confirming, and the loop doses for them as for any carbs. Each one is announced on the watch and phone. Never entered: on a reading older than 10 minutes, with the loop open, while a meal window is active, or within 30 minutes of the portion before. Rescue carbs hold what is left (or cancel it, with the switch above). On the phone: a meal entered on the bolus screen with a size and Slow chosen is split the same way from the carbs you type; the screen shows how much counts now."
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
        }
        .trioSettingsBackground()
        .navigationTitle("Meals and Bolus on the Watch")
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
