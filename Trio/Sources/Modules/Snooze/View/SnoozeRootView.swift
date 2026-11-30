import AudioToolbox
import SwiftUI
import Swinject

extension Snooze {
    struct RootView: BaseView {
        let resolver: Resolver
        @State var state = StateModel()

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        @State private var selectedInterval = 0
        @State private var snoozeDescription = "nothing to see here"

        /// Rise that still alerts during a high snooze (0 = none). Pre-filled from settings.
        @State private var highStep = 50

        private enum Mode {
            case low // a low is in progress: acknowledge and hold, at most 30 minutes
            case high // a high is in progress: quiet highs only, in whole hours
            case general
        }

        private var mode: Mode {
            if state.lowActive { return .low }
            if state.alarm == .high { return .high }
            return .general
        }

        private var pickerTimes: [TimeInterval] {
            switch mode {
            case .low:
                return LowAlertConfig.holdChoices.map { TimeInterval(minutes: Double($0)) }
            case .high:
                return HighAlertConfig.hourChoices.map { TimeInterval(hours: Double($0)) }
            case .general:
                return [
                    TimeInterval(minutes: 20), // 20 minutes
                    TimeInterval(hours: 1), // 1 hour
                    TimeInterval(hours: 3), // 3 hours
                    TimeInterval(hours: 6) // 6 hours
                ]
            }
        }

        private var formatter: DateComponentsFormatter {
            let formatter = DateComponentsFormatter()
            formatter.allowsFractionalUnits = false
            formatter.unitsStyle = .full
            return formatter
        }

        private var dateFormatter: DateFormatter {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            return formatter
        }

        private func formatInterval(_ interval: TimeInterval) -> String {
            formatter.string(from: interval) ?? ""
        }

        func getSnoozeDescription() -> String {
            var snoozeDescription = ""
            var celltext = ""

            switch state.alarm {
            case .high:
                celltext = String(localized: "High Glucose Alarm active", comment: "High Glucose Alarm active")
            case .low:
                celltext = String(localized: "Low Glucose Alarm active", comment: "Low Glucose Alarm active")
            case .none:
                celltext = String(localized: "No Glucose Alarm active", comment: "No Glucose Alarm active")
            }

            if mode == .low {
                return "Low alert in progress. Acknowledging quiets it for the chosen time. "
                    + "A further fall still alerts, and so does staying low without rising."
            } else if mode == .high {
                if state.highQuietUntil > Date() {
                    snoozeDescription = "high alerts quiet until " + dateFormatter.string(from: state.highQuietUntil)
                        + ". Low alerts are not affected."
                } else {
                    snoozeDescription = "high alerts not snoozed. Snoozing here quiets high alerts only."
                }
            } else if state.snoozeUntilDate > Date() {
                snoozeDescription = String(
                    format: String(localized: "snoozing until %@", comment: "snoozing until %@"),
                    dateFormatter.string(from: state.snoozeUntilDate)
                )
            } else {
                snoozeDescription = String(localized: "not snoozing", comment: "not snoozing")
            }

            return [celltext, snoozeDescription].joined(separator: ", ")
        }

        private var snoozeButton: some View {
            VStack(alignment: .leading) {
                Button {
                    let times = pickerTimes
                    let interval = times[min(selectedInterval, times.count - 1)]
                    let snoozeFor = formatInterval(interval)
                    let untilDate = Date() + interval
                    let currentMode = mode
                    let step = highStep

                    Task { @MainActor [weak state] in
                        guard let state = state else { return }
                        switch currentMode {
                        case .low:
                            await state.acknowledgeLow(minutes: Int(interval / 60))
                        case .high:
                            await state.applyHighSnooze(interval, step: step)
                        case .general:
                            await state.applySnooze(interval)
                        }
                        debug(.default, "will snooze for \(snoozeFor) until \(dateFormatter.string(from: untilDate))")
                        snoozeDescription = getSnoozeDescription()
                        state.hideModal()
                    }
                } label: {
                    Text(
                        mode == .low ? "Acknowledge Low" :
                            (mode == .high ? "Snooze High Alerts" : "Click to Snooze Alerts")
                    )
                    .padding()
                }
            }
        }

        private var snoozePicker: some View {
            VStack {
                Picker(selection: $selectedInterval, label: Text("Strength")) {
                    ForEach(Array(pickerTimes.enumerated()), id: \.offset) { index, time in
                        Text(formatInterval(time)).tag(index)
                    }
                }
                .pickerStyle(.wheel)

                if mode == .high {
                    // Both controls apply to this snooze only; the defaults come from settings.
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Still alert on a rise of (mg/dL)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Picker("Step", selection: $highStep) {
                            Text("Off").tag(0)
                            ForEach(HighAlertConfig.stepChoices, id: \.self) { step in
                                Text("\(step)").tag(step)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }
        }

        var body: some View {
            Form {
                Section {
                    Text(snoozeDescription).lineLimit(nil)
                    snoozePicker
                    snoozeButton
                }
            }
            .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme))
            .navigationBarTitle("Snooze Alerts")
            .navigationBarTitleDisplayMode(.automatic)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") {
                        state.hideModal()
                    }
                }
            }
            .onAppear {
                configureView()
                // Start the wheel on the value from settings, not on the shortest choice.
                switch mode {
                case .high:
                    let config = HighAlertConfig.current
                    selectedInterval = max(0, min(config.repeatHours, HighAlertConfig.hourChoices.count) - 1)
                    highStep = config.stepEnabled ? config.step : 0
                case .low:
                    selectedInterval = LowAlertConfig.holdChoices.firstIndex(of: LowAlertConfig.current.holdMinutes) ?? 0
                case .general:
                    break
                }
                snoozeDescription = getSnoozeDescription()
            }
            .onDisappear {
                state.unsubscribe()
            }
        }
    }
}

extension TimeInterval {
    static func seconds(_ seconds: Double) -> TimeInterval {
        seconds
    }

    static func minutes(_ minutes: Double) -> TimeInterval {
        TimeInterval(minutes: minutes)
    }

    static func hours(_ hours: Double) -> TimeInterval {
        TimeInterval(hours: hours)
    }

    init(minutes: Double) {
        // self.init(minutes * 60)
        let m = minutes * 60
        self.init(m)
    }

    init(hours: Double) {
        self.init(minutes: hours * 60)
    }

    var minutes: Double {
        self / 60.0
    }

    var hours: Double {
        minutes / 60.0
    }
}
