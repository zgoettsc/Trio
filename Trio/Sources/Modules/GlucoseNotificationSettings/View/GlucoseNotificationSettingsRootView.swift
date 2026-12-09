import ActivityKit
import Combine
import Foundation
import SwiftUI
import Swinject

/// The alert settings are one view shown in parts, so each kind of alert has a short page of its own.
enum AlertsPage {
    case all
    case lows
    case highs
    case checkIns
    case night
    case devices
    case delivery

    var title: String {
        switch self {
        case .all: return "Trio Notifications"
        case .lows: return "Low Glucose"
        case .highs: return "High Glucose"
        case .checkIns: return "Check-ins"
        case .night: return "Quiet Hours"
        case .devices: return "Pod, Pump and Sensor"
        case .delivery: return "How Alerts Reach You"
        }
    }
}

extension GlucoseNotificationSettings {
    struct RootView: BaseView {
        let resolver: Resolver
        /// Which part of the alert settings this page shows; `.all` is the whole list on one page.
        var page: AlertsPage = .all
        @StateObject var state = StateModel()

        @State private var shouldDisplayHint: Bool = false
        @State var hintDetent = PresentationDetent.large
        @State var selectedVerboseHint: AnyView?
        @State var hintLabel: String?
        @State private var decimalPlaceholder: Decimal = 0.0
        @State private var booleanPlaceholder: Bool = false
        @State private var displayPickerLowGlucose: Bool = false
        @State private var displayPickerHighGlucose: Bool = false
        // Repeated high alerts (read by HighAlertConfig in UserNotificationsManager).
        @ObservedObject private var watchAlertTest = WatchAlertTestStatus.shared
        @AppStorage(WatchVibeConfig.countKey) private var vibeCount: Int = WatchVibeConfig.countDefault
        @AppStorage(WatchVibeConfig.strengthKey) private var vibeStrength: Int = WatchVibeConfig.strengthDefault
        @AppStorage(WatchVibeConfig.shortKey) private var vibeShort: Int = WatchVibeConfig.shortDefault
        @AppStorage(WatchVibeConfig.mediumKey) private var vibeMedium: Int = WatchVibeConfig.mediumDefault
        @AppStorage(WatchVibeConfig.longKey) private var vibeLong: Int = WatchVibeConfig.longDefault
        @AppStorage(HighAlertConfig.stepEnabledKey) private var highStepEnabled: Bool = true
        @AppStorage(HighAlertConfig.stepSizeKey) private var highStepSize: Int = 50
        @AppStorage(HighAlertConfig.timeEnabledKey) private var highTimeEnabled: Bool = true
        @AppStorage(HighAlertConfig.repeatHoursKey) private var highRepeatHours: Int = 2
        // Three-level low alerts, night hours and watch-first delivery (same store).
        @AppStorage(LowAlertConfig.levelsEnabledKey) private var lowLevelsEnabled: Bool = true
        @AppStorage(LowAlertConfig.stepKey) private var lowStep: Int = 10
        @AppStorage(LowAlertConfig.holdMinutesKey) private var lowHoldMinutes: Int = 20
        @AppStorage(NightConfig.enabledKey) private var nightEnabled: Bool = true
        @AppStorage(NightConfig.startHourKey) private var nightStartHour: Int = 21
        @AppStorage(NightConfig.endHourKey) private var nightEndHour: Int = 7
        @AppStorage(AlertDeliveryConfig.watchFirstKey) private var watchFirst: Bool = true
        @AppStorage(AlertSounds.enabledKey) private var alertSoundsEnabled: Bool = true
        @AppStorage(RiseCheckConfig.enabledKey) private var riseCheckEnabled: Bool = true
        @AppStorage(RiseCheckConfig.sensitivityKey) private var riseCheckSensitivity: Int = 0
        @AppStorage(PodChangePolicy.remindersEnabledKey) private var podRemindersEnabled: Bool = true
        @AppStorage(OverrideReminderConfig.enabledKey) private var overrideReminderEnabled: Bool = true
        @AppStorage(OverrideReminderConfig.hoursKey) private var overrideReminderHours: Int = 4
        @AppStorage(OverrideReminderConfig.workoutEnabledKey) private var overrideWorkout: Bool = true
        @AppStorage(OverrideReminderConfig.workoutWaitKey) private var overrideWorkoutWait: Int = 20
        @AppStorage(OverrideReminderConfig.workoutFloorKey) private var overrideWorkoutFloor: Int = 90
        @AppStorage(OverrideReminderConfig.workoutRiseKey) private var overrideWorkoutRise: Int = 10
        @AppStorage(OverrideReminderConfig.workoutLatestKey) private var overrideWorkoutLatest: Int = 90
        @AppStorage(OverrideNightEndConfig.enabledKey) private var overrideNightEnd: Bool = true
        @AppStorage(OverrideNightEndConfig.hoursKey) private var overrideNightHours: Int = 4
        @AppStorage(OverrideNightEndConfig.minutesKey) private var overrideNightMinutes: Int = 90
        @AppStorage(OverrideNightEndConfig.floorKey) private var overrideNightFloor: Int = 100
        @AppStorage(OverrideNightEndConfig.bandKey) private var overrideNightBand: Int = 30
        @AppStorage(NightConfig.lowLineKey) private var nightLowLine: Int = NightConfig.lowLineDefault
        @AppStorage(NightConfig.compressionGuardKey) private var compressionGuard: Bool = true
        @AppStorage(UnexplainedHighConfig.enabledKey) private var unexplainedHighEnabled: Bool = false
        @AppStorage(HealthLogConfig.itemsKey) private var healthLogItems: String = HealthLogConfig.defaultItems
        @AppStorage(MedStore.enabledKey) private var medRemindersEnabled: Bool = true
        @AppStorage(MedStore.statusKey) private var medPlanStatus: String = ""
        @AppStorage(MedStore.fetchedKey) private var medPlanFetched: Double = 0

        private var glucoseFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            if state.units == .mmolL {
                formatter.maximumFractionDigits = 1
            }
            formatter.roundingMode = .halfUp
            return formatter
        }

