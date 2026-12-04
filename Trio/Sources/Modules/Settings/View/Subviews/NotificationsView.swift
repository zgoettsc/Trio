//
//  FeatureSettingsView.swift
//  Trio
//
//  Created by Deniz Cengiz on 26.07.24.
//
import Foundation
import LoopKitUI
import SwiftUI
import Swinject

struct NotificationsView: BaseView {
    let resolver: Resolver

    @ObservedObject var state: Settings.StateModel
    @State var notificationsDisabled = false
    @State var showAlert = false
    @State private var shouldDisplayHint: Bool = false
    @State var hintDetent = PresentationDetent.large
    @State var selectedVerboseHint: AnyView? = AnyView(
        VStack(alignment: .leading, spacing: 10) {
            Text("Notifications give you important Trio information without requiring you to open the app.")
            Text(
                "Keep these turned ON in your phone’s settings to ensure you receive Trio Notifications, Critical Alerts, and Time Sensitive Notifications."
            )
        }
    )
    @State var hintLabel: String? = String(localized: "Manage iOS Preferences")

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    // What is set now, shown under each row. Same keys and defaults as the pages themselves.
    @AppStorage(LowAlertConfig.levelsEnabledKey) private var lowLevelsEnabled: Bool = true
    @AppStorage(LowAlertConfig.stepKey) private var lowStep: Int = 10
    @AppStorage(LowAlertConfig.holdMinutesKey) private var lowHoldMinutes: Int = 20
    @AppStorage(HighAlertConfig.stepEnabledKey) private var highStepEnabled: Bool = true
    @AppStorage(HighAlertConfig.stepSizeKey) private var highStepSize: Int = 50
    @AppStorage(HighAlertConfig.timeEnabledKey) private var highTimeEnabled: Bool = true
    @AppStorage(HighAlertConfig.repeatHoursKey) private var highRepeatHours: Int = 2
    @AppStorage(NightConfig.enabledKey) private var nightEnabled: Bool = true
    @AppStorage(NightConfig.startHourKey) private var nightStartHour: Int = 21
    @AppStorage(NightConfig.endHourKey) private var nightEndHour: Int = 7
    @AppStorage(AlertDeliveryConfig.watchFirstKey) private var watchFirst: Bool = true
    @AppStorage(AlertSounds.enabledKey) private var alertSoundsEnabled: Bool = true
    @AppStorage(RiseCheckConfig.enabledKey) private var riseCheckEnabled: Bool = true
    @AppStorage(OverrideReminderConfig.enabledKey) private var overrideReminderEnabled: Bool = true
    @AppStorage(UnexplainedHighConfig.enabledKey) private var unexplainedHighEnabled: Bool = false

    private var lowsDetail: String {
        lowLevelsEnabled ? "Three levels, \(lowStep) mg/dL apart · hold-off \(lowHoldMinutes) min" : "One level · hold-off \(lowHoldMinutes) min"
    }

    private var highsDetail: String {
        var parts: [String] = []
        if highStepEnabled { parts.append("again every \(highStepSize) mg/dL") }
        if highTimeEnabled { parts.append("again after \(highRepeatHours) h") }
        if unexplainedHighEnabled { parts.append("long-high question") }
        return parts.isEmpty ? "Once per high" : parts.joined(separator: " · ")
    }

    private var checkInsDetail: String {
        var parts: [String] = []
        if riseCheckEnabled { parts.append("Did you eat?") }
        if overrideReminderEnabled { parts.append("override still on") }
        return parts.isEmpty ? "All off" : parts.joined(separator: " · ")
    }

    private var nightDetail: String {
        nightEnabled ? "\(MedStore.hourText(nightStartHour)) to \(MedStore.hourText(nightEndHour)) · critical alerts only" : "Off"
    }

    private var deliveryDetail: String {
        var parts: [String] = []
        if watchFirst { parts.append("Watch first") }
        if alertSoundsEnabled { parts.append("own sounds") }
        return parts.isEmpty ? "Phone notifications" : parts.joined(separator: " · ")
    }

