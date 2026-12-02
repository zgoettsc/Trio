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
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Lows"),
                content: {
                    NavigationLink(destination: RescuePresetsConfigView()) {
                        SettingsMenuRow(title: "Rescue Carb Presets", detail: "The amounts offered on the phone and watch", mark: .mine)
                    }
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Your Additions"),
                content: {
                    NavigationLink(destination: MealPlanSettingsView()) {
                        SettingsMenuRow(title: "Meal Labels to Carbs", detail: "Record only: nothing is entered or dosed", mark: .mine)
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
        .navigationTitle("Meals and Rescue")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/// Settings for turning an "Ate" label into carbs. Stage 1: record only.
struct MealPlanSettingsView: View {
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
                Section(header: Text("Stage 1: Record Only")) {
                    Toggle(isOn: $enabled) { MineLabel("Record what an Ate label would count") }
                    note(
                        "Nothing here enters carbs, suggests a bolus or doses. When you log an Ate label, Trio writes down the carbs it would have counted and when each later portion would have been released or held, so the rules can be checked against what your glucose did."
                    )
                }
                Section(header: Text("Carbs per Size")) {
                    Stepper(value: $gramsSmall, in: 5 ... 150, step: 5) { MineLabel("Small: \(gramsSmall) g") }
                    Stepper(value: $gramsMedium, in: 5 ... 200, step: 5) { MineLabel("Medium: \(gramsMedium) g") }
                    Stepper(value: $gramsLarge, in: 5 ... 250, step: 5) { MineLabel("Large: \(gramsLarge) g") }
                }
                Section(header: Text("Slow Meals")) {
                    Stepper(value: $slowNow, in: 10 ... 100, step: 5) { MineLabel("Counted at once: \(slowNow)%") }
                    Stepper(value: $slowExtra, in: 0 ... 100, step: 5) { MineLabel("Extra carbs, added later: \(slowExtra)%") }
                    Stepper(value: $portions, in: 1 ... 6) { MineLabel("Later portions: \(portions)") }
                    Stepper(value: $portionMinutes, in: 15 ... 90, step: 5) { MineLabel("Minutes between portions: \(portionMinutes)") }
                    note(example + " Fast and normal meals count everything at once.")
                }
                Section(header: Text("Releasing a Later Portion")) {
                    Stepper(value: $releaseAt, in: 80 ... 160, step: 5) { MineLabel("When due: glucose at least \(releaseAt)") }
                    Stepper(value: $heldReleaseAt, in: 80 ... 160, step: 5) { MineLabel("After a hold: glucose at least \(heldReleaseAt)") }
                    Stepper(value: $expiryHours, in: 2 ... 8) { MineLabel("Give up after \(expiryHours) hours") }
                    note(
                        "A portion is released when it is due, glucose is at least the first number and is not lower than 15 minutes ago. Otherwise it is held, not dropped: it goes once glucose is at least the second number and has risen 5 or more over 15 minutes. Under 70, or after rescue carbs, everything still to come is held the same way."
                    )
                }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .navigationTitle("Meal Labels to Carbs")
        .navigationBarTitleDisplayMode(.inline)
    }
}
