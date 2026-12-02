//
//  FeatureSettingsView.swift
//  Trio
//
//  Created by Deniz Cengiz on 26.07.24.
//
import Foundation
import SwiftUI
import Swinject

struct DevicesView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel
    /// The watch pages are opened from here directly, so their model is kept here.
    @StateObject private var watchState = WatchConfig.StateModel()

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Setup & Configuraton"),
                content: {
                    Text("Insulin Pump").navigationLink(to: .pumpConfig, from: self)
                    Text("Continuous Glucose Monitor").navigationLink(to: .cgm, from: self)
                    NavigationLink(destination: WatchConfigGarminView(state: watchState)) {
                        SettingsMenuRow(title: "Garmin Watch", mark: .some)
                    }
                    NavigationLink("Apple Watch", destination: WatchConfigAppleWatchView(resolver: resolver, state: watchState))
                }
            )
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .onAppear {
            if watchState.isInitial {
                watchState.resolver = resolver
                watchState.isInitial = false
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.automatic)
    }
}