    var body: some View {
        List {
            Section(
                header: Text("Glucose"),
                content: {
                    SettingsMenuRow(title: "Low Glucose", detail: lowsDetail, mark: .some)
                        .navigationLink(to: .alertsPage(.lows), from: self)
                    SettingsMenuRow(title: "High Glucose", detail: highsDetail, mark: .some)
                        .navigationLink(to: .alertsPage(.highs), from: self)
                }
            ).listRowBackground(Color.chart)

            Section(
                header: Text("Questions and Nights"),
                content: {
                    SettingsMenuRow(title: "Check-ins", detail: checkInsDetail, mark: .mine)
                        .navigationLink(to: .alertsPage(.checkIns), from: self)
                    SettingsMenuRow(title: "Quiet Hours", detail: nightDetail, mark: .mine)
                        .navigationLink(to: .alertsPage(.night), from: self)
                }
            ).listRowBackground(Color.chart)

            Section(
                header: Text("Devices and Delivery"),
                content: {
                    SettingsMenuRow(title: "Pod, Pump and Sensor", detail: "Pod before bed, device notices", mark: .some)
                        .navigationLink(to: .alertsPage(.devices), from: self)
                    SettingsMenuRow(title: "How Alerts Reach You", detail: deliveryDetail, mark: .some)
                        .navigationLink(to: .alertsPage(.delivery), from: self)
                }
            ).listRowBackground(Color.chart)

            Section {
                NavigationLink(destination: AlertHistoryView(background: appState.trioBackgroundColor(for: colorScheme))) {
                    SettingsMenuRow(title: "Alert History", detail: "What alerted, why, and how it was answered", mark: .mine)
                }
            }.listRowBackground(Color.chart)

            Section(
                header: Text("iPhone Notification Permissions"),
                content: {
                    manageNotifications
                }
            ).listRowBackground(Color.chart)

            Section {
                VStack {
                    notificationsEnabledStatus
                    HStack(alignment: .top) {
                        Text("Notifications give you important Trio information without requiring you to open the app.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .lineLimit(nil)
                        Spacer()
                        Button(
                            action: {
                                hintLabel = String(localized: "Manage iOS Preferences")
                                selectedVerboseHint = AnyView(
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(
                                            "Notifications give you important Trio information without requiring you to open the app."
                                        )
                                        Text(
                                            "Keep these turned ON in your phone’s settings to ensure you receive Trio Notifications, Critical Alerts, and Time Sensitive Notifications."
                                        )
                                    }
                                )
                                shouldDisplayHint.toggle()
                            },
                            label: {
                                HStack {
                                    Image(systemName: "questionmark.circle")
                                }
                            }
                        ).buttonStyle(BorderlessButtonStyle())
                    }.padding(.top)
                }.padding(.bottom)
            }.listRowBackground(Color.chart)

        }
        .listSectionSpacing(sectionSpacing)
        .onReceive(
            resolver.resolve(AlertPermissionsChecker.self)!.$notificationsDisabled,
            perform: {
                if notificationsDisabled != $0 {
                    notificationsDisabled = $0
                    if notificationsDisabled {
                        showAlert = true
                    }
                }
            }
        )
        .alert(
            isPresented: self.$showAlert,
            content: { self.notificationReminder() }
        )
        .sheet(isPresented: $shouldDisplayHint) {
            SettingInputHintView(
                hintDetent: $hintDetent,
                shouldDisplayHint: $shouldDisplayHint,
                hintLabel: hintLabel ?? "",
                hintText: selectedVerboseHint ?? AnyView(EmptyView()),
                sheetTitle: String(localized: "Help", comment: "Help sheet title")
            )
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

extension NotificationsView {
    func notificationReminder() -> Alert {
        Alert(
            title: Text("\u{2757} Notifications are Required"),
            message: Text(
                "Please authorize notifications by tapping 'Open iOS Settings' > 'Notifications' and enable 'Allow Notifications' for 'Notification Center' and 'Banners' Alerts."
            ),
            dismissButton: .default(Text("Ok"))
        )
    }

    @ViewBuilder private func onOff(_ val: Bool) -> some View {
        if val {
            Text(String(localized: "On", comment: "Notification Setting Status is On"))
        } else {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.critical)
                Text(String(localized: "Off", comment: "Notification Setting Status is Off"))
            }
        }
    }

    private var manageNotifications: some View {
        Button(action: { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }) {
            HStack {
                Text(String(localized: "Open iOS Settings", comment: "Manage Permissions in Settings button text"))
                Spacer()
                Image(systemName: "chevron.right").foregroundColor(.gray).font(.footnote)
            }
        }
        .accentColor(.primary)
    }

    private var notificationsEnabledStatus: some View {
        HStack {
            Text(String(localized: "Notifications", comment: "Notifications Status text"))
            Spacer()
            onOff(!notificationsDisabled)
        }
    }
}
