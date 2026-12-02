//
//  FeatureSettingsView.swift
//  Trio
//
//  Created by Deniz Cengiz on 26.07.24.
//
import Foundation
import SwiftUI
import Swinject

struct TherapySettingsView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Profiles"),
                content: {
                    SettingsMenuRow(title: "Therapy Profiles", detail: "Weekday and weekend, automatic switch", mark: .mine)
                        .navigationLink(to: .therapyProfileList, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("In the Active Profile"),
                content: {
                    Text("Glucose Targets").navigationLink(to: .targetsEditor, from: self)
                    Text("Basal Rates").navigationLink(to: .basalProfileEditor, from: self)
                    Text("Carb Ratios").navigationLink(to: .crEditor, from: self)
                    Text("Insulin Sensitivities").navigationLink(to: .isfEditor, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Limits and Units"),
                content: {
                    NavigationLink(destination: UnitsLimitsSettings.RootView(resolver: resolver, showUnits: false)) {
                        SettingsMenuRow(title: "Safety Limits", detail: "Max IOB, bolus, basal, COB, safety threshold")
                    }
                    NavigationLink(destination: UnitsLimitsSettings.RootView(resolver: resolver, showLimits: false)) {
                        SettingsMenuRow(title: "Glucose Units", detail: "mg/dL or mmol/L")
                    }
                }
            )
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Insulin and Targets")
        .navigationBarTitleDisplayMode(.automatic)
    }
}