        private var carbsFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            return formatter
        }

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        var body: some View {
            List {
                if shows(.devices) {
                    deviceNoticeSections
                    podReminderSection
                }
                if shows(.delivery) {
                    badgeSection
                    glucoseOptionSection
                }
                if state.glucoseNotificationsOption != GlucoseNotificationsOption.disabled {
                    alertSections
                } else if page == .lows || page == .highs || page == .checkIns || page == .night {
                    Section {
                        Text("Glucose notifications are switched off. Turn them on under Alerts > How Alerts Reach You.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }.listRowBackground(Color.chart)
                }
            }
            .listSectionSpacing(sectionSpacing)
            .sheet(isPresented: $shouldDisplayHint) {
                SettingInputHintView(
                    hintDetent: $hintDetent,
                    shouldDisplayHint: $shouldDisplayHint,
                    hintLabel: hintLabel ?? "",
                    hintText: selectedVerboseHint ?? AnyView(EmptyView()),
                    sheetTitle: String(localized: "Help", comment: "Help sheet title")
                )
            }
            .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme))
            .onAppear(perform: configureView)
            .navigationBarTitle(page.title)
            .navigationBarTitleDisplayMode(.automatic)
            .settingsHighlightScroll()
        }

        private func shows(_ wanted: AlertsPage) -> Bool {
            page == .all || page == wanted
        }

        /// Everything that only applies while glucose notifications are on.
        @ViewBuilder private var alertSections: some View {
            if page == .all {
                historySection
            }
            if shows(.lows) {
                self.lowLimitSection
                self.lowAlertLevelsSection
            }
            if shows(.highs) {
                self.highLimitSection
                self.highAlertRepeatSection
                self.longHighSection
            }
            if shows(.checkIns) {
                self.riseCheckSection
                self.overrideCheckSection
            }
            if shows(.night) {
                self.nightAlertSection
            }
            if shows(.delivery) {
                self.watchFirstSection
                self.watchVibeSection
                addSourceSection
            }
        }

        /// Pump, CGM, carb and algorithm notices.
        @ViewBuilder private var deviceNoticeSections: some View {
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.notificationsPump,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Always Notify Pump")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Always Notify Pump"),
                miniHint: String(localized: "Always Notify Pump Warnings."),
                verboseHint:
                VStack(alignment: .leading, spacing: 10) {
                    Text("Default: ON").bold()
                    Text(
                        "With iOS Trio Notifications enabled, you can let Trio display most Pump Notifications in iOS Notification Center as a Banner, List and on the Lock Screen. It allows you to refer to Trio Information at a glance and troubleshoot any informational issue. Set iOS Notifications Banner Style to Persistent to display banners in the app until dismissed."
                    )
                    Text("If iOS Trio Notifications is disabled, Trio will display these messages in-app as a banner only.")
                    Text("An example of a Pump Warning is 'Pod Expiration Reminder'")
                },
                headerText: String(localized: "Trio Information Notifications")
            )
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.notificationsCgm,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Always Notify CGM")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Always Notify CGM"),
                miniHint: String(localized: "Always Notify CGM Warnings."),
                verboseHint:
                VStack(alignment: .leading, spacing: 10) {
                    Text("Default: ON").bold()
                    Text(
                        "With iOS Trio Notifications enabled, you can let Trio display most CGM Notifications in iOS Notification Center as a Banner, List and on the Lock Screen. It allows you to refer to Trio Information at a glance and troubleshoot any informational issue. Set iOS Notifications Banner Style to Persistent to display banners in the app until dismissed."
                    )
                    Text("If iOS Trio Notifications is disabled, Trio will display these messages in-app as a banner only.")
                    Text("An example of a CGM Warning is 'Unable to open the app'")
                }
            )
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.notificationsCarb,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Always Notify Carb")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Always Notify Carb"),
                miniHint: String(localized: "Always Notify Carb Warnings."),
                verboseHint:
                VStack(alignment: .leading, spacing: 10) {
                    Text("Default: ON").bold()
                    Text(
                        "With iOS Trio Notifications enabled, you can let Trio display most Carb Notifications in iOS Notification Center as a Banner, List and on the Lock Screen. It allows you to refer to Trio Information at a glance and troubleshoot any informational issue. Set iOS Notifications Banner Style to Persistent to display banners in the app until dismissed."
                    )
                    Text("If iOS Trio Notifications is disabled, Trio will display these messages in-app as a banner only.")
                    Text("An example of a Carb Warning is 'Carbs required: 30 g'")
                }
            )
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.notificationsAlgorithm,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Always Notify Algorithm")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Always Notify Algorithm"),
                miniHint: String(localized: "Always Notify Algorithm Warnings."),
                verboseHint:
                VStack(alignment: .leading, spacing: 10) {
                    Text("Default: ON").bold()
                    Text(
                        "With iOS Trio Notifications enabled, you can let Trio display most Algorithm Notifications in iOS Notification Center as a Banner, List and on the Lock Screen. It allows you to refer to Trio Information at a glance and troubleshoot any informational issue. Set iOS Notifications Banner Style to Persistent to display banners in the app until dismissed."
                    )
                    Text("If iOS Trio Notifications is disabled, Trio will display these messages in-app as a banner only.")
                    Text(
                        "An example of an Algorithm Warning is 'Error: Invalid glucose: Not enough glucose data'"
                    )
                }
            )
        }

        /// Glucose on the app icon.
        @ViewBuilder private var badgeSection: some View {
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.glucoseBadge,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Show Glucose App Badge")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Show Glucose App Badge"),
                miniHint: String(localized: "Show your current glucose on Trio app icon."),
                verboseHint: VStack(alignment: .leading, spacing: 10) {
                    Text("Default: OFF").bold()
                    Text(
                        "This will add your current glucose on the top right of your Trio icon as a red notification badge. Changing setting takes effect on next Glucose reading."
                    )
                },
                headerText: String(localized: "Various Glucose Notifications")
            )
        }

        /// Which glucose notifications are sent at all.
        @ViewBuilder private var glucoseOptionSection: some View {
            Section {
                VStack {
                    Picker(
                        selection: $state.glucoseNotificationsOption,
                        label: Text("Glucose Notifications")
                    ) {
                        ForEach(GlucoseNotificationsOption.allCases) { selection in
                            Text(selection.displayName).tag(selection)
                        }
                    }.padding(.top)

                    HStack(alignment: .center) {
                        Text(
                            "Choose glucose notifications option. See hint for more details."
                        )
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(nil)
                        Spacer()
                        Button(
                            action: {
                                hintLabel = String(localized: "Glucose Notifications")
                                selectedVerboseHint =
                                    AnyView(
                                        VStack(alignment: .leading, spacing: 10) {
                                            Text(
                                                "Set the Glucose Notifications Option. Descriptions for each option found below."
                                            )
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text("Disabled:").bold()
                                                Text("No Glucose Notifications will be triggered.")
                                            }
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text("Always:").bold()
                                                Text(
                                                    "A notification will be triggered every time your glucose is updated in Trio."
                                                )
                                            }
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text("Only Alarm Limits:").bold()
                                                Text(
                                                    "A notification will be triggered only when glucose levels are below the LOW limit or above the HIGH limit, as specified in Glucose Alarm Limits below."
                                                )
                                            }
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

        /// Link to the list of past alerts.
        @ViewBuilder private var historySection: some View {
            Section {
                NavigationLink(destination: AlertHistoryView(background: appState.trioBackgroundColor(for: colorScheme))) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Alert History")
                        Text("What alerted, why, and how it was answered")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            }.listRowBackground(Color.chart)
        }

        /// Names the glucose source in the alert.
        @ViewBuilder private var addSourceSection: some View {
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.addSourceInfoToGlucoseNotifications,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Add Glucose Source to Alarm")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Add Glucose Source to Alarm"),
                miniHint: String(localized: "Source of the glucose reading will be added to the notification."),
                verboseHint: VStack(alignment: .leading, spacing: 10) {
                    Text("Default: OFF").bold()
                    Text("The source of the glucose reading will be added to the notification.")
                }
            )
        }

        private func hourLabel(_ hour: Int) -> String {
            let h = hour % 12 == 0 ? 12 : hour % 12
            return "\(h) \(hour < 12 ? "am" : "pm")"
        }

        /// When a high you already know about alerts again.
        var highAlertRepeatSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("High Alert Repeats").font(.headline)

                    Toggle(isOn: $highStepEnabled) { MineLabel("Alert again on a further rise") }
                    if highStepEnabled {
                        Picker(selection: $highStepSize, label: MineLabel("Step (mg/dL)")) {
                            ForEach(HighAlertConfig.stepChoices, id: \.self) { step in
                                Text("\(step)").tag(step)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Toggle(isOn: $highTimeEnabled) { MineLabel("Alert again after a set time") }
                    if highTimeEnabled {
                        Picker(selection: $highRepeatHours, label: MineLabel("Repeat after")) {
                            ForEach(HighAlertConfig.hourChoices, id: \.self) { hours in
                                Text(hours == 1 ? "1 hour" : "\(hours) hours").tag(hours)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    if !highStepEnabled, !highTimeEnabled {
                        Text("With both off you will get one alert when a high starts and nothing more for that high.")
                            .lineLimit(nil)
                            .font(.footnote)
                            .bold()
                            .foregroundColor(.orange)
                    }

                    Text(
                        "You get one alert when a high starts. A rise of the chosen step above the last alert always alerts, even while snoozed. The time repeat alerts if you are still high and not coming down; snoozing a high moves that time. Low alerts are never silenced by a high snooze."
                    )
                    .lineLimit(nil)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// The three low levels, the step after acknowledging and the hold-off.
        var lowAlertLevelsSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Low Alert Levels").font(.headline)

                    Toggle(isOn: $lowLevelsEnabled) { MineLabel("Use three low alert levels") }
                    if lowLevelsEnabled {
                        Text("After you acknowledge, alert again on a further fall of (mg/dL)")
                            .font(.footnote)
                        Picker(selection: $lowStep, label: MineLabel("Step (mg/dL)")) {
                            ForEach(LowAlertConfig.stepChoices, id: \.self) { step in
                                Text("\(step)").tag(step)
                            }
                        }
                        .pickerStyle(.segmented)

                        Picker(selection: $lowHoldMinutes, label: MineLabel("Hold-off after acknowledging or a rescue")) {
                            ForEach(LowAlertConfig.holdChoices, id: \.self) { minutes in
                                Text("\(minutes) min").tag(minutes)
                            }
                        }
                        .pickerStyle(.menu)

                        Text(
                            "Level 1: heads up, may go low (once, no sound). Level 2: low likely, or below your low limit. Level 3: dropping fast at a low level. Levels 2 and 3 repeat on every reading until you acknowledge: tap Got it, log a rescue, open Trio, or press a button on the watch alert. After that you hear again only if you keep falling by the step, or if you are still low and not rising when the hold-off ends. This replaces the carbs-required notification."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    } else {
                        Text("Off: Trio's original low alarm is used (an alert on every reading below the low limit).")
                            .lineLimit(nil)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// "Did you eat?" on a fast rise that nothing explains.
        var riseCheckSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Rise Check-in").font(.headline)

                    Toggle(isOn: $riseCheckEnabled) { MineLabel("Ask \"Did you eat?\" on an unexplained rise") }
                    if riseCheckEnabled {
                        Picker(selection: $riseCheckSensitivity, label: MineLabel("How readily it asks")) {
                            Text("Less").tag(2)
                            Text("Standard").tag(0)
                            Text("More").tag(1)
                        }
                        .pickerStyle(.segmented)

                        Text(
                            "Asks once, quietly, when glucose is climbing fast with no carbs, rescue or watch label to explain it. Answer on the watch or with the buttons on the notification: Ate (by size) or Didn't eat. The answer is a label for your records; it never doses. Not asked at night, during a low, or again for the same rise."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// Night hours: only critical alerts.
        var nightAlertSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Night Hours").font(.headline)

                    Toggle(isOn: $nightEnabled) { MineLabel("Only critical alerts at night") }
                    if nightEnabled {
                        Picker(selection: $nightStartHour, label: MineLabel("Night starts")) {
                            ForEach(0 ..< 24, id: \.self) { hour in
                                Text(hourLabel(hour)).tag(hour)
                            }
                        }
                        .pickerStyle(.menu)
                        Picker(selection: $nightEndHour, label: MineLabel("Night ends")) {
                            ForEach(0 ..< 24, id: \.self) { hour in
                                Text(hourLabel(hour)).tag(hour)
                            }
                        }
                        .pickerStyle(.menu)

                        Stepper(value: $nightLowLine, in: 55 ... 80) { MineLabel("Night low line: \(nightLowLine) mg/dL") }
                        Toggle(isOn: $compressionGuard) { MineLabel("Compression guard") }
                        Text(
                            "Night low line: the only line for low alerts during night hours. It takes the place of the Low Glucose Alarm Limit, which is the daytime line. Compression guard: lying on the sensor makes it read a sudden drop. A single drop of \(NightConfig.compressionDrop) or more straight after a flat stretch is not alerted; the next reading decides. Never applied under \(NightConfig.compressionFloor)."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        Text(
                            "At night a low alerts only below \(nightLowLine) mg/dL, and only while still falling or not recovering after 15 minutes. A high alerts only after \(NightConfig.highHours) hours above \(NightConfig.highLine). Allow Trio through your Sleep Focus so these reach you. Night rules for lows need the three low levels to be on."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// Watch app first, phone notification as the backup.
        var watchFirstSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Delivery and Sounds").font(.headline)

                    Toggle(isOn: $watchFirst) { MineLabel("Send alerts to Trio Log first") }
                    Toggle(isOn: $alertSoundsEnabled) { MineLabel("Own sound per alert level") }
                    Text(
                        "High and low alerts go to the Trio Log watch app first. If the app is open it shows the alert and the phone stays quiet. If it does not answer within 10 seconds, the phone notification goes out as usual. Sounds: level 2 lows, level 3 lows and highs each have their own."
                    )
                    .lineLimit(nil)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// How the watch app buzzes for an alert.
        var watchVibeSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Watch Buzz").font(.headline)

                    Stepper(value: $vibeCount, in: 1 ... 10) { MineLabel("Buzzes per alert: \(vibeCount)") }
                    Stepper(value: $vibeStrength, in: 10 ... 100, step: 10) { MineLabel("Strength: \(vibeStrength)%") }
                    Stepper(value: $vibeShort, in: 100 ... 1500, step: 100) {
                        MineLabel("Short buzz: \(String(format: "%.1f", Double(vibeShort) / 1000)) s")
                    }
                    Stepper(value: $vibeMedium, in: 100 ... 1500, step: 100) {
                        MineLabel("Medium buzz: \(String(format: "%.1f", Double(vibeMedium) / 1000)) s")
                    }
                    Stepper(value: $vibeLong, in: 100 ... 1500, step: 100) {
                        MineLabel("Long buzz: \(String(format: "%.1f", Double(vibeLong) / 1000)) s")
                    }
                    HStack {
                        Text("Try it on the watch")
                        Spacer()
                        Button("Short") { TrioApp.resolver.resolve(GarminManager.self)?.sendTestAlert(level: 1) }
                            .buttonStyle(.bordered)
                        Button("Medium") { TrioApp.resolver.resolve(GarminManager.self)?.sendTestAlert(level: 2) }
                            .buttonStyle(.bordered)
                        Button("Long") { TrioApp.resolver.resolve(GarminManager.self)?.sendTestAlert(level: 3) }
                            .buttonStyle(.bordered)
                    }
                    Text(watchAlertTest.text).font(.footnote).foregroundColor(.secondary)
                    Text(
                        "Every alert on the Trio Log watch app buzzes the same number of times at the same strength; only the length of each buzz changes. Short: first high alert and its repeats, level 1 lows, reminders. Medium: a high that has stepped up, level 2 lows. Long: level 3 lows. Takes effect with the next alert; needs the watch app from pull request 39 or later."
                    )
                    .lineLimit(nil)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// The pod reminder before bed.
        var podReminderSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Pod").font(.headline)

                    Toggle(isOn: $podRemindersEnabled) { MineLabel("Remind me to change the pod before bed") }
                    Text(
                        "If the pod's final stop (expiry plus the 8-hour grace period) falls in your night hours, you are reminded at noon, at 6 pm and an hour before night starts."
                    )
                    .lineLimit(nil)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// The same question after a workout Garmin recorded, with every number adjustable.
        @ViewBuilder var overrideWorkoutRows: some View {
            Toggle(isOn: $overrideWorkout) { MineLabel("Ask sooner after a workout") }
            if overrideWorkout {
                Stepper(value: $overrideWorkoutWait, in: 0 ... 120, step: 5) {
                    MineLabel("Not in the first \(overrideWorkoutWait) minutes after it ends")
                }
                Stepper(value: $overrideWorkoutFloor, in: 70 ... 150, step: 5) {
                    MineLabel("When glucose is \(overrideWorkoutFloor) or more")
                }
                Stepper(value: $overrideWorkoutRise, in: 3 ... 30) {
                    MineLabel("And up \(overrideWorkoutRise) or more in 15 minutes")
                }
                Stepper(value: $overrideWorkoutLatest, in: 30 ... 240, step: 15) {
                    MineLabel("Or \(overrideWorkoutLatest) minutes after it ends, whatever glucose is doing")
                }
                Text(
                    "Uses the workout your Garmin records; it reaches Trio within about five minutes of the end. The workout must have ended while the override was on. Still one prompt per override, and nothing is cancelled unless you do it."
                )
                .lineLimit(nil)
                .font(.footnote)
                .foregroundColor(.secondary)
            }
        }

        /// "Still on?" for an override that has no end time.
        var overrideCheckSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Overrides").font(.headline)

                    Toggle(isOn: $overrideReminderEnabled) { MineLabel("Ask if an override with no end time is still needed") }
                    Stepper(value: $overrideReminderHours, in: 1 ... 24) { MineLabel("After \(overrideReminderHours) hours") }
                    Text(
                        "One prompt per override, with a Turn it off button on the phone and the usual 3-second hold on the watch. A question only: nothing is cancelled unless you do it. Never asked during night hours."
                    )
                    .lineLimit(nil)
                    .font(.footnote)
                    .foregroundColor(.secondary)

                    overrideWorkoutRows

                    Toggle(isOn: $overrideNightEnd) { MineLabel("At night, end an override left on") }
                    if overrideNightEnd {
                        Stepper(value: $overrideNightHours, in: 1 ... 24) { MineLabel("On for at least \(overrideNightHours) hours") }
                        Stepper(value: $overrideNightMinutes, in: 30 ... 180, step: 15) {
                            MineLabel("Glucose steady for \(overrideNightMinutes) minutes")
                        }
                        Stepper(value: $overrideNightFloor, in: 80 ... 200, step: 5) {
                            MineLabel("And above \(overrideNightFloor) mg/dL")
                        }
                        Stepper(value: $overrideNightBand, in: 10 ... 60, step: 5) {
                            MineLabel("Steady: within \(overrideNightBand) mg/dL")
                        }
                        Text(
                            "During night hours only, and only an override with no end time. When all of this is true Trio turns the override off without a sound and leaves a silent note. Your normal target and settings apply from then on, so Trio will correct a high that the override was allowing."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        /// A question when a long high has nothing logged that would explain it.
        var longHighSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Long High").font(.headline)

                    Toggle(isOn: $unexplainedHighEnabled) { MineLabel("Ask about a long high with nothing logged") }
                    Text(
                        "One question when glucose has been above 200 for 90 minutes with no carbs, label or rescue logged in the last 3 hours. It changes nothing by itself."
                    )
                    .lineLimit(nil)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        var lowLimitSection: some View {
            Section {
                VStack {
                    VStack {
                        HStack {
                            Text("Low Glucose Alarm Limit")

                            Spacer()

                            Group {
                                Text(
                                    state.units == .mgdL ? state.lowGlucose.description : state.lowGlucose.formattedAsMmolL
                                )
                                .foregroundColor(!displayPickerLowGlucose ? .primary : .accentColor)

                                Text(state.units == .mgdL ? " mg/dL" : " mmol/L").foregroundColor(.secondary)
                            }
                        }
                        .onTapGesture {
                            displayPickerLowGlucose.toggle()
                        }
                    }
                    .padding(.top)

                    if displayPickerLowGlucose {
                        let setting = PickerSettingsProvider.shared.settings.lowGlucose

                        Picker(selection: $state.lowGlucose, label: Text("")) {
                            ForEach(
                                PickerSettingsProvider.shared.generatePickerValues(from: setting, units: state.units),
                                id: \.self
                            ) { value in
                                let displayValue = state.units == .mgdL ? value.description : value.formattedAsMmolL
                                Text(displayValue).tag(value)
                            }
                        }
                        .pickerStyle(WheelPickerStyle())
                        .frame(maxWidth: .infinity)
                    }

                    HStack(alignment: .center) {
                        Text(
                            "The daytime line. At or below it a level 2 low alert starts, and level 2 also starts when you are on course to reach it within 15 minutes. Default: 70 mg/dL. During night hours this line is not used: the night low line under Night Hours (\(nightLowLine) mg/dL) takes its place."
                        )
                            .lineLimit(nil)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Spacer()
                    }.padding(.top)
                }.padding(.bottom)
            }.listRowBackground(Color.chart)
        }

        var highLimitSection: some View {
            Section {
                VStack {
                    VStack {
                        HStack {
                            Text("High Glucose Alarm Limit")

                            Spacer()

                            Group {
                                Text(
                                    state.units == .mgdL ? state.highGlucose.description : state.highGlucose.formattedAsMmolL
                                )
                                .foregroundColor(!displayPickerHighGlucose ? .primary : .accentColor)

                                Text(state.units == .mgdL ? " mg/dL" : " mmol/L").foregroundColor(.secondary)
                            }
                        }
                        .onTapGesture {
                            displayPickerHighGlucose.toggle()
                        }
                    }
                    .padding(.top)

                    if displayPickerHighGlucose {
                        let setting = PickerSettingsProvider.shared.settings.highGlucose

                        Picker(selection: $state.highGlucose, label: Text("")) {
                            ForEach(
                                PickerSettingsProvider.shared.generatePickerValues(from: setting, units: state.units),
                                id: \.self
                            ) { value in
                                let displayValue = state.units == .mgdL ? value.description : value.formattedAsMmolL
                                Text(displayValue).tag(value)
                            }
                        }
                        .pickerStyle(WheelPickerStyle())
                        .frame(maxWidth: .infinity)
                    }

                    HStack(alignment: .center) {
                        Text("Above this value a high alert starts. Default: 180 mg/dL.")
                            .lineLimit(nil)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Spacer()
                    }.padding(.top)
                }.padding(.bottom)
            }.listRowBackground(Color.chart)
        }
    }
}

/// The last alerts and how they were answered, newest first.
struct AlertHistoryView: View {
    /// The app's page background, handed in by the settings page that opens this one.
    let background: LinearGradient

    @ObservedObject private var store = AlertHistoryStore.shared

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM, h:mm a"
        return formatter
    }()

    var body: some View {
        List {
            if store.entries.isEmpty {
                Text("No alerts yet.")
                    .foregroundColor(.secondary)
                    .listRowBackground(Color.chart)
            }
            ForEach(store.entries) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                    HStack {
                        Text(Self.formatter.string(from: entry.date))
                        if !entry.detail.isEmpty {
                            Text(entry.detail)
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                .padding(.vertical, 2)
                .listRowBackground(Color.chart)
            }
        }
        .scrollContentBackground(.hidden)
        .background(background)
        .navigationTitle("Alert History")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Medications today

/// Today's medications from the plan set up in Z-Score: tap a circle to log a dose, "Took all"
/// for a group, and a snooze to a later hour. A record only; nothing here changes dosing.
struct MedicationsTodayView: View {
    var onDone: (() -> Void)?
    @State private var refresh = 0

    private func log(_ items: [String], group: String?) {
        let now = Date()
        TrioApp.resolver.resolve(GarminManager.self)?.logMeds(items: items, source: "phone", at: now)
        if let group { MedStore.noteAnswered(group, now: now) }
        refresh += 1
    }

    private func detail(_ item: MedPlanItem, taken: Date?) -> String {
        let dose = item.dose ?? ""
        guard let taken else { return dose.isEmpty ? "tap to log" : dose }
        let when = "taken " + MedStore.timeText(taken) + " · swipe to undo"
        return dose.isEmpty ? when : dose + " · " + when
    }

    private func tookLabel(left: Int, of total: Int) -> String {
        left == total ? "Took all" : "Took the other \(left)"
    }

    private func items(of group: MedPlanGroup) -> [MedPlanItem] {
        let all = MedStore.plan?.items ?? []
        return group.items.compactMap { id in all.first { $0.id == id } }
    }

    @ViewBuilder private func row(_ item: MedPlanItem, group: String?) -> some View {
        let taken = MedStore.takenAt(item.id, on: Date())
        Button {
            if taken == nil { log([item.id], group: group) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: taken == nil ? "circle" : "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundColor(taken == nil ? .secondary : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).foregroundColor(.primary)
                    Text(detail(item, taken: taken))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if taken != nil {
                Button("Undo", role: .destructive) {
                    HealthShared.undoDose(item.id)
                    refresh += 1
                }
            }
        }
    }

    var body: some View {
        let now = Date()
        let plan = MedStore.plan
        let groups = (plan?.groups ?? []).filter { MedStore.isDue($0, on: now) }
        let grouped = Set((plan?.groups ?? []).flatMap(\.items))
        let loose = (plan?.items ?? []).filter { !grouped.contains($0.id) }
        List {
            Group {
            if plan == nil {
                Text("No medications yet. Add what you take under Settings > Medications and Log, or in Z-Score.")
                    .foregroundColor(.secondary)
            }
            ForEach(groups, id: \.id) { group in
                let left = MedStore.remaining(group, now: now)
                Section {
                    ForEach(items(of: group), id: \.id) { item in
                        row(item, group: group.id)
                    }
                    if !left.isEmpty {
                        Button(tookLabel(left: left.count, of: group.items.count)) {
                            log(left.map(\.id), group: group.id)
                        }
                        if group.remind, !MedStore.snoozeHours(now: now).isEmpty {
                            Menu("Snooze the reminder until…") {
                                ForEach(MedStore.snoozeHours(now: now), id: \.self) { hour in
                                    Button(MedStore.hourText(hour)) {
                                        if let until = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) {
                                            MedStore.snooze(group.id, until: until, now: Date())
                                            refresh += 1
                                        }
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text(group.remind ? "\(group.name) · \(MedStore.timeText(MedStore.dueTime(group, now: now)))" : group.name)
                }
            }
            if !loose.isEmpty {
                Section {
                    ForEach(loose, id: \.id) { item in
                        row(item, group: nil)
                    }
                } header: {
                    Text("No reminder")
                }
            }
            Section {
                Text("To undo a dose, use Z-Score. Nothing here changes dosing.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .id(refresh)
        .onAppear { HealthShared.sync(force: true) }
        .onReceive(Foundation.NotificationCenter.default.publisher(for: HealthShared.changed)) { _ in refresh += 1 }
        .navigationTitle("Medications")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if let onDone {
                    Button("Done") { onDone() }
                }
            }
        }
    }
}

// MARK: - Medications, groups and the Health record (shared with Z-Score)

/// Everything about medications and the health log in one place: today's list, the groups and
/// their reminders, what he takes, the watch's other buttons and the Health record. The same
/// data is edited in Z-Score; a change made in either place reaches the other. A record only:
/// nothing here changes dosing.
struct MedicationsHubView: View {
    @AppStorage(MedStore.enabledKey) private var remindersEnabled: Bool = true
    @AppStorage(MedStore.statusKey) private var status: String = ""
    @State private var refresh = 0

    private var todayLine: String {
        let now = Date()
        let items = MedStore.plan?.items ?? []
        guard !items.isEmpty else { return "Nothing to take yet" }
        let taken = items.filter { MedStore.takenAt($0.id, on: now) != nil }.count
        return "\(taken) of \(items.count) logged today"
    }

    private var statusLine: String {
        if !status.isEmpty { return status }
        if !HealthShared.pendingParts().isEmpty { return "Changes are waiting to be sent to Z-Score." }
        let fetched = UserDefaults.standard.double(forKey: MedStore.fetchedKey)
        guard fetched > 0, HealthShared.hasRecord else {
            return "Nothing has been copied from Z-Score yet. Open Z-Score once (Log > Health record) so the record is shared; after that it can be edited here too."
        }
        return "In step with Z-Score as of " + MedStore.timeText(Date(timeIntervalSince1970: fetched)) + ". Changes made here are sent at once; changes made in Z-Score arrive when this page opens and with each loop."
    }

    var body: some View {
        let version = refresh
        let groups = HealthShared.book().groups
        let taken = HealthShared.recordItems().filter { HealthShared.isTaken(kind: HealthShared.field($0, "kind")) }
        let buttons = HealthLogConfig.buttons
        List {
            Group {
            Section {
                NavigationLink {
                    MedicationsTodayView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Medications today")
                        Text(todayLine).font(.footnote).foregroundColor(.secondary)
                    }
                }
                Toggle(isOn: $remindersEnabled) { MineLabel("Medication reminders") }
            }

            Section {
                NavigationLink {
                    MedSchedulesListView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Schedules")
                        Text(groups.isEmpty ? "None yet" : groups.map(\.name).joined(separator: ", "))
                            .font(.footnote).foregroundColor(.secondary)
                    }
                }
                NavigationLink {
                    MedTakenListView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("What you take")
                        Text("\(taken.count) medications and supplements").font(.footnote).foregroundColor(.secondary)
                    }
                }
                NavigationLink {
                    MedButtonsView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Other things to log")
                        Text(buttons.isEmpty ? "None" : buttons.joined(separator: ", "))
                            .font(.footnote).foregroundColor(.secondary)
                    }
                }
            }

            Section {
                NavigationLink("Health record") { HealthRecordListView() }
                Text(statusLine)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        // `version` is read here so the page redraws when the shared data changes.
        .tag(version)
        .navigationTitle("Medications and Log")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { HealthShared.sync(force: true) }
        .onReceive(Foundation.NotificationCenter.default.publisher(for: HealthShared.changed)) { _ in refresh += 1 }
    }
}

/// The schedules, one level below the Medications and Log page.
struct MedSchedulesListView: View {
    @State private var refresh = 0

    var body: some View {
        let version = refresh
        let ready = HealthShared.hasRecord
        let groups = HealthShared.book().groups
        List {
            Group {
            Section(footer: Text("For one item on its own or for a group of things you take together.")) {
                ForEach(groups, id: \.id) { group in
                    NavigationLink {
                        MedGroupEditorView(group: group)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name)
                            Text(HealthShared.describe(group)).font(.footnote).foregroundColor(.secondary)
                        }
                    }
                    .disabled(!ready)
                }
                if ready {
                    NavigationLink("New schedule") { MedGroupEditorView(group: nil) }
                }
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .tag(version)
        .navigationTitle("Schedules")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(Foundation.NotificationCenter.default.publisher(for: HealthShared.changed)) { _ in refresh += 1 }
    }
}

/// The medications and supplements he takes, one level below the Medications and Log page.
struct MedTakenListView: View {
    @State private var refresh = 0

    var body: some View {
        let version = refresh
        let ready = HealthShared.hasRecord
        let taken = HealthShared.recordItems().filter { HealthShared.isTaken(kind: HealthShared.field($0, "kind")) }
        let kinds = HealthShared.orderedKinds(taken)
        List {
            Group {
            Section {
                ForEach(kinds, id: \.self) { kind in
                    ForEach(HealthShared.rows(taken, kind: kind)) { row in
                        NavigationLink {
                            HealthRecordItemEditorView(itemID: row.id, startKind: kind)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                if !row.detail.isEmpty {
                                    Text(row.detail).font(.footnote).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                if ready {
                    NavigationLink("Add a medication or supplement") {
                        HealthRecordItemEditorView(itemID: nil, startKind: "Medication")
                    }
                }
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .tag(version)
        .navigationTitle("What You Take")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(Foundation.NotificationCenter.default.publisher(for: HealthShared.changed)) { _ in refresh += 1 }
    }
}

/// The other things that can be logged from the watch and Z-Score (Alcohol, Feeling ill...).
struct MedButtonsView: View {
    @State private var refresh = 0
    @State private var newButton = ""

    private func setButtons(_ list: [String]) {
        var book = HealthShared.book()
        book.buttons = list
        HealthShared.saveBook(book)
        refresh += 1
    }

    private func addButton() {
        let name = newButton.replacingOccurrences(of: ",", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let current = HealthLogConfig.buttons
        guard !name.isEmpty, current.count < 12, !current.contains(where: { $0.lowercased() == name.lowercased() }) else { return }
        setButtons(current + [name])
        newButton = ""
    }

    var body: some View {
        let version = refresh
        let ready = HealthShared.hasRecord
        let buttons = HealthLogConfig.buttons
        List {
            Group {
            Section(footer: Text("The same list is used on the watch and in Z-Score.")) {
                ForEach(buttons, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        if ready {
                            Button {
                                setButtons(buttons.filter { $0 != name })
                            } label: {
                                Image(systemName: "minus.circle").foregroundColor(.red)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                        }
                    }
                }
                if ready, buttons.count < 12 {
                    HStack {
                        TextField("Add a button, e.g. Sauna", text: $newButton)
                        Button("Add") { addButton() }
                            .buttonStyle(BorderlessButtonStyle())
                            .disabled(newButton.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .tag(version)
        .navigationTitle("Other Things to Log")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(Foundation.NotificationCenter.default.publisher(for: HealthShared.changed)) { _ in refresh += 1 }
    }
}

/// A schedule: one item on its own or a group of things taken together, with its days and
/// reminder time. Each item is still logged on its own.
struct MedGroupEditorView: View {
    let group: MedPlanGroup?

    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false
    @State private var name = ""
    @State private var chosen: [String] = []
    @State private var time = Date()
    @State private var remind = true
    @State private var kind = "daily"
    @State private var days: Set<Int> = [1, 2, 3, 4, 5]
    @State private var every = 14
    @State private var anchor = Date()

    private static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let group else {
            time = Calendar.current.date(bySettingHour: 7, minute: 30, second: 0, of: Date()) ?? Date()
            return
        }
        name = group.name
        chosen = group.items
        remind = group.remind
        kind = group.repeats.kind
        days = Set(group.repeats.days ?? [1, 2, 3, 4, 5])
        every = min(max(group.repeats.every ?? 14, 2), 90)
        anchor = HealthShared.date(from: group.repeats.anchor ?? "") ?? Date()
        time = Calendar.current.date(bySettingHour: group.hour, minute: group.minute, second: 0, of: Date()) ?? Date()
    }

    private func toggle(_ id: String) {
        if let index = chosen.firstIndex(of: id) {
            chosen.remove(at: index)
        } else {
            chosen.append(id)
        }
    }

    private func dayBinding(_ day: Int) -> Binding<Bool> {
        Binding(
            get: { days.contains(day) },
            set: { isOn in
                if isOn {
                    days.insert(day)
                } else {
                    days.remove(day)
                }
            }
        )
    }

    private func save() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let repeats = MedPlanRepeat(
            kind: kind,
            days: kind == "weekdays" ? days.sorted() : nil,
            every: kind == "every" ? every : nil,
            anchor: kind == "every" ? MedStore.dayKey(anchor) : nil
        )
        // One item on its own needs no name: it goes by the item's.
        var title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty, chosen.count == 1 {
            title = (MedStore.plan?.items ?? []).first { $0.id == chosen[0] }?.name ?? "Reminder"
        }
        let saved = MedPlanGroup(
            id: group?.id ?? HealthShared.newID(),
            name: title,
            items: chosen,
            hour: parts.hour ?? 7,
            minute: parts.minute ?? 30,
            remind: remind,
            repeats: repeats
        )
        var book = HealthShared.book()
        if let index = book.groups.firstIndex(where: { $0.id == saved.id }) {
            book.groups[index] = saved
        } else {
            book.groups.append(saved)
        }
        HealthShared.saveBook(book)
        dismiss()
    }

    private func remove() {
        guard let group else { return }
        var book = HealthShared.book()
        book.groups.removeAll { $0.id == group.id }
        HealthShared.saveBook(book)
        dismiss()
    }

    var body: some View {
        let items = MedStore.plan?.items ?? []
        Form {
            Group {
            Section(header: Text("What it is for"), footer: Text("Tick one item for a schedule of its own, or several for a group. A group needs a name.")) {
                if items.isEmpty {
                    Text("Add what you take first.")
                        .foregroundColor(.secondary)
                }
                ForEach(items, id: \.id) { item in
                    Button {
                        toggle(item.id)
                    } label: {
                        HStack {
                            Image(systemName: chosen.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(chosen.contains(item.id) ? .green : .secondary)
                            Text(item.name).foregroundColor(.primary)
                            Spacer()
                            Text(item.dose ?? "").foregroundColor(.secondary)
                        }
                    }
                }
                TextField("Name, e.g. Morning pills", text: $name)
            }

            Section(header: Text("When")) {
                Picker("Repeats", selection: $kind) {
                    Text("Every day").tag("daily")
                    Text("Certain days").tag("weekdays")
                    Text("Every so many days").tag("every")
                }
                if kind == "weekdays" {
                    ForEach(0 ..< 7, id: \.self) { day in
                        Toggle(Self.dayNames[day], isOn: dayBinding(day))
                    }
                }
                if kind == "every" {
                    Stepper("Every \(every) days", value: $every, in: 2 ... 90)
                    DatePicker("Start date or last dose", selection: $anchor, displayedComponents: .date)
                }
                Toggle(isOn: $remind) { MineLabel("Remind me on the watch and phone") }
                if remind {
                    DatePicker("Remind at", selection: $time, displayedComponents: .hourAndMinute)
                }
            }

            if group != nil {
                Section {
                    Button("Remove this schedule", role: .destructive) { remove() }
                }
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .navigationTitle(group == nil ? "New Schedule" : "Edit Schedule")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(chosen.isEmpty || (chosen.count > 1 && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .onAppear(perform: load)
    }
}

/// The whole Health record by kind: conditions, genetics, what he takes, and the rest.
struct HealthRecordListView: View {
    @State private var refresh = 0

    var body: some View {
        let version = refresh
        let ready = HealthShared.hasRecord
        let items = HealthShared.recordItems()
        let kinds = HealthShared.orderedKinds(items)
        List {
            Group {
            if !ready {
                Text("Nothing has been copied from Z-Score yet. Open Z-Score once (Log > Health record) so the record is shared; after that it can be edited here too.")
                    .foregroundColor(.secondary)
            } else if items.isEmpty {
                Text("Nothing in the record yet. Add an entry with the plus button.")
                    .foregroundColor(.secondary)
            }
            ForEach(kinds, id: \.self) { kind in
                Section(header: Text(kind)) {
                    ForEach(HealthShared.rows(items, kind: kind)) { row in
                        NavigationLink {
                            HealthRecordItemEditorView(itemID: row.id, startKind: kind)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                if !row.detail.isEmpty {
                                    Text(row.detail).font(.footnote).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .tag(version)
        .navigationTitle("Health Record")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if ready {
                    NavigationLink {
                        HealthRecordItemEditorView(itemID: nil, startKind: "Condition")
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .onReceive(Foundation.NotificationCenter.default.publisher(for: HealthShared.changed)) { _ in refresh += 1 }
    }
}

/// One entry of the Health record. The same fields as in Z-Score.
struct HealthRecordItemEditorView: View {
    let itemID: String?
    let startKind: String

    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false
    @State private var kind = "Condition"
    @State private var name = ""
    @State private var dose = ""
    @State private var mode = "regular"
    @State private var hasFrom = false
    @State private var from = Date()
    @State private var hasTo = false
    @State private var to = Date()
    @State private var note = ""

    private var kindChoices: [String] {
        HealthShared.kinds.contains(kind) ? HealthShared.kinds : HealthShared.kinds + [kind]
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        kind = startKind
        guard let itemID, let raw = HealthShared.recordItems().first(where: { HealthShared.field($0, "id") == itemID }) else { return }
        let storedKind = HealthShared.field(raw, "kind")
        if !storedKind.isEmpty { kind = storedKind }
        name = HealthShared.field(raw, "name")
        dose = HealthShared.field(raw, "dose")
        mode = HealthShared.field(raw, "mode") == "logged" ? "logged" : "regular"
        note = HealthShared.field(raw, "note")
        if let day = HealthShared.date(from: HealthShared.field(raw, "from")) {
            hasFrom = true
            from = day
        }
        if let day = HealthShared.date(from: HealthShared.field(raw, "to")) {
            hasTo = true
            to = day
        }
    }

    private func save() {
        var items = HealthShared.recordItems()
        let id = itemID ?? HealthShared.newID()
        // Start from what is stored, so anything Z-Score keeps on the entry stays on it.
        var raw: [String: Any] = items.first(where: { HealthShared.field($0, "id") == id }) ?? [:]
        raw["id"] = id
        raw["kind"] = kind
        raw["name"] = name.trimmingCharacters(in: .whitespacesAndNewlines)
        raw["from"] = hasFrom ? MedStore.dayKey(from) : ""
        raw["to"] = hasTo ? MedStore.dayKey(to) : ""
        raw["note"] = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if HealthShared.isTaken(kind: kind) {
            raw["dose"] = dose.trimmingCharacters(in: .whitespacesAndNewlines)
            raw["mode"] = mode
        }
        if let index = items.firstIndex(where: { HealthShared.field($0, "id") == id }) {
            items[index] = raw
        } else {
            items.append(raw)
        }
        HealthShared.saveRecord(items)
        dismiss()
    }

    private func remove() {
        guard let itemID else { return }
        var items = HealthShared.recordItems()
        items.removeAll { HealthShared.field($0, "id") == itemID }
        HealthShared.saveRecord(items)
        dismiss()
    }

    var body: some View {
        Form {
            Group {
            Section {
                Picker("Kind", selection: $kind) {
                    ForEach(kindChoices, id: \.self) { choice in
                        Text(choice).tag(choice)
                    }
                }
                TextField("Name", text: $name)
                if HealthShared.isTaken(kind: kind) {
                    TextField("Dose, e.g. 10 mg", text: $dose)
                    Picker("How it is taken", selection: $mode) {
                        Text("Regularly").tag("regular")
                        Text("Only the days I log").tag("logged")
                    }
                }
            }

            Section(header: Text("When")) {
                Toggle(isOn: $hasFrom) { MineLabel("Start date known") }
                if hasFrom {
                    DatePicker("From", selection: $from, displayedComponents: .date)
                }
                Toggle(isOn: $hasTo) { MineLabel("Has ended") }
                if hasTo {
                    DatePicker("Until", selection: $to, displayedComponents: .date)
                }
            }

            Section(header: Text("Note")) {
                TextField("Anything worth remembering", text: $note, axis: .vertical)
            }

            if itemID != nil {
                Section {
                    Button("Remove from the record", role: .destructive) { remove() }
                }
            }
            }
            .listRowBackground(Color.chart)
        }
        .trioSettingsBackground()
        .navigationTitle(itemID == nil ? "New Entry" : "Edit Entry")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !HealthShared.hasRecord)
            }
        }
        .onAppear(perform: load)
    }
}
