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
