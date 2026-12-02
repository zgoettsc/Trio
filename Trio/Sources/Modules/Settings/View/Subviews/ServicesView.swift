//
//  FeatureSettingsView.swift
//  Trio
//
//  Created by Deniz Cengiz on 26.07.24.
//
import Foundation
import HealthKit
import SwiftUI
import Swinject

struct ServicesView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Your Data"),
                content: {
                    SettingsMenuRow(title: "Z-Score Upload", detail: "What Trio sends to your dashboard, and its status")
                        .navigationLink(to: .zscoreUpload, from: self)
                    SettingsMenuRow(title: "Garmin Data Feed", detail: "Connection status and the latest readings")
                        .navigationLink(to: .garminFirestoreStatus, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Connected Services"),
                content: {
                    Text("Nightscout").navigationLink(to: .nighscoutConfig, from: self)
                    Text("Tidepool").navigationLink(to: .tidepoolConfig, from: self)
                    if HKHealthStore.isHealthDataAvailable() {
                        Text("Apple Health").navigationLink(to: .healthkit, from: self)
                    }
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Analysis and Diagnostics"),
                content: {
                    Text("AI Analysis").navigationLink(to: .aiInsightsConfig, from: self)
                    Text("App Diagnostics").navigationLink(to: .appDiagnostics, from: self)
                }
            )
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Data and Services")
        .navigationBarTitleDisplayMode(.automatic)
    }
}
