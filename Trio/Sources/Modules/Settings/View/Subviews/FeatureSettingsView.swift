//
//  FeatureSettingsView.swift
//  Trio
//
//  Created by Deniz Cengiz on 26.07.24.
//
import Foundation
import SwiftUI
import Swinject

struct FeatureSettingsView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel
    @State private var showShareSheet = false

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Trio Personalization"),
                content: {
                    Text("User Interface").navigationLink(to: .userInterfaceSettings, from: self)
                    Text("App Icons").navigationLink(to: .iconConfig, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Control From Outside the App"),
                content: {
                    Text("Shortcuts").navigationLink(to: .shortcutsConfig, from: self)
                    Text("Remote Control").navigationLink(to: .remoteControlConfig, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Support & Community"),
                content: {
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

                    Button {
                        if let url = URL(string: "https://github.com/nightscout/Trio/issues/new/choose") {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            Text("Submit Ticket on GitHub")
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.secondary)
                                .font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        if let url = URL(string: "https://discord.triodocs.org") {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            Text("Trio Discord")
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.secondary)
                                .font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        if let url = URL(string: "https://facebook.triodocs.org") {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            Text("Trio Facebook")
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.secondary)
                                .font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            ).listRowBackground(Color.chart)

            Section(
                header: Text("Trio Backup"),
                content: {
                    Text(String(
                        localized: "Export Settings",
                        comment: "Export Settings menu item in Trio Settings Root View"
                    ))
                        .navigationLink(to: .settingsExport, from: self)
                }
            ).listRowBackground(Color.chart)
        }
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(activityItems: state.logItems())
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("App")
        .navigationBarTitleDisplayMode(.automatic)
    }
}
