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
    @State private var showShareSheet = false

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Your Dashboard"),
                content: {
                    SettingsMenuRow(title: "Z-Score Upload", detail: "What Trio sends, and its status", mark: .mine)
                        .navigationLink(to: .zscoreUpload, from: self)
                    SettingsMenuRow(title: "Garmin Data Feed", detail: "Connection status and latest readings", mark: .mine)
                        .navigationLink(to: .garminFirestoreStatus, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Services"),
                content: {
                    Text("Nightscout").navigationLink(to: .nighscoutConfig, from: self)
                    if HKHealthStore.isHealthDataAvailable() {
                        Text("Apple Health").navigationLink(to: .healthkit, from: self)
                    }
                    Text("Tidepool").navigationLink(to: .tidepoolConfig, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Analysis"),
                content: {
                    SettingsMenuRow(title: "AI Analysis", detail: "Reports, Ask Claude, API key", mark: .mine)
                        .navigationLink(to: .aiInsightsConfig, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Who Else Can Act"),
                content: {
                    Text("Remote Control").navigationLink(to: .remoteControlConfig, from: self)
                    Text("Shortcuts").navigationLink(to: .shortcutsConfig, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Backup and Diagnostics"),
                content: {
                    Text("Export Settings").navigationLink(to: .settingsExport, from: self)
                    Button {
                        showShareSheet.toggle()
                    } label: {
                        HStack {
                            Text("Share Logs")
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.secondary)
                                .font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("App Diagnostics").navigationLink(to: .appDiagnostics, from: self)
                }
            )
            .listRowBackground(Color.chart)
        }
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(activityItems: state.logItems())
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Data and Sharing")
        .navigationBarTitleDisplayMode(.automatic)
    }
}
