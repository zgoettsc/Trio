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

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("In the App"),
                content: {
                    Text("Home Screen and Charts").navigationLink(to: .userInterfaceSettings, from: self)
                    Text("App Icon").navigationLink(to: .iconConfig, from: self)
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Outside the App"),
                content: {
                    if #available(iOS 16.2, *) {
                        Text("Live Activity").navigationLink(to: .liveActivitySettings, from: self)
                    }
                    Text("Calendar Events").navigationLink(to: .calendarEventSettings, from: self)
                }
            )
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Display")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/// Documentation and community links.
struct AboutHelpView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("This Build"),
                content: {
                    LabeledContent(
                        "Version",
                        value: "\(Bundle.main.appDevVersion ?? "unknown") (\(Bundle.main.buildVersionNumber ?? "unknown"))"
                    )
                    LabeledContent("Branch", value: BuildDetails.shared.trioBranch)
                    LabeledContent("Commit", value: BuildDetails.shared.trioCommitSHA)
                    if let built = BuildDetails.shared.buildDateString {
                        LabeledContent("Built", value: built)
                    }
                    if let expires = BuildDetails.shared.calculateExpirationDate() {
                        LabeledContent(
                            BuildDetails.shared.expirationHeaderString,
                            value: DateFormatter.localizedString(from: expires, dateStyle: .medium, timeStyle: .none)
                        )
                    }
                }
            )
            .listRowBackground(Color.chart)

            Section(
                header: Text("Help and Community"),
                content: {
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
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("About and Help")
        .navigationBarTitleDisplayMode(.automatic)
    }
}
