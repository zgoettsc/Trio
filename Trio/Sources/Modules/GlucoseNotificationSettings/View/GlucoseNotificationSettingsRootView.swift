import ActivityKit
import Combine
import SwiftUI
import Swinject

extension GlucoseNotificationSettings {
    struct RootView: BaseView {
        let resolver: Resolver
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
        @AppStorage(UnexplainedHighConfig.enabledKey) private var unexplainedHighEnabled: Bool = false
        @AppStorage(HealthLogConfig.itemsKey) private var healthLogItems: String = HealthLogConfig.defaultItems
        @AppStorage(HealthLogConfig.medNameKey) private var healthLogMedName: String = ""
        @AppStorage(HealthLogConfig.medEnabledKey) private var healthLogMedReminder: Bool = false
        @AppStorage(HealthLogConfig.medHourKey) private var healthLogMedHour: Int = 21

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

                if state.glucoseNotificationsOption != GlucoseNotificationsOption.disabled {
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

                    self.lowAndHighGlucoseAlertSection
                    self.highAlertRepeatSection
                    self.lowAlertLevelsSection
                    self.riseCheckSection
                    self.nightAlertSection
                    self.watchFirstSection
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
            .navigationBarTitle("Trio Notifications")
            .navigationBarTitleDisplayMode(.automatic)
            .settingsHighlightScroll()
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

                    Toggle("Alert again on a further rise", isOn: $highStepEnabled)
                    if highStepEnabled {
                        Picker("Step (mg/dL)", selection: $highStepSize) {
                            ForEach(HighAlertConfig.stepChoices, id: \.self) { step in
                                Text("\(step)").tag(step)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Toggle("Alert again after a set time", isOn: $highTimeEnabled)
                    if highTimeEnabled {
                        Picker("Repeat after", selection: $highRepeatHours) {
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

                    Toggle("Use three low alert levels", isOn: $lowLevelsEnabled)
                    if lowLevelsEnabled {
                        Text("After you acknowledge, alert again on a further fall of (mg/dL)")
                            .font(.footnote)
                        Picker("Step (mg/dL)", selection: $lowStep) {
                            ForEach(LowAlertConfig.stepChoices, id: \.self) { step in
                                Text("\(step)").tag(step)
                            }
                        }
                        .pickerStyle(.segmented)

                        Picker("Hold-off after acknowledging or a rescue", selection: $lowHoldMinutes) {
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

                    Toggle("Ask \"Did you eat?\" on an unexplained rise", isOn: $riseCheckEnabled)
                    if riseCheckEnabled {
                        Picker("How readily it asks", selection: $riseCheckSensitivity) {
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

                    Toggle("Only critical alerts at night", isOn: $nightEnabled)
                    if nightEnabled {
                        Picker("Night starts", selection: $nightStartHour) {
                            ForEach(0 ..< 24, id: \.self) { hour in
                                Text(hourLabel(hour)).tag(hour)
                            }
                        }
                        .pickerStyle(.menu)
                        Picker("Night ends", selection: $nightEndHour) {
                            ForEach(0 ..< 24, id: \.self) { hour in
                                Text(hourLabel(hour)).tag(hour)
                            }
                        }
                        .pickerStyle(.menu)

                        Text(
                            "At night a low alerts only below \(NightConfig.lowLine) mg/dL, and only while still falling or not recovering after 15 minutes. A high alerts only after \(NightConfig.highHours) hours above \(NightConfig.highLine). Allow Trio through your Sleep Focus so these reach you. Night rules for lows need the three low levels to be on."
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
                    Text("Delivery, Sounds and Pod").font(.headline)

                    Toggle("Send alerts to Trio Log first", isOn: $watchFirst)
                    Toggle("Own sound per alert level", isOn: $alertSoundsEnabled)
                    Toggle("Remind me to change the pod before bed", isOn: $podRemindersEnabled)
                    Text(
                        "High and low alerts go to the Trio Log watch app first. If the app is open it shows the alert and the phone stays quiet. If it does not answer within 10 seconds, the phone notification goes out as usual. Sounds: level 2 lows, level 3 lows and highs each have their own. Pod: if the pod's final stop (expiry plus the 8-hour grace period) falls in your night hours, you are reminded at noon, at 6 pm and an hour before night starts."
                    )
                    .lineLimit(nil)
                    .font(.footnote)
                    .foregroundColor(.secondary)

                    Group {
                        Text("Check-ins").font(.headline).padding(.top)
                        Toggle("Ask if an override with no end time is still needed", isOn: $overrideReminderEnabled)
                        Stepper("After \(overrideReminderHours) hours", value: $overrideReminderHours, in: 1 ... 24)
                        Toggle("Ask about a long high with nothing logged", isOn: $unexplainedHighEnabled)
                        Text(
                            "Still on: one prompt per override, with a Turn it off button on the phone and the usual 3-second hold on the watch. Long high: one question when glucose has been above 200 for 90 minutes with no carbs, label or rescue logged in the last 3 hours. Both are questions; neither changes anything by itself."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    }

                    Group {
                        Text("Health log on the watch").font(.headline).padding(.top)
                        TextField("Buttons, separated by commas", text: $healthLogItems)
                        TextField("Medication to log (optional)", text: $healthLogMedName)
                        Toggle("Remind me if it is not logged", isOn: $healthLogMedReminder)
                        Stepper(
                            "Remind at \(healthLogMedHour == 0 ? 12 : (healthLogMedHour > 12 ? healthLogMedHour - 12 : healthLogMedHour)) \(healthLogMedHour < 12 ? "am" : "pm")",
                            value: $healthLogMedHour,
                            in: 0 ... 23
                        )
                        Text(
                            "The Trio Log watch app gets a Health log menu with these buttons. A press is a record only: it is uploaded for the dashboard and changes nothing in dosing. If a medication is named and the reminder is on, the watch asks once a day at that hour unless today's dose is already logged."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical)
            }.listRowBackground(Color.chart)
        }

        var lowAndHighGlucoseAlertSection: some View {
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
                        Text(
                            "Sets the lower and upper limit for glucose alarms."
                        )
                        .lineLimit(nil)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        Spacer()
                        Button(
                            action: {
                                hintLabel = String(localized: "Low and High Glucose Alarm Limits")
                                selectedVerboseHint =
                                    AnyView(VStack(alignment: .leading, spacing: 10) {
                                        let low: Decimal = 70
                                        let high: Decimal = 180
                                        let labelLow = (state.units == .mgdL ? low.description : low.formattedAsMmolL) + " " +
                                            state.units.rawValue
                                        let labelHigh = (state.units == .mgdL ? high.description : high.formattedAsMmolL) + " " +
                                            state.units.rawValue
                                        Text("Low Default: " + labelLow).bold()
                                        Text("High Default: " + labelHigh).bold()
                                        VStack(alignment: .leading, spacing: 10) {
                                            Text(
                                                "These two settings determine the range outside of which you will be notified via push notifications."
                                            )
                                            Text(
                                                "If your CGM readings are below the Low value or above the High value, you will receive a glucose alarm."
                                            )
                                        }
                                    })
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

