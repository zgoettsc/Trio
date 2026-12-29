import CoreData
import SpriteKit
import SwiftDate
import SwiftUI
import Swinject

struct TimePicker: Identifiable {
    var active: Bool
    let hours: Int16
    var id: String { hours.description }
}

extension Home {
    struct RootView: BaseView {
        let resolver: Resolver
        let safeAreaSize: CGFloat = 0.08

        @Environment(\.managedObjectContext) var moc
        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        @State var state = StateModel()

        @State var settingsPath = NavigationPath()
        @State var settingsSearchHighlight = SettingsSearchHighlight()
        @State var isStatusPopupPresented = false
        @State var showCancelAlert = false
        @State var showCancelConfirmDialog = false
        @State var isConfirmStopOverrideShown = false
        @State var isConfirmStopOverridePresented = false
        @State var isConfirmStopTempTargetShown = false
        @State var isMenuPresented = false
        @State var liveCarbsSheetSuggestion: PendingLiveCarbsSuggestion?
        @State var showTreatments = false
        @State var selectedTab: Int = 0
        @State var showPumpSelection: Bool = false
        @State var showCGMSelection: Bool = false
        @State var notificationsDisabled = false
        // Why High/Low Banner State
        @State var isWhyHighLowBannerDismissed = false
        @State var showWhyHighLowAnalysis = false
        @StateObject var aiInsightsState = AIInsightsConfig.StateModel()
        @State var timeButtons: [TimePicker] = [
            TimePicker(active: false, hours: 4),
            TimePicker(active: false, hours: 6),
            TimePicker(active: false, hours: 12),
            TimePicker(active: false, hours: 24)
        ]

        @FetchRequest(fetchRequest: OverrideStored.fetch(
            NSPredicate.lastActiveOverride,
            ascending: false,
            fetchLimit: 1
        )) var latestOverride: FetchedResults<OverrideStored>

        @FetchRequest(fetchRequest: TempTargetStored.fetch(
            NSPredicate.lastActiveTempTarget,
            ascending: false,
            fetchLimit: 1
        )) var latestTempTarget: FetchedResults<TempTargetStored>

        @FetchRequest(fetchRequest: PhysioTestStored.fetch(
            NSPredicate(format: "endDate == nil AND startDate != nil"),
            ascending: false,
            fetchLimit: 1
        )) var activePhysioTest: FetchedResults<PhysioTestStored>

        @State var showPhysioTestStopConfirm = false

        var bolusProgressFormatter: NumberFormatter {
            let fractionDigits: Int = switch state.settingsManager.preferences.bolusIncrement {
            case 0.1: 1
            case 0.025: 3
            default: 2
            }

            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.minimum = 0
            formatter.maximumFractionDigits = fractionDigits
            formatter.minimumFractionDigits = fractionDigits
            formatter.allowsFloats = true
            formatter.roundingIncrement = Double(state.settingsManager.preferences.bolusIncrement) as NSNumber
            return formatter
        }

        private var fetchedTargetFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            if state.units == .mmolL {
                formatter.maximumFractionDigits = 1
            } else { formatter.maximumFractionDigits = 0 }
            return formatter
        }

        private var historySFSymbol: String {
            if #available(iOS 17.0, *) {
                return "book.pages"
            } else {
                return "book"
            }
        }

        // MARK: - Why High/Low Banner

        /// Determines if the Why High/Low banner should be shown
        private var shouldShowWhyHighLowBanner: Bool {
            guard !isWhyHighLowBannerDismissed,
                  AIInsightsConfig.Config.isAPIKeyConfigured,
                  let latestGlucose = state.latestTwoGlucoseValues.first
            else { return false }

            let bg = Decimal(latestGlucose.glucose)
            let highThreshold = aiInsightsState.whlHighThreshold
            let lowThreshold = aiInsightsState.whlLowThreshold

            return bg > highThreshold || bg < lowThreshold
        }

        /// Whether the current glucose is high (vs low)
        private var isGlucoseHigh: Bool {
            guard let latestGlucose = state.latestTwoGlucoseValues.first
            else { return true }

            return Decimal(latestGlucose.glucose) > aiInsightsState.whlHighThreshold
        }

        /// Current glucose value
        private var currentBGValue: Decimal {
            guard let latestGlucose = state.latestTwoGlucoseValues.first else { return 0 }
            return Decimal(latestGlucose.glucose)
        }

        /// Current glucose trend as a string
        private var currentBGTrend: String {
            guard let direction = state.latestTwoGlucoseValues.first?.directionEnum else {
                return "unknown"
            }
            switch direction {
            case .doubleUp, .tripleUp:
                return "rising rapidly"
            case .singleUp:
                return "rising"
            case .fortyFiveUp:
                return "rising slightly"
            case .flat:
                return "stable"
            case .fortyFiveDown:
                return "falling slightly"
            case .singleDown:
                return "falling"
            case .doubleDown, .tripleDown:
                return "falling rapidly"
            default:
                return "unknown"
            }
        }

        /// Current IOB value
        private var currentIOB: Decimal {
            state.enactedAndNonEnactedDeterminations.first?.iob?.decimalValue ?? 0
        }

        /// Current COB value
        private var currentCOB: Int {
            Int(state.enactedAndNonEnactedDeterminations.first?.cob ?? 0)
        }

        @ViewBuilder private var whyHighLowBanner: some View {
            if shouldShowWhyHighLowBanner {
                WhyHighLowBannerView(
                    currentBG: currentBGValue,
                    bgTrend: currentBGTrend,
                    currentIOB: currentIOB,
                    currentCOB: currentCOB,
                    isHigh: isGlucoseHigh,
                    units: state.units.rawValue,
                    onAnalyze: {
                        showWhyHighLowAnalysis = true
                    },
                    onDismiss: {
                        withAnimation {
                            isWhyHighLowBannerDismissed = true
                        }
                    }
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }

        @ViewBuilder private var physioTestBanner: some View {
            if let test = activePhysioTest.first {
                let testType = PhysioTesting.TestType(rawValue: test.testType ?? "") ?? .pureCarbs
                let elapsed = Int(Date().timeIntervalSince(test.startDate ?? Date()) / 60)
                PhysioTesting.BannerView(
                    testType: testType,
                    phase: .active,
                    elapsedMinutes: elapsed,
                    currentGlucose: 0,
                    baselineGlucose: test.baselineGlucose,
                    onStop: {
                        showPhysioTestStopConfirm = true
                    }
                )
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .confirmationDialog(
                    "End Physio Test?",
                    isPresented: $showPhysioTestStopConfirm,
                    titleVisibility: .visible
                ) {
                    Button("End Test (Save Results)", role: .none) {
                        endPhysioTest(test, cancelled: false)
                    }
                    Button("Cancel Test (Discard)", role: .destructive) {
                        endPhysioTest(test, cancelled: true)
                    }
                } message: {
                    Text("This will resume full automation (SMBs and temp basals).")
                }
            }
        }

        private func endPhysioTest(_ test: PhysioTestStored, cancelled: Bool) {
            moc.perform {
                test.endDate = Date()
                test.isComplete = !cancelled
                try? moc.save()
            }

            // Disable the Physio Test Mode override and resume full automation
            Task {
                await disablePhysioTestOverride()
            }
        }

        private func disablePhysioTestOverride() async {
            do {
                let ids = try await state.overrideStorage.loadLatestOverrideConfigurations(fetchLimit: 1)
                await moc.perform {
                    for id in ids {
                        if let override = try? self.moc.existingObject(with: id) as? OverrideStored,
                           override.name == "Physio Test Mode"
                        {
                            let runEntry = OverrideRunStored(context: self.moc)
                            runEntry.id = UUID()
                            runEntry.name = override.name
                            runEntry.startDate = override.date ?? .distantPast
                            runEntry.endDate = Date()
                            runEntry.target = override.target
                            runEntry.override = override
                            runEntry.isUploadedToNS = true

                            override.enabled = false
                        }
                    }
                    if self.moc.hasChanges {
                        try? self.moc.save()
                    }
                }
                try await state.apsManager.determineBasalSync()
            } catch {
                debugPrint("Failed to disable physio test override: \(error)")
            }
        }

        @ViewBuilder func pumpTimezoneView(_ badgeImage: UIImage, _ badgeColor: Color) -> some View {
            HStack {
                Image(uiImage: badgeImage.withRenderingMode(.alwaysTemplate))
                    .font(.system(size: 14))
                    .colorMultiply(badgeColor)
                Text(String(localized: "Time Change Detected", comment: ""))
                    .bold()
                    .font(.system(size: 14))
                    .foregroundStyle(badgeColor)
            }
            .onTapGesture {
                if state.pumpDisplayState != nil {
                    // sends user to pump settings
                    state.shouldDisplayPumpSetupSheet.toggle()
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 5)
            .padding(.horizontal, 10)
            .overlay(
                Capsule()
                    .stroke(badgeColor.opacity(0.4), lineWidth: 2)
            )
        }

        var cgmSelectionButtons: some View {
            ForEach(cgmOptions, id: \.name) { option in
                if let cgm = state.listOfCGM.first(where: option.predicate) {
                    Button(option.name) {
                        state.addCGM(cgm: cgm)
                    }
                }
            }
        }

        var glucoseView: some View {
            CurrentGlucoseView(
                timerDate: state.timerDate,
                units: state.units,
                alarm: state.alarm,
                lowGlucose: state.lowGlucose,
                highGlucose: state.highGlucose,
                cgmAvailable: state.cgmAvailable,
                currentGlucoseTarget: state.currentGlucoseTarget,
                glucoseColorScheme: state.glucoseColorScheme,
                glucose: state.latestTwoGlucoseValues
            ).scaleEffect(0.9)
                .onTapGesture {
                    if !state.cgmAvailable {
                        showCGMSelection.toggle()
                    } else {
                        state.shouldDisplayCGMSetupSheet.toggle()
                    }
                }
                .onLongPressGesture {
                    let impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
                    impactHeavy.impactOccurred()
                    state.showModal(for: .snooze)
                }
        }

        var pumpView: some View {
            PumpView(
                reservoir: state.reservoir,
                name: state.pumpName,
                expiresAtDate: state.pumpExpiresAtDate,
                activatedAtDate: state.pumpActivatedAtDate,
                timerDate: state.timerDate,
                pumpStatusHighlightMessage: state.pumpStatusHighlightMessage,
                battery: state.batteryFromPersistence
            )
            .onTapGesture {
                if state.pumpDisplayState == nil {
                    // shows user confirmation dialog with pump model choices, then proceeds to setup
                    showPumpSelection.toggle()
                } else {
                    // sends user to pump settings
                    state.shouldDisplayPumpSetupSheet.toggle()
                }
            }
        }

        var basalString: String? {
            var rate: NSNumber = 0
            var manualBasalString = ""

            guard let apsManager = state.apsManager else {
                return nil
            }

            if apsManager.isScheduledBasal == true {
                guard let scheduledRate = scheduledBasalDeliveryRate(at: Date()) else {
                    return nil
                }
                rate = scheduledRate
            } else {
                guard let lastTempBasal = state.tempBasals.last?.tempBasal, let tempRate = lastTempBasal.rate else {
                    return nil
                }
                if apsManager.isManualTempBasal {
                    manualBasalString = String(
                        localized: " - Manual Basal ⚠️",
                        comment: "Manual Temp basal"
                    )
                }
                rate = tempRate
            }

            let rateString = Formatter.decimalFormatterWithThreeFractionDigits.string(from: rate) ?? "0"
            return rateString + String(localized: " U/hr", comment: "Unit per hour with space") +
                manualBasalString
        }

        // Returns the scheduled basal rate for the current time based on the saved basal scheduled.
        // Would be better if in the future BasalDeliveryStatus could be updated to include this info.
        func scheduledBasalDeliveryRate(at when: Date) -> NSNumber? {
            let calendar = Calendar(identifier: .gregorian)
            // calendar.timeZone = timeZone /// should come from pumpManager in case it's different!

            let hours = calendar.component(.hour, from: when)
            let minutes = calendar.component(.minute, from: when)
            let totalMinutes = hours * 60 + minutes

            if let rate = findBasalRateForOffset(for: totalMinutes, in: state.basalProfile) {
                return NSDecimalNumber(decimal: rate)
            }
            return nil
        }

        var overrideString: String? {
            guard let latestOverride = latestOverride.first else {
                return nil
            }

            guard let settingsManager = state.settingsManager else {
                return nil
            }

            let percent = latestOverride.percentage
            let percentString = percent == 100 ? "" : "\(percent.formatted(.number)) %"

            let unit = state.units
            var target = (latestOverride.target ?? 0) as Decimal
            target = unit == .mmolL ? target.asMmolL : target

            var targetString = target == 0 ? "" : (fetchedTargetFormatter.string(from: target as NSNumber) ?? "") + " " + unit
                .rawValue
            if tempTargetString != nil {
                targetString = ""
            }

            let duration = latestOverride.duration ?? 0
            let addedMinutes = Int(truncating: duration)
            let date = latestOverride.date ?? Date()
            let newDuration = max(
                Decimal(Date().distance(to: date.addingTimeInterval(addedMinutes.minutes.timeInterval)).minutes),
                0
            )
            let indefinite = latestOverride.indefinite
            var durationString = ""

            if !indefinite {
                if newDuration >= 1 {
                    durationString = formatHrMin(Int(newDuration))
                } else if newDuration > 0 {
                    durationString = "\(Int(newDuration * 60)) s"

                } else {
                    /// Do not show the Override anymore
                    Task {
                        guard let objectID = self.latestOverride.first?.objectID else { return }
                        await state.cancelOverride(withID: objectID)
                    }
                }
            }

            let smbScheduleString = latestOverride
                .smbIsScheduledOff && ((latestOverride.start?.stringValue ?? "") != (latestOverride.end?.stringValue ?? ""))
                ? " \(formatTimeRange(start: latestOverride.start?.stringValue, end: latestOverride.end?.stringValue))"
                : ""

            let smbToggleString = latestOverride.smbIsOff || latestOverride
                .smbIsScheduledOff ? String(localized: "SMBs Off\(smbScheduleString)") : ""

            var smbMinuteString: String = ""
            var uamMinuteString: String = ""

            if !latestOverride.smbIsOff, latestOverride.advancedSettings {
                if let smbMinutes = latestOverride.smbMinutes,
                   smbMinutes.decimalValue != settingsManager.preferences.maxSMBBasalMinutes
                {
                    smbMinuteString = "SMB\u{00A0}\(smbMinutes)\u{00A0}" +
                        String(localized: "m", comment: "Abbreviation for Minutes")
                }

                if let uamMinutes = latestOverride.uamMinutes,
                   uamMinutes.decimalValue != settingsManager.preferences.maxUAMSMBBasalMinutes
                {
                    uamMinuteString = "UAM\u{00A0}\(uamMinutes)\u{00A0}" +
                        String(localized: "m", comment: "Abbreviation for Minutes")
                }
            }

            let components = [durationString, percentString, targetString, smbToggleString, smbMinuteString, uamMinuteString]
                .filter { !$0.isEmpty }
            return components.isEmpty ? nil : components.joined(separator: ", ")
        }

        var tempTargetString: String? {
            guard let latestTempTarget = latestTempTarget.first else {
                return nil
            }
            let duration = latestTempTarget.duration
            let addedMinutes = Int(truncating: duration ?? 0)
            let date = latestTempTarget.date ?? Date()
            let newDuration = max(
                Decimal(Date().distance(to: date.addingTimeInterval(addedMinutes.minutes.timeInterval)).minutes),
                0
            )
            var durationString = ""
            var percentageString = ""
            var target = (latestTempTarget.target ?? 100) as Decimal
            // Use TempTargetCalculations to get effective HBT (handles both custom and auto-adjusted standard TT)
            let effectiveHBT = TempTargetCalculations.computeEffectiveHBT(
                tempTargetHalfBasalTarget: latestTempTarget.halfBasalTarget?.decimalValue,
                settingHalfBasalTarget: state.settingHalfBasalTarget,
                target: target,
                autosensMax: state.autosensMax
            ) ?? state.settingHalfBasalTarget
            var showPercentage = false
            if target > 100, state.isExerciseModeActive || state.highTTraisesSens { showPercentage = true }
            if target < 100, state.lowTTlowersSens, state.autosensMax > 1 { showPercentage = true }
            if showPercentage {
                percentageString =
                    " \(Int(TempTargetCalculations.computeAdjustedPercentage(halfBasalTarget: effectiveHBT, target: target, autosensMax: state.autosensMax)))%"
            }
            target = state.units == .mmolL ? target.asMmolL : target
            let targetString = target == 0 ? "" : (fetchedTargetFormatter.string(from: target as NSNumber) ?? "") + " " +
                state.units.rawValue + percentageString

            if newDuration >= 1 {
                durationString =
                    "\(newDuration.formatted(.number.grouping(.never).rounded().precision(.fractionLength(0)))) min"
            } else if newDuration > 0 {
                durationString =
                    "\((newDuration * 60).formatted(.number.grouping(.never).rounded().precision(.fractionLength(0)))) s"
            } else {
                /// Do not show the Temp Target anymore
                Task {
                    guard let objectID = self.latestTempTarget.first?.objectID else { return }
                    await state.cancelTempTarget(withID: objectID)
                }
            }

            let components = [targetString, durationString].filter { !$0.isEmpty }
            return components.isEmpty ? nil : components.joined(separator: ", ")
        }

        var timeIntervalButtons: some View {
            let buttonColor = (colorScheme == .dark ? Color.white : Color.black).opacity(0.8)

            return HStack(alignment: .center) {
                ForEach(timeButtons) { button in
                    Button(action: {
                        state.hours = button.hours
                    }) {
                        Group {
                            if button.active {
                                Text(
                                    button.hours.description + "\u{00A0}" +
                                        String(localized: "h", comment: "h")
                                )
                            } else {
                                Text(button.hours.description)
                            }
                        }
                        .font(.footnote)
                        .fontWeight(button.active ? .semibold : .regular)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 10)
                        .foregroundColor(
                            button
                                .active ? (colorScheme == .dark ? Color.bgDarkerDarkBlue : Color.white) : buttonColor
                        )
                        .background(button.active ? buttonColor.opacity(colorScheme == .dark ? 1 : 0.8) : Color.clear)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(button.active ? buttonColor.opacity(0.4) : Color.clear, lineWidth: 2)
                        )
                    }
                }
            }
        }

        var statsIconString: String {
            if #available(iOS 18, *) {
                return "chart.line.text.clipboard"
            } else {
                return "list.clipboard"
            }
        }

        @ViewBuilder private func tappableButton(
            buttonColor: Color,
            label: String,
            iconString: String,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: {
                action()
            }) {
                HStack {
                    Image(systemName: iconString)
                    Text(label)
                }
                .font(.footnote)
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
                .foregroundStyle(buttonColor)
                .overlay(
                    Capsule()
                        .stroke(buttonColor.opacity(0.4), lineWidth: 2)
                )
            }
        }

        /// How much of the screen height the chart gives up, so the bottom card (bolus progress or
        /// adjustments) is never under the tab bar: the notifications banner, and each running meal's
        /// strip above the chart (owner, 2026-12-18: the Bolusing card was cut off during a meal).
        func chartShrink() -> CGFloat {
            var shrink: CGFloat = notificationsDisabled ? safeAreaSize : 0
            if PlanConfig.enabled {
                let strips = PlanStore.shared.snapshot.plans.filter(\.showsStrip).count
                shrink += 0.10 * CGFloat(min(strips, 2))
            }
            return min(shrink, 0.16)
        }

        @ViewBuilder func mainChart(geo: GeometryProxy) -> some View {
            ZStack {
                MainChartView(
                    geo: geo,
                    safeAreaSize: chartShrink(),
                    units: state.units,
                    hours: state.filteredHours,
                    highGlucose: state.highGlucose,
                    lowGlucose: state.lowGlucose,
                    currentGlucoseTarget: state.currentGlucoseTarget,
                    glucoseColorScheme: state.glucoseColorScheme,
                    screenHours: state.hours,
                    displayXgridLines: state.displayXgridLines,
                    displayYgridLines: state.displayYgridLines,
                    thresholdLines: state.thresholdLines,
                    state: state
                )
            }
            .padding(.bottom, UIDevice.adjustPadding(min: 0, max: nil))
        }

        func highlightButtons() {
            for i in 0 ..< timeButtons.count {
                timeButtons[i].active = timeButtons[i].hours == state.hours
            }
        }

        @ViewBuilder func rightHeaderPanel(_: GeometryProxy) -> some View {
            VStack(alignment: .leading, spacing: 20) {
                /// Loop view at bottomLeading
                LoopView(
                    closedLoop: state.closedLoop,
                    timerDate: state.timerDate,
                    isLooping: state.isLooping,
                    lastLoopDate: state.lastLoopDate,
                    manualTempBasal: state.manualTempBasal,
                    determination: state.determinationsFromPersistence
                )
                .onTapGesture {
                    state.isLoopStatusPresented = true
                }
                .onLongPressGesture {
                    let impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
                    impactHeavy.impactOccurred()
                    state.runLoop()
                }
                /// eventualBG string at bottomTrailing

                if let eventualBG = state.enactedAndNonEnactedDeterminations.first?.eventualBG {
                    let eventualGlucose = eventualBG as Decimal
                    HStack {
                        Image(systemName: "arrow.right.circle")
                            .font(.callout)
                            .fontWeight(.bold)

                        Text(state.units == .mgdL ? eventualGlucose.description : eventualGlucose.formattedAsMmolL)
                            .font(.callout)
                            .fontWeight(.bold)
                            .fontDesign(.rounded)
                    }
                    // aligns the evBG icon exactly with the first pixel of loop status icon
                    .padding(.leading, 12)
                } else {
                    HStack {
                        Image(systemName: "arrow.right.circle")
                            .font(.callout).fontWeight(.bold)
                        Text("--")
                            .font(.callout).fontWeight(.bold).fontDesign(.rounded)
                    }
                }
            }
        }

        @ViewBuilder func mealPanel(_: GeometryProxy) -> some View {
            HStack {
                HStack {
                    Image(systemName: "syringe.fill")
                        .font(.callout)
                        .foregroundColor(Color.insulin)
                    Text(
                        (
                            Formatter.decimalFormatterWithTwoFractionDigits
                                .string(from: state.currentIOB as NSNumber) ?? "0"
                        ) +
                            String(localized: " U", comment: "Insulin unit")
                    )
                    .font(.callout).fontWeight(.bold).fontDesign(.rounded)
                }

                Spacer()

                HStack {
                    Image(systemName: "fork.knife")
                        .font(.callout)
                        .foregroundColor(.loopYellow)
                    Text(
                        (
                            Formatter.decimalFormatterWithTwoFractionDigits.string(
                                from: NSNumber(value: state.enactedAndNonEnactedDeterminations.first?.cob ?? 0)
                            ) ?? "0"
                        ) +
                            String(localized: " g", comment: "gram of carbs")
                    )
                    .font(.callout).fontWeight(.bold).fontDesign(.rounded)
                }

                Spacer()

                if state.maxIOB == 0.0 {
                    HStack {
                        Image(systemName: "exclamationmark.circle.fill")
                        Text("MaxIOB: 0 U")
                    }.bold()
                        .foregroundStyle(Color.red)
                        .font(.callout)
                } else {
                    HStack {
                        /// Only display the insulin delivery rate info if the pump is not
                        /// suspended and is available (e.g., pod is paired & not faulted).
                        let pumpAvailable = state.apsManager.isScheduledBasal != nil
                        if !state.apsManager.isSuspended && pumpAvailable {
                            Image(systemName: "drop.circle")
                                .font(.callout)
                                .foregroundColor(.insulinTintColor)
                            if let basalString = self.basalString {
                                /// Adjust opacity when displaying a scheduled basal rate
                                let opacity = state.apsManager?.isScheduledBasal == true ? 0.6 : 1.0
                                if basalString.count > 5 {
                                    Text(basalString)
                                        .font(.callout).fontWeight(.bold).fontDesign(.rounded)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                        .truncationMode(.tail)
                                        .allowsTightening(true)
                                        .opacity(opacity)
                                } else {
                                    // Short strings can just display normally
                                    Text(basalString)
                                        .font(.callout).fontWeight(.bold).fontDesign(.rounded)
                                        .opacity(opacity)
                                }
                            } else {
                                Text("No Data")
                                    .font(.callout).fontWeight(.bold).fontDesign(.rounded)
                            }
                        }
                    }
                }
            }.padding(.horizontal)
        }

        @ViewBuilder func adjustmentsOverrideView(_ overrideString: String) -> some View {
            Group {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.title2)
                    .foregroundStyle(Color.primary, Color.purple)
                VStack(alignment: .leading) {
                    Text(latestOverride.first?.name ?? String(localized: "Custom Override"))
                        .font(.subheadline)
                        .frame(alignment: .leading)

                    Text(overrideString)
                        .font(.caption)
                }
            }
            .onTapGesture {
                selectedTab = 2
            }
        }

        @ViewBuilder func adjustmentsTempTargetView(_ tempTargetString: String) -> some View {
            Group {
                Image(systemName: "target")
                    .font(.title2)
                    .foregroundStyle(Color.loopGreen)
                VStack(alignment: .leading) {
                    Text(latestTempTarget.first?.name ?? String(localized: "Temp Target"))
                        .font(.subheadline)
                    Text(tempTargetString)
                        .font(.caption)
                }
            }
            .onTapGesture {
                selectedTab = 2
            }
        }

        @ViewBuilder func adjustmentsCancelView(_ cancelAction: @escaping () -> Void) -> some View {
            Image(systemName: "xmark.app")
                .font(.title)
                .onTapGesture {
                    cancelAction()
                }
        }

        @ViewBuilder func adjustmentsCancelTempTargetView() -> some View {
            Image(systemName: "xmark.app")
                .font(.title)
                .confirmationDialog(
                    "Stop the Temp Target \"\(latestTempTarget.first?.name ?? "")\"?",
                    isPresented: $isConfirmStopTempTargetShown,
                    titleVisibility: .visible
                ) {
                    Button("Stop", role: .destructive) {
                        Task {
                            guard let objectID = latestTempTarget.first?.objectID else { return }
                            await state.cancelTempTarget(withID: objectID)
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .padding(.trailing, 8)
                .onTapGesture {
                    if !latestTempTarget.isEmpty {
                        isConfirmStopTempTargetShown = true
                    }
                }
        }

        @ViewBuilder func adjustmentsCancelOverrideView() -> some View {
            Image(systemName: "xmark.app")
                .font(.title)
                .confirmationDialog(
                    "Stop the Override \"\(latestOverride.first?.name ?? "")\"?",
                    isPresented: $isConfirmStopOverridePresented,
                    titleVisibility: .visible
                ) {
                    Button("Stop", role: .destructive) {
                        Task {
                            guard let objectID = latestOverride.first?.objectID else { return }
                            await state.cancelOverride(withID: objectID)
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .padding(.trailing, 8)
                .onTapGesture {
                    if !latestOverride.isEmpty {
                        isConfirmStopOverridePresented = true
                    }
                }
        }

        @ViewBuilder func noActiveAdjustmentsView() -> some View {
            Group {
                VStack {
                    Text("No Active Adjustment")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Profile at 100 %")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.leading, 10)

                Spacer()

                /// to ensure the same position....
                Image(systemName: "xmark.app")
                    .font(.title)
                    // clear color for the icon
                    .foregroundStyle(Color.clear)
            }.onTapGesture {
                selectedTab = 2
            }
        }

        /// Informational banner surfacing that the meal ran bigger than the
        /// logged carbs implied. Tap opens a sheet with the details; the
        /// sheet's primary action is "Got it" (log for calibration).
        /// Correction actions (add / edit carbs) are still available in the
        /// sheet as secondary options but are no longer the CTA — the
        /// original red "add carbs now" prompt was actively dangerous when
        /// it fired late while BG was already falling.
        @ViewBuilder func liveCarbsBanner() -> some View {
            if let suggestion = state.pendingLiveCarbsSuggestion {
                Button {
                    liveCarbsSheetSuggestion = suggestion
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Meal ran bigger than logged")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(.white)
                            Text("≈ +\(Int(suggestion.suggestedExtra.rounded())) g. Tap for details.")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background {
                        RoundedRectangle(cornerRadius: 15)
                            .fill(Color.blue.opacity(colorScheme == .dark ? 0.7 : 0.85))
                    }
                    .padding(.horizontal, 10)
                }
                .buttonStyle(.plain)
            }
        }

        /// Eating-mode banner — mirrors the Live Activity pill but on the Home screen.
        /// Hidden when no window is active. The countdown is rendered with
        /// `Text(timerInterval:countsDown:)`, which self-ticks via the system and does NOT
        /// re-evaluate this closure. A single `.task(id:)` waits until expiry to flip
        /// visibility — there is no per-second polling, so this banner has no idle cost.
        @ViewBuilder func mealWindowBanner() -> some View {
            if state.isMealWindowActive {
                let expiresAt = state.mealWindowExpiresAt
                HStack(spacing: 8) {
                    Image(systemName: "fork.knife")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Eating Mode")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.white)
                        Text(timerInterval: Date() ... expiresAt, countsDown: true)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    if state.mealWindowCarbsConfirmed {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.85))
                    } else if state.mealWindowEstimatedCarbs > 0 {
                        Text("~\(NSDecimalNumber(decimal: state.mealWindowEstimatedCarbs).intValue) g")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer(minLength: 0)
                    Button {
                        Task { await state.cancelMealWindow() }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("End eating mode"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 15)
                        .fill(Color.orange.opacity(colorScheme == .dark ? 0.7 : 0.85))
                }
                .padding(.horizontal, 10)
                .task(id: expiresAt) {
                    // Sleep exactly until expiry then refresh state so visibility flips
                    // without polling. If the user cancels first, the task is invalidated
                    // because the view rebuilds with isMealWindowActive=false.
                    let delay = expiresAt.timeIntervalSinceNow
                    guard delay > 0 else {
                        state.refreshMealWindowState()
                        return
                    }
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    state.refreshMealWindowState()
                }
            }
        }

        @ViewBuilder func adjustmentView(geo: GeometryProxy) -> some View {
//            let background = colorScheme == .dark ? Material.ultraThinMaterial.opacity(0.5) : Color.black.opacity(0.2)

            ZStack {
                /// rectangle as background
                RoundedRectangle(cornerRadius: 15)
                    .fill(
                        (overrideString != nil || tempTargetString != nil) ?
                            (
                                colorScheme == .dark ?
                                    Color(red: 0.03921568627, green: 0.133333333, blue: 0.2156862745) :
                                    Color.insulin.opacity(0.1)
                            ) : Color.clear // Use clear and add the Material in the background
                    )
                    .background(colorScheme == .dark ? Color.chart.opacity(0.25) : Color.black.opacity(0.075))
                    .clipShape(RoundedRectangle(cornerRadius: 15))
                    .frame(height: geo.size.height * 0.08)
                    .shadow(
                        color: (overrideString != nil || tempTargetString != nil) ?
                            (
                                colorScheme == .dark ? Color(red: 0.02745098039, green: 0.1098039216, blue: 0.1411764706) :
                                    Color.black.opacity(0.33)
                            ) : Color.clear,
                        radius: 3
                    )
                HStack {
                    if let overrideString = overrideString, let tempTargetString = tempTargetString {
                        HStack {
                            adjustmentsOverrideView(overrideString)

                            Spacer()

                            Divider()
                                .frame(height: geo.size.height * 0.05)
                                .padding(.horizontal, 2)

                            adjustmentsTempTargetView(tempTargetString)

                            Spacer()

                            adjustmentsCancelView({
                                if !latestTempTarget.isEmpty, !latestOverride.isEmpty {
                                    showCancelConfirmDialog = true
                                } else if !latestOverride.isEmpty {
                                    showCancelAlert = true
                                } else if !latestTempTarget.isEmpty {
                                    showCancelAlert = true
                                }
                            })
                        }
                    } else if let overrideString = overrideString {
                        adjustmentsOverrideView(overrideString)
                        Spacer()
                        adjustmentsCancelOverrideView()

                    } else if let tempTargetString = tempTargetString {
                        HStack {
                            adjustmentsTempTargetView(tempTargetString)
                            Spacer()
                            adjustmentsCancelTempTargetView()
                        }
                    } else {
                        noActiveAdjustmentsView()
                    }
                }.padding(.horizontal, 10)
                    .confirmationDialog("Adjustment to Stop", isPresented: $showCancelConfirmDialog) {
                        Button("Stop Override", role: .destructive) {
                            Task {
                                guard let objectID = latestOverride.first?.objectID else { return }
                                await state.cancelOverride(withID: objectID)
                            }
                        }
                        Button("Stop Temp Target", role: .destructive) {
                            Task {
                                guard let objectID = latestTempTarget.first?.objectID else { return }
                                await state.cancelTempTarget(withID: objectID)
                            }
                        }
                        Button("Stop All Adjustments", role: .destructive) {
                            Task {
                                guard let overrideObjectID = latestOverride.first?.objectID else { return }
                                await state.cancelOverride(withID: overrideObjectID)

                                guard let tempTargetObjectID = latestTempTarget.first?.objectID else { return }
                                await state.cancelTempTarget(withID: tempTargetObjectID)
                            }
                        }
                    } message: {
                        Text("Select Adjustment")
                    }
            }.padding(.horizontal, 10).padding(.bottom, UIDevice.adjustPadding(min: nil, max: 10))
        }

        @ViewBuilder func bolusView(geo: GeometryProxy, _ progress: Decimal) -> some View {
            /// ensure that state.lastPumpBolus has a value, i.e. there is a last bolus done by the pump and not an external bolus
            /// - TRUE:  show the pump bolus
            /// - FALSE:  do not show a progress bar at all
            if let bolusTotal = state.lastPumpBolus?.bolus?.amount {
                let bolusFraction = progress * (bolusTotal as Decimal)
                let bolusString =
                    (bolusProgressFormatter.string(from: bolusFraction as NSNumber) ?? "0")
                        + String(localized: " of ", comment: "Bolus string partial message: 'x U of y U' in home view") +
                        (Formatter.decimalFormatterWithThreeFractionDigits.string(from: bolusTotal as NSNumber) ?? "0")
                        + String(localized: " U", comment: "Insulin unit")

                ZStack {
                    /// rectangle as background
                    RoundedRectangle(cornerRadius: 15)
                        .fill(
                            colorScheme == .dark ? Color(red: 0.03921568627, green: 0.133333333, blue: 0.2156862745) : Color
                                .insulin
                                .opacity(0.2)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 15))
                        .frame(height: geo.size.height * 0.08)
                        .shadow(
                            color: colorScheme == .dark ? Color(red: 0.02745098039, green: 0.1098039216, blue: 0.1411764706) :
                                Color.black.opacity(0.33),
                            radius: 3
                        )

                    /// actual bolus view
                    HStack {
                        Image(systemName: "cross.vial.fill")
                            .font(.system(size: 25))

                        Spacer()

                        VStack {
                            Text("Bolusing")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(bolusString)
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.leading, 5)

                        Spacer()

                        Button {
                            state.showProgressView()
                            state.cancelBolus()
                        } label: {
                            Image(systemName: "xmark.app")
                                .font(.system(size: 25))
                        }
                    }.padding(.horizontal, 10)
                        .padding(.trailing, 8)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, UIDevice.adjustPadding(min: nil, max: 10))
                .overlay(alignment: .bottom) {
                    BolusProgressBar(progress: progress)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 9)
                }.clipShape(RoundedRectangle(cornerRadius: 15))
            }
        }

        @ViewBuilder func alertSafetyNotificationsView(geo: GeometryProxy) -> some View {
            ZStack {
                /// rectangle as background
                RoundedRectangle(cornerRadius: 15)
                    .fill(
                        Color(
                            red: 0.9,
                            green: 0.133333333,
                            blue: 0.2156862745
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 15))
                    .frame(height: geo.size.height * safeAreaSize)
                    .coordinateSpace(name: "alertSafetyNotificationsView")
                    .shadow(
                        color: colorScheme == .dark ? Color(red: 0.02745098039, green: 0.1098039216, blue: 0.1411764706) :
                            Color.black.opacity(0.33),
                        radius: 3
                    )
                HStack {
                    Spacer()
                    VStack {
                        Text("⚠️ Safety Notifications are OFF")
                            .font(.headline)
                            .fontWeight(.bold)
                            .fontDesign(.rounded)
                            .foregroundStyle(.white.gradient)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Fix now by turning Notifications ON.")
                            .font(.footnote)
                            .fontDesign(.rounded)
                            .foregroundStyle(.white.gradient)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.leading, 5)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundColor(.white)
                        .font(.headline)
                }.padding(.horizontal, 10)
                    .padding(.trailing, 8)
                    .onTapGesture {
                        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                    }
            }.padding(.horizontal, 10)
                .padding(.top, 0)
        }

        @ViewBuilder func mainViewElements(_ geo: GeometryProxy) -> some View {
            VStack(spacing: 0) {
                ZStack {
                    if let apsManager = state.apsManager, let bluetoothManager = apsManager.bluetoothManager,
                       bluetoothManager.bluetoothAuthorization != .authorized
                    {
                        BluetoothRequiredView()
                    } else {
                        /// right panel with loop status and evBG
                        HStack {
                            Spacer()
                            rightHeaderPanel(geo)
                        }.padding(.trailing, 20)

                        /// glucose bobble
                        glucoseView

                        /// left panel with pump related info
                        HStack {
                            pumpView
                            Spacer()
                        }.padding(.leading, 20)
                    }
                }
                .padding(.top, 10)
                // Why High/Low banner floats as an overlay so it doesn't push the
                // header / glucose-bobble / pump panels down. zIndex keeps it above
                // those panels; the banner internally handles dismissal.
                .overlay(alignment: .top) {
                    // The "why am I high / low" banner is no longer shown here (owner, 2026-12-02).
                    // In its place: later meal carbs still to come, with a cancel button.
                    // Unified meal plan: its strip sits under this row (below), so the glucose, the trend,
                    // the pump and the loop are never covered (owner, 2026-12-13).
                    VStack(spacing: 6) {
                        if !PlanConfig.enabled {
                            HeldBolusBanner(resolver: resolver)
                            MealPendingBanner(resolver: resolver)
                        }
                    }
                    .zIndex(1)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 8) {
                        if notificationsDisabled {
                            alertSafetyNotificationsView(geo: geo)
                        }
                        if let badgeImage = state.pumpStatusBadgeImage, let badgeColor = state.pumpStatusBadgeColor {
                            pumpTimezoneView(badgeImage, badgeColor)
                                .padding(.horizontal, 20)
                        }
                        // Physio Test Banner
                        physioTestBanner
                    }
                }

                // A running meal: one two-line strip per meal. Tapped, the full card drops over the chart.
                if PlanConfig.enabled {
                    PlanCards(resolver: resolver).zIndex(2)
                }

                mealPanel(geo).padding(.top, UIDevice.adjustPadding(min: nil, max: 30))
                    .padding(.bottom, UIDevice.adjustPadding(min: nil, max: 20))

                mainChart(geo: geo)

                HStack {
                    tappableButton(
                        buttonColor: (colorScheme == .dark ? Color.white : Color.black).opacity(0.8),
                        label: String(localized: "Stats", comment: "Stats icon in main view"),
                        iconString: statsIconString,
                        action: { state.showModal(for: .statistics) }
                    )

                    Spacer()

                    timeIntervalButtons.padding(.top, UIDevice.adjustPadding(min: 0, max: 10))
                        .padding(.bottom, UIDevice.adjustPadding(min: 0, max: 10))

                    Spacer()

                    tappableButton(
                        buttonColor: (colorScheme == .dark ? Color.white : Color.black).opacity(0.8),
                        label: String(localized: "Info", comment: "Info icon in main view"),
                        iconString: "info",
                        action: { state.isLegendPresented.toggle() }
                    )
                }.padding([.horizontal, .bottom])

                if let progress = state.bolusProgress {
                    bolusView(geo: geo, progress)
                        .padding(.bottom, UIDevice.adjustPadding(min: nil, max: 40))
                } else {
                    adjustmentView(geo: geo)
                        .overlay(alignment: .top) {
                            // Float the eating-mode pill above the adjustment banner so
                            // it doesn't push the adjustment off-screen on smaller devices
                            // (the bottom area isn't scrollable).
                            VStack(spacing: 4) {
                                AlertStatusPill()
                                liveCarbsBanner()
                                mealWindowBanner()
                            }
                            .offset(y: -42)
                        }
                        .padding(.bottom, UIDevice.adjustPadding(min: nil, max: 40))
                }
            }
            .sheet(item: $liveCarbsSheetSuggestion) { suggestion in
                LiveCarbsSuggestionSheet(suggestion: suggestion) {
                    liveCarbsSheetSuggestion = nil
                    state.refreshMealWindowState()
                }
            }
            .background(appState.trioBackgroundColor(for: colorScheme))
            .onReceive(
                resolver.resolve(AlertPermissionsChecker.self)!.$notificationsDisabled,
                perform: {
                    if notificationsDisabled != $0 {
                        notificationsDisabled = $0
                        if notificationsDisabled {
                            debug(.default, "notificationsDisabled")
                        }
                    }
                }
            )
        }

        @ViewBuilder func mainView() -> some View {
            GeometryReader { geo in
                mainViewElements(geo)
            }
            .onChange(of: state.hours) {
                highlightButtons()
            }
            .onAppear {
                configureView {
                    highlightButtons()
                }
                // Initialize AI Insights state with resolver for dependency injection
                // This enables the Why High/Low banner and analysis features
                if aiInsightsState.resolver == nil {
                    aiInsightsState.resolver = resolver
                }
            }
            .navigationTitle("Home")
            .navigationBarHidden(true)
            .blur(radius: state.isLoopStatusPresented ? 3 : 0)
            .sheet(isPresented: $state.isLoopStatusPresented) {
                LoopStatusView(state: state)
            }
            .sheet(isPresented: $state.isLegendPresented) {
                ChartLegendView(state: state)
            }
            // WHY HIGH/LOW ANALYSIS
            .sheet(isPresented: $showWhyHighLowAnalysis) {
                AIInsightsConfig.WhyHighLowAnalysisView(
                    state: aiInsightsState,
                    currentBG: currentBGValue,
                    bgTrend: currentBGTrend,
                    currentIOB: currentIOB,
                    currentCOB: currentCOB,
                    isHigh: isGlucoseHigh
                )
            }
            .onChange(of: state.latestTwoGlucoseValues.first?.glucose) { _, newValue in
                // Reset banner dismissal when glucose returns to range
                if let glucoseInt = newValue {
                    let value = Decimal(glucoseInt)
                    let isInRange = value <= aiInsightsState.whlHighThreshold && value >= aiInsightsState.whlLowThreshold
                    if isInRange && isWhyHighLowBannerDismissed {
                        isWhyHighLowBannerDismissed = false
                    }
                }
            }
            // PUMP RELATED
            .confirmationDialog("Pump Model", isPresented: $showPumpSelection) {
                Button("Medtronic") { state.addPump(.minimed) }
                Button("All Omnipod Types") { state.addPump(.omni) }
                Button("Dana(RS/-i)") { state.addPump(.dana) }
                Button("Medtrum Nano") { state.addPump(.medtrum) }
                Button("Pump Simulator") { state.addPump(.simulator) }
            } message: { Text("Select Pump Model") }
            .sheet(isPresented: $state.shouldDisplayPumpSetupSheet) {
                if let pumpManager = state.provider.apsManager.pumpManager {
                    PumpConfig.PumpSettingsView(
                        pumpManager: pumpManager,
                        bluetoothManager: state.provider.apsManager.bluetoothManager!,
                        completionDelegate: state,
                        setupDelegate: state
                    )
                } else {
                    PumpConfig.PumpSetupView(
                        pumpType: state.setupPumpType,
                        pumpInitialSettings: state.pumpInitialSettings,
                        bluetoothManager: state.provider.apsManager.bluetoothManager!,
                        completionDelegate: state,
                        setupDelegate: state
                    )
                }
            }
            // CGM RELATED
            .confirmationDialog("CGM Model", isPresented: $showCGMSelection) {
                cgmSelectionButtons
            } message: {
                Text("Select CGM Model")
            }
            .sheet(isPresented: $state.shouldDisplayCGMSetupSheet) {
                switch state.cgmCurrent.type {
                case .enlite,
                     .nightscout,
                     .none,
                     .simulator,
                     .xdrip:
                    CGMSettings.CustomCGMOptionsView(
                        resolver: self.resolver,
                        state: state.cgmStateModel,
                        cgmCurrent: state.cgmCurrent,
                        deleteCGM: state.deleteCGM
                    )
                case .plugin:
                    if let fetchGlucoseManager = state.fetchGlucoseManager,
                       let cgmManager = fetchGlucoseManager.cgmManager,
                       state.cgmCurrent.type == fetchGlucoseManager.cgmGlucoseSourceType,
                       state.cgmCurrent.id == fetchGlucoseManager.cgmGlucosePluginId
                    {
                        CGMSettings.CGMSettingsView(
                            cgmManager: cgmManager,
                            bluetoothManager: state.provider.apsManager.bluetoothManager!,
                            unit: state.settingsManager.settings.units,
                            completionDelegate: state
                        )
                    } else {
                        CGMSettings.CGMSetupView(
                            CGMType: state.cgmCurrent,
                            bluetoothManager: state.provider.apsManager.bluetoothManager!,
                            unit: state.settingsManager.settings.units,
                            completionDelegate: state,
                            setupDelegate: state,
                            pluginCGMManager: self.state.pluginCGMManager
                        )
                    }
                }
            }
        }

        @ViewBuilder func tabBar() -> some View {
            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    let carbsRequiredBadge: String? = {
                        guard let carbsRequired = state.enactedAndNonEnactedDeterminations.first?.carbsRequired,
                              state.showCarbsRequiredBadge
                        else {
                            return nil
                        }
                        let carbsRequiredDecimal = Decimal(carbsRequired)
                        if carbsRequiredDecimal > state.settingsManager.settings.carbsRequiredThreshold {
                            let numberAsNSNumber = NSDecimalNumber(decimal: carbsRequiredDecimal)
                            return (Formatter.decimalFormatterWithTwoFractionDigits.string(from: numberAsNSNumber) ?? "") + " g"
                        }
                        return nil
                    }()

                    NavigationStack { mainView() }
                        .tabItem { Label("Main", systemImage: "chart.xyaxis.line") }
                        .badge(carbsRequiredBadge).tag(0)

                    NavigationStack { History.RootView(resolver: resolver) }
                        .tabItem { Label("History", systemImage: historySFSymbol) }.tag(1)

                    Spacer()

                    NavigationStack { Adjustments.RootView(resolver: resolver) }
                        .tabItem {
                            Label(
                                "Adjustments",
                                systemImage: "slider.horizontal.2.gobackward"
                            ) }.tag(2)

                    NavigationStack(path: self.$settingsPath) {
                        Settings.RootView(resolver: resolver) }
                        .environment(settingsSearchHighlight)
                        .tabItem { Label(
                            "Settings",
                            systemImage: "gear"
                        ) }.tag(3)
                }
                .tint(Color.tabBar)

                Button(
                    action: {
                        state.showModal(for: .treatmentView) },
                    label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(Color.tabBar)
                            .padding(.vertical, 2)
                            .padding(.horizontal, 24)
                    }
                )
            }.ignoresSafeArea(.keyboard, edges: .bottom).blur(radius: state.waitForSuggestion ? 8 : 0)
                .onChange(of: selectedTab) {
                    if !settingsPath.isEmpty {
                        settingsPath = NavigationPath()
                    }
                }
        }

        var body: some View {
            ZStack(alignment: .center) {
                tabBar()

                if state.waitForSuggestion {
                    CustomProgressView(text: String(localized: "Updating IOB...", comment: "Progress text when updating IOB"))
                }
            }
            .profileSwitchBanner(
                event: Binding(
                    get: { state.pendingProfileSwitchNotification },
                    set: { state.pendingProfileSwitchNotification = $0 }
                ),
                onDismiss: {
                    state.acknowledgeProfileSwitch()
                }
            )
        }
    }
}

extension UIDevice {
    public enum DeviceSize: CGFloat {
        case smallDevice = 667 // Height for 4" iPhone SE
        case largeDevice = 852 // Height for 6.1" iPhone 15 Pro
    }

    @usableFromInline static func adjustPadding(
        min: CGFloat? = nil,
        max: CGFloat? = nil
    ) -> CGFloat? {
        if UIScreen.screenHeight > UIDevice.DeviceSize.smallDevice.rawValue {
            if UIScreen.screenHeight >= UIDevice.DeviceSize.largeDevice.rawValue {
                return max
            } else {
                return min != nil ?
                    (max != nil ? max! * (UIScreen.screenHeight / UIDevice.DeviceSize.largeDevice.rawValue) : nil) : nil
            }
        } else {
            return min
        }
    }
}

extension UIScreen {
    static var screenHeight: CGFloat {
        UIScreen.main.bounds.height
    }

    static var screenWidth: CGFloat {
        UIScreen.main.bounds.width
    }
}

/// Checks if the device is using a 24-hour time format.
func is24HourFormat() -> Bool {
    let formatter = DateFormatter()
    formatter.locale = Locale.current
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    let dateString = formatter.string(from: Date())

    return !dateString.contains("AM") && !dateString.contains("PM")
}

/// Converts a duration in minutes to a formatted string (e.g., "1 h 30 m").
func formatHrMin(_ durationInMinutes: Int) -> String {
    let hours = durationInMinutes / 60
    let minutes = durationInMinutes % 60

    switch (hours, minutes) {
    case let (0, m):
        return "\(m)\u{00A0}" + String(localized: "m", comment: "Abbreviation for Minutes")
    case let (h, 0):
        return "\(h)\u{00A0}" + String(localized: "h", comment: "h")
    default:
        return hours.description + "\u{00A0}" + String(localized: "h", comment: "h") + "\u{00A0}" + minutes
            .description + "\u{00A0}" + String(localized: "m", comment: "Abbreviation for Minutes")
    }
}

// Helper function to convert a start and end hour to either 24-hour or AM/PM format
func formatTimeRange(start: String?, end: String?) -> String {
    guard let start = start, let end = end else {
        return ""
    }

    // Check if the format is 24-hour or AM/PM
    if is24HourFormat() {
        // Return the original 24-hour format
        return "\(start)-\(end)"
    } else {
        // Convert to AM/PM format using DateFormatter
        let formatter = DateFormatter()
        formatter.dateFormat = "HH"

        if let startHour = Int(start), let endHour = Int(end) {
            let startDate = Calendar.current.date(bySettingHour: startHour, minute: 0, second: 0, of: Date()) ?? Date()
            let endDate = Calendar.current.date(bySettingHour: endHour, minute: 0, second: 0, of: Date()) ?? Date()

            // Customize the format to "2p" or "2a"
            formatter.dateFormat = "ha"
            let startFormatted = formatter.string(from: startDate).lowercased().replacingOccurrences(of: "m", with: "")
            let endFormatted = formatter.string(from: endDate).lowercased().replacingOccurrences(of: "m", with: "")

            return "\(startFormatted)-\(endFormatted)"
        } else {
            return ""
        }
    }
}

// MARK: - Why High/Low Banner View

/// A dismissible banner that appears when glucose is out of range
/// Provides quick access to AI analysis of why glucose might be high or low
/// Shown on the main screen while a meal bolus is held until glucose rises. Cancel gives nothing.
struct HeldBolusBanner: View {
    let resolver: Resolver
    @State private var askingHeld = false
    @State private var round = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let version = round
            if let held = HeldBolusStore.shared.current {
                HStack(spacing: 10) {
                    Image(systemName: "pause.circle.fill").font(.title3).foregroundColor(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bolus held: up to \(String(format: "%.2f", held.units)) U")
                            .font(.subheadline).fontWeight(.semibold).foregroundColor(.white)
                        Text(held.bannerText)
                            .font(.caption).foregroundColor(.white.opacity(0.9))
                    }
                    Spacer()
                    Button { askingHeld = true } label: {
                        Text("Cancel")
                            .font(.caption).fontWeight(.medium)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Color.white.opacity(0.25))
                            .foregroundColor(.white)
                            .cornerRadius(16)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.insulin.opacity(0.9))
                .cornerRadius(12)
                .padding(.horizontal, 12)
                .tag(version)
                .confirmationDialog("Cancel the held bolus?", isPresented: $askingHeld, titleVisibility: .visible) {
                    Button("Cancel it: give nothing", role: .destructive) {
                        (resolver.resolve(GarminManager.self) as? BaseGarminManager)?.cancelHeldBolus(source: "phone")
                        round += 1
                    }
                    Button("Keep it", role: .cancel) {}
                }
            }
        }
    }
}

private extension MealPlan {
    /// Something is still to come for this meal, so Home shows its strip (and the chart makes room).
    var showsStrip: Bool {
        finishedAt == nil && (waitingUnits >= 0.05 || nextPortion != nil || (failedUnits ?? 0) > 0 || endNotice)
    }
}

/// Unified meal plan (2026-12-13): one card per running meal. Each line names the one condition
/// it is waiting for. The buttons are his: give the waiting bolus now, enter the next portion,
/// add a round or extend after the end notice, or cancel the meal.
struct PlanCards: View {
    let resolver: Resolver
    @State private var round = 0
    @State private var asking: String?
    @State private var askingKind = ""
    /// The meal "Add now" is open for.
    @State private var adding: String?
    /// The meal whose full card is open (tapped). A failed dose opens its card by itself.
    @State private var open: String?

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    private func record(_ action: String, _ plan: MealPlan, _ more: [String: AlgorithmTelemetryJSONValue] = [:]) {
        var payload: [String: AlgorithmTelemetryJSONValue] = [
            "action": .string(action), "plan": .string(plan.id), "meal": .string(plan.name), "source": .string("phone")
        ]
        for (k, v) in more { payload[k] = v }
        resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(
            AlgorithmTelemetryEvent(kind: .plan, timestamp: Date(), windowId: nil, payload: payload)
        )
    }

    /// Gives what is waiting (or what failed) now, after Face ID. Never above max bolus or the room
    /// under Max IOB; what does not fit keeps waiting.
    private func give(_ plan: MealPlan) {
        Task {
            guard let unlock = resolver.resolve(UnlockManager.self), (try? await unlock.unlock()) == true else { return }
            let manager = resolver.resolve(SettingsManager.self)
            let maxBolus = Double(truncating: (manager?.pumpSettings.maxBolus ?? 0) as NSNumber)
            let maxIOB = Double(truncating: (manager?.preferences.maxIOB ?? 0) as NSNumber)
            // The pump is busy with another bolus: nothing is sent and the units stay waiting.
            if resolver.resolve(APSManager.self)?.pumpManager?.status.pumpStatus.bolusing == true {
                AlertStatusStore.shared.noteActivity("\(plan.name): the pod is busy. Nothing given; try again in a moment.")
                return
            }
            // Insulin on board is read now, from the calculator, not from an earlier pass.
            guard let answer = await PlanStore.shared.calledForProvider?() else {
                AlertStatusStore.shared.noteActivity("\(plan.name): Trio could not check insulin on board. Nothing given.")
                return
            }
            PlanStore.shared.lastIOB = answer.iob
            let room = max(0, maxIOB - answer.iob)
            if room < 0.05 {
                AlertStatusStore.shared.noteActivity("\(plan.name): at Max IOB. Nothing given.")
                return
            }
            let units = PlanStore.shared.mutate { st -> Double in
                guard let k = st.plans.firstIndex(where: { $0.id == plan.id }) else { return 0 }
                let failed = st.plans[k].failedUnits ?? 0
                let give = (min(st.plans[k].waitingUnits + failed, maxBolus, room) * 20).rounded(.down) / 20
                guard give >= 0.05 else { return 0 }
                let fromFailed = min(failed, give)
                st.plans[k].failedUnits = failed - fromFailed >= 0.05 ? failed - fromFailed : nil
                st.plans[k].waitingUnits = max(0, st.plans[k].waitingUnits - (give - fromFailed))
                if st.plans[k].waitingUnits < 0.05 { st.plans[k].waitingUnits = 0; st.plans[k].podBusy = nil }
                st.plans[k].givenUnits += give
                if st.plans[k].firstReleaseAt == nil { st.plans[k].firstReleaseAt = Date() }
                return give
            }
            guard units > 0, let aps = resolver.resolve(APSManager.self) else {
                await MainActor.run { round += 1 }
                return
            }
            record("giveNow", plan, ["units": .double(units)])
            var outcome: (Bool, String)?
            await aps.enactBolus(amount: units, isSMB: false) { success, message in
                if outcome == nil { outcome = (success, message) }
            }
            if outcome?.0 != true {
                PlanStore.shared.noteFailed(plan: plan.id, units: units)
                let text = String(format: "%@: %.2f U NOT given. %@", plan.name, units, outcome?.1 ?? "No answer from the pump.")
                record("bolusFailed", plan, ["units": .double(units), "note": .string(outcome?.1 ?? "no answer")])
                PlanStore.shared.noticeHandler?(plan.id, text, true)
            }
            await MainActor.run { round += 1 }
        }
    }

    /// Enters the next later portion now.
    private func enter(_ plan: MealPlan) {
        let now = Date()
        guard let grams = PlanStore.shared.mutate({ PlanEngine.enterNext(&$0, plan: plan.id, at: now) }),
              let storage = resolver.resolve(CarbsStorage.self) else { return }
        Task {
            let entry = CarbsEntry(
                id: UUID().uuidString, createdAt: now, actualDate: now, carbs: Decimal(grams), fat: nil, protein: nil,
                note: "\(plan.name): later carbs (entered by hand)", enteredBy: CarbsEntry.local, isFPU: false, fpuID: nil,
                isRescueCarbs: false, rescuePresetName: nil, tagIDs: nil
            )
            do {
                try await storage.storeCarbs([entry], areFetchedFromRemote: false)
                record("carbsEntered", plan, ["grams": .double(grams), "how": .string("by hand")])
                // Carbs on board and the forecast update now, not at the next loop (owner, 2026-12-14).
                try? await resolver.resolve(APSManager.self)?.determineBasalSync()
            } catch {
                PlanStore.shared.noteCarbsNotSaved(plan: plan.id, grams: grams, kind: "scheduled")
            }
            await MainActor.run { round += 1 }
        }
    }

    private func line(_ label: String, _ color: Color, _ text: String, _ under: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(color).frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.subheadline).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                if let under {
                    Text(under).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func button(_ title: String, back: Color, front: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(front)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(back)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    /// One meal's card, as in the mock-up: the meal and its time, then Now, Next and Ends, each
    /// with the one condition it is waiting for, then the buttons.
    @ViewBuilder private func card(_ plan: MealPlan, state: PlanState, settings: PlanSettings, closedLoop: Bool) -> some View {
        let lines = PlanEngine.lines(plan, state: state, bg: nil, settings)
        let failed = plan.failedUnits ?? 0
        let edge: Color = failed > 0 ? .red : (state.pause != nil ? .orange : Color.insulin)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(plan.name).font(.headline).foregroundStyle(Color.primary).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(Int(plan.typedCarbs.rounded())) g").font(.caption).foregroundStyle(.secondary)
                Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { open = nil }
            if failed > 0 {
                line("Dose", .red, String(format: "The pod did not confirm %.2f U. Not retried.", failed))
            }
            if let ended = plan.endedUnits, ended > 0 {
                line("Now", .secondary, String(format: "%.2f U was never given: no rise in time.", ended))
            }
            if state.pause != nil, let text = PlanEngine.pauseLine(state, settings) {
                line("Pause", .orange, text)
            } else if plan.podBusy == true, plan.waitingUnits > 0 {
                line("Now", Color.insulin, String(format: "Pod busy: up to %.2f U goes when it is free.", plan.waitingUnits), "Less if less is called for by then.")
            } else if let now = lines.now {
                line(
                    "Now", Color.insulin, now,
                    plan.firstReleaseAt == nil ? "Automatic boluses off until it goes or glucose is \(Int(settings.smbBackAt))." : "Automatic boluses are back on."
                )
            }
            if plan.endNotice {
                line("Next", .orange, "Ended, still high. Not all covered.")
            } else if let next = lines.next {
                line("Next", .orange, next, closedLoop ? then(plan) : "Loop open: nothing is sent by itself.")
            }
            line("Ends", .secondary, lines.end.replacingOccurrences(of: "Ends ", with: ""))
            HStack(spacing: 8) {
                if plan.waitingUnits > 0 || failed > 0 {
                    button(String(format: "Give %.2f U", plan.waitingUnits + failed), back: Color.blue, front: .white) {
                        askingKind = "give"; asking = plan.id
                    }
                }
                if plan.endNotice {
                    button("Add \(settings.roundPortions) x \(Int(settings.roundGrams)) g", back: Color.blue, front: .white) {
                        PlanStore.shared.mutate { PlanEngine.addRound(&$0, plan: plan.id, at: Date(), settings) }
                        record("roundAdded", plan); round += 1
                    }
                    button("Extend", back: Color(.tertiarySystemFill), front: .primary) {
                        PlanStore.shared.mutate { PlanEngine.extend(&$0, plan: plan.id, at: Date(), settings) }
                        record("extended", plan); round += 1
                    }
                    button("Leave it", back: Color(.tertiarySystemFill), front: .primary) {
                        PlanStore.shared.mutate { PlanEngine.finish(&$0, plan: plan.id, at: Date()) }
                        record("left", plan); round += 1
                    }
                } else {
                    if plan.nextPortion != nil {
                        button("Enter next now", back: Color(.tertiarySystemFill), front: .primary) { askingKind = "enter"; asking = plan.id }
                    }
                    // More food than logged (2026-12-14): carbs now, with or without a bolus.
                    button("Add now", back: Color(.tertiarySystemFill), front: .orange) { adding = plan.id }
                }
            }
            .padding(.top, 2)
            if !plan.endNotice {
                button("End meal", back: Color(.tertiarySystemFill), front: .red) { askingKind = "cancel"; asking = plan.id }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.chart)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(edge.opacity(0.7), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: Color.black.opacity(0.55), radius: 14, y: 8)
        .padding(.horizontal, 12)
    }

    /// "Then 9 g at 7:33, 9 g at 8:18": the portions after the next one.
    private func then(_ plan: MealPlan) -> String? {
        guard let n = plan.nextPortion else { return nil }
        let rest = plan.portions[(n + 1)...].filter { $0.enteredAt == nil }.prefix(4)
        guard !rest.isEmpty else { return nil }
        return "Then " + rest.map { "\(Int($0.grams)) g at \(Self.clock.string(from: $0.due))" }.joined(separator: ", ") + "."
    }

    /// The one nearest thing, for the strip: its word, its color and its line.
    private func nearest(_ plan: MealPlan, state: PlanState, settings: PlanSettings) -> (word: String, color: Color, text: String) {
        let lines = PlanEngine.lines(plan, state: state, bg: nil, settings)
        let failed = plan.failedUnits ?? 0
        if failed > 0 { return ("Failed", .red, String(format: "%.2f U not given. Tap.", failed)) }
        if state.pause != nil, let text = PlanEngine.pauseLine(state, settings) { return ("Paused", .red, text) }
        if plan.podBusy == true, plan.waitingUnits > 0 {
            return ("Now", Color.insulin, String(format: "%.2f U goes when the pod is free.", plan.waitingUnits))
        }
        if let now = lines.now { return ("Now", Color.insulin, now) }
        if plan.endNotice { return ("Next", .orange, "Ended, still high. Tap.") }
        if let next = lines.next { return ("Next", .orange, next) }
        return ("Ends", .secondary, lines.end.replacingOccurrences(of: "Ends ", with: ""))
    }

    /// One meal's strip, as in the mock-up: the name and the carbs, then the one nearest thing.
    private func strip(_ plan: MealPlan, state: PlanState, settings: PlanSettings) -> some View {
        let near = nearest(plan, state: state, settings: settings)
        let edge: Color = (plan.failedUnits ?? 0) > 0 ? .red : (state.pause != nil ? .orange : Color.insulin)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(plan.name).font(.subheadline.weight(.bold)).foregroundStyle(Color.primary).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(Int(plan.typedCarbs.rounded())) g").font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(near.word).font(.subheadline.weight(.semibold)).foregroundStyle(near.color)
                    Text(near.text).font(.subheadline).foregroundStyle(Color.primary).lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.chart)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(edge.opacity(0.7), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture { open = plan.id }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let version = round
            let state = PlanStore.shared.snapshot
            let settings = PlanConfig.settings
            let closedLoop = resolver.resolve(SettingsManager.self)?.settings.closedLoop ?? true
            // A strip shows only while something is still to come for that meal: a waiting bolus, later
            // carbs not yet entered, a dose that failed, or an end notice he has not answered. Display
            // only: the plan itself runs on in the engine, unchanged, until its end time.
            let running = state.plans
                .filter(\.showsStrip)
                .sorted { $0.loggedAt < $1.loggedAt }
            // A dose that failed opens its card by itself and keeps it open.
            let shown = running.first { ($0.failedUnits ?? 0) > 0 } ?? running.first { $0.id == open }
            VStack(spacing: 6) {
                ForEach(running) { plan in
                    strip(plan, state: state, settings: settings)
                }
            }
            .padding(.top, running.isEmpty ? 0 : 12)
            // The full card lies over the strips and the top of the chart; the row above stays clear.
            .overlay(alignment: .top) {
                if let plan = shown {
                    card(plan, state: state, settings: settings, closedLoop: closedLoop)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                }
            }
            .tag(version)
            .confirmationDialog(
                askingKind == "give" ? "Give the waiting bolus now?"
                    : (askingKind == "enter" ? "Enter the next later carbs now?" : "End \(running.first { $0.id == asking }?.name ?? "this meal")?"),
                isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                titleVisibility: .visible
            ) {
                if let id = asking, let plan = running.first(where: { $0.id == id }) {
                    if askingKind == "give" {
                        Button("Give it now") { give(plan) }
                    } else if askingKind == "enter" {
                        Button("Enter \(plan.nextPortion.map { Int(plan.portions[$0].grams) } ?? 0) g now") { enter(plan) }
                    } else {
                        // Ending a meal never deletes anything (owner, 2026-12-14): the carbs eaten
                        // stay in History. Deleting a meal is only in History > Meals.
                        if plan.waitingUnits >= 0.05 {
                            Button(String(format: "End meal, keep the %.2f U waiting", plan.waitingUnits)) {
                                MealUndo.stop(plan, source: "phone"); round += 1
                            }
                            Button(String(format: "End meal, drop the %.2f U waiting", plan.waitingUnits)) {
                                PlanStore.shared.mutate { PlanEngine.cancel(&$0, plan: plan.id, at: Date()) }
                                record("cancelled", plan); round += 1
                            }
                        } else {
                            Button("End meal") { MealUndo.stop(plan, source: "phone"); round += 1 }
                        }
                    }
                }
                Button("Keep it", role: .cancel) {}
            } message: {
                if askingKind == "cancel", let id = asking, let plan = running.first(where: { $0.id == id }) {
                    Text(MealUndo.summary(plan) + " No more later carbs. The carbs eaten stay in History.")
                }
            }
            .sheet(isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })) {
                if let id = adding, let plan = running.first(where: { $0.id == id }) {
                    PlanAddSheet(resolver: resolver, plan: plan) { adding = nil; round += 1 }
                }
            }
        }
    }
}

/// Shown on the main screen while later portions of a slow meal are still to come.
/// One tap, then a confirmation, cancels them. Hidden when nothing is pending.
struct MealPendingBanner: View {
    let resolver: Resolver
    @State private var asking = false
    @State private var round = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let pending = MealPlanShadow.shared.pending()
            let version = round
            if pending.live > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "fork.knife.circle.fill").font(.title3).foregroundColor(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Slow meal: \(Int(pending.grams.rounded())) g still to come")
                            .font(.subheadline).fontWeight(.semibold).foregroundColor(.white)
                        Text("\(pending.live) portion\(pending.live == 1 ? "" : "s"), entered when glucose allows")
                            .font(.caption).foregroundColor(.white.opacity(0.9))
                    }
                    Spacer()
                    Button { asking = true } label: {
                        Text("Cancel")
                            .font(.caption).fontWeight(.medium)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Color.white.opacity(0.25))
                            .foregroundColor(.white)
                            .cornerRadius(16)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.purple.opacity(0.9))
                .cornerRadius(12)
                .padding(.horizontal, 12)
                .tag(version)
                .confirmationDialog("Cancel the later carbs of this meal?", isPresented: $asking, titleVisibility: .visible) {
                    Button("Cancel the later carbs", role: .destructive) {
                        (resolver.resolve(GarminManager.self) as? BaseGarminManager)?
                            .cancelPendingMealPortions(source: "phone")
                        round += 1
                    }
                    Button("Keep them", role: .cancel) {}
                }
            }
        }
    }
}

struct WhyHighLowBannerView: View {
    let currentBG: Decimal
    let bgTrend: String
    let currentIOB: Decimal
    let currentCOB: Int
    let isHigh: Bool // true = high, false = low
    let units: String
    let onAnalyze: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // Icon
            Image(systemName: isHigh ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .font(.title2)
                .foregroundColor(.white)

            // Text content
            VStack(alignment: .leading, spacing: 2) {
                Text(isHigh ? "Blood Glucose is High" : "Blood Glucose is Low")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.white)

                Text("\(NSDecimalNumber(decimal: currentBG).intValue) \(units)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.9))
            }

            Spacer()

            // Analyze button
            Button(action: onAnalyze) {
                Text("Analyze")
                    .font(.caption)
                    .fontWeight(.medium)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.25))
                    .foregroundColor(.white)
                    .cornerRadius(16)
            }

            // Dismiss button
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.7))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                gradient: Gradient(colors: isHigh ? [.orange, .red.opacity(0.8)] : [.red, .red.opacity(0.8)]),
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .cornerRadius(12)
        .shadow(color: (isHigh ? Color.orange : Color.red).opacity(0.3), radius: 8, x: 0, y: 4)
    }
}

/// One short line above the adjustment banner: the state of a low or high alert, or, for a
/// few minutes, the last thing done from the watch. Nothing is drawn when there is nothing to
/// say, so the main screen is no busier than before.
struct AlertStatusPill: View {
    @ObservedObject private var store = AlertStatusStore.shared

    var body: some View {
        // Re-checked once a minute so a watch activity line leaves by itself.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let showActivity = !store.activityLine.isEmpty
                && context.date.timeIntervalSince(store.activityDate) < AlertStatusStore.activityShownFor
            let text = !store.alertLine.isEmpty ? store.alertLine : (showActivity ? store.activityLine : "")
            if !text.isEmpty {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 8, height: 8)
                    Text(text)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.75)))
            }
        }
    }

    private var dotColor: Color {
        if store.alertLine.isEmpty { return .blue }
        return store.alertKind == "low" ? .orange : .purple
    }
}


/// "Add now" (2026-12-14): carbs for more food than was logged, entered at once on top of the meal's
/// plan. "Add only" leaves the dose to the loop. "Add and give" also gives what Trio's own calculator
/// works out for these grams with what is on board now (insulin already waiting for a meal is
/// subtracted), with its stops: nothing under 54 or with the forecast under 54, never over max bolus
/// or Max IOB. Face ID first. Each add raises the meal's later-carbs limit by its grams and moves the
/// end out one spacing; portions still to come move later only where needed.
struct PlanAddSheet: View {
    let resolver: Resolver
    let plan: MealPlan
    let done: () -> Void
    @State private var grams: Double = 0
    @State private var calculated: Double?
    @State private var units: Double = 0
    @State private var why = ""
    @State private var busy = false
    @State private var asked = 0

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    private var portion: Double {
        plan.nextPortion.map { plan.portions[$0].grams } ?? PlanConfig.settings.afterGrams
    }

    private func record(_ action: String, _ more: [String: AlgorithmTelemetryJSONValue]) {
        var payload: [String: AlgorithmTelemetryJSONValue] = [
            "action": .string(action), "plan": .string(plan.id), "meal": .string(plan.name), "source": .string("phone")
        ]
        for (k, v) in more { payload[k] = v }
        resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(
            AlgorithmTelemetryEvent(kind: .plan, timestamp: Date(), windowId: nil, payload: payload)
        )
    }

    private func calculate() {
        asked += 1
        let ask = asked
        let g = grams
        Task {
            guard let calculator = resolver.resolve(BolusCalculationManager.self),
                  let aps = resolver.resolve(APSManager.self) else { return }
            let result = await calculator.handleBolusCalculation(
                carbs: Decimal(g), useFattyMealCorrection: false, useSuperBolus: false, lastLoopDate: aps.lastLoopDate,
                minPredBG: nil, simulatedCOB: nil, isBackdated: false
            )
            let waiting = PlanStore.shared.waitingUnits
            let raw = max(0, Double(truncating: result.insulinCalculated as NSNumber) - waiting)
            let rounded = Double(truncating: aps.roundBolus(amount: Decimal(raw)) as NSNumber)
            var reason = ""
            if result.insulinCalculated == 0, result.wholeCalc > 0 {
                if Date().timeIntervalSince(aps.lastLoopDate) > 15 * 60 { reason = "No bolus: the loop has not run for 15 minutes." }
                else { reason = "No bolus: glucose or the loop's forecast is under 54." }
            } else if rounded < 0.05 {
                reason = "No bolus: what is on board already covers these grams."
            } else if waiting >= 0.05 {
                reason = String(format: "%.2f U already waiting for a meal is taken off.", waiting)
            }
            await MainActor.run {
                guard ask == asked else { return }
                calculated = rounded
                units = rounded
                why = reason
            }
        }
    }

    private func add(give: Bool) {
        guard !busy, grams >= 1 else { return }
        busy = true
        let g = grams
        let u = give ? units : 0
        Task {
            if u >= 0.05 {
                guard let unlock = resolver.resolve(UnlockManager.self), (try? await unlock.unlock()) == true else {
                    await MainActor.run { busy = false }
                    return
                }
            }
            let now = Date()
            let ok = PlanStore.shared.mutate { PlanEngine.addNow(&$0, plan: plan.id, grams: g, at: now, PlanConfig.settings) }
            guard ok, let storage = resolver.resolve(CarbsStorage.self) else {
                await MainActor.run { busy = false; why = "Not added: this meal has ended or is at its most carbs." }
                return
            }
            let entry = CarbsEntry(
                id: UUID().uuidString, createdAt: now, actualDate: now, carbs: Decimal(g), fat: nil, protein: nil,
                note: "\(plan.name): later carbs (added)", enteredBy: CarbsEntry.local, isFPU: false, fpuID: nil,
                isRescueCarbs: false, rescuePresetName: nil, tagIDs: nil
            )
            do {
                try await storage.storeCarbs([entry], areFetchedFromRemote: false)
                record("carbsAdded", ["grams": .double(g), "units": .double(u)])
            } catch {
                PlanStore.shared.noteCarbsNotSaved(plan: plan.id, grams: g, kind: "added")
                record("carbsNotSaved", ["grams": .double(g), "note": .string(error.localizedDescription)])
            }
            if u >= 0.05, let aps = resolver.resolve(APSManager.self) {
                if aps.pumpManager?.status.pumpStatus.bolusing == true {
                    AlertStatusStore.shared.noteActivity("\(plan.name): the pod is busy. Carbs added, no bolus given.")
                } else {
                    var outcome: (Bool, String)?
                    await aps.enactBolus(amount: u, isSMB: false) { success, message in
                        if outcome == nil { outcome = (success, message) }
                    }
                    if outcome?.0 == true {
                        PlanStore.shared.mutate { st in
                            if let k = st.plans.firstIndex(where: { $0.id == plan.id }) { st.plans[k].givenUnits += u }
                        }
                        record("addBolus", ["units": .double(u)])
                    } else {
                        let text = String(format: "%@: %.2f U NOT given. %@", plan.name, u, outcome?.1 ?? "No answer from the pump.")
                        record("bolusFailed", ["units": .double(u), "note": .string(outcome?.1 ?? "no answer")])
                        PlanStore.shared.noticeHandler?(plan.id, text, true)
                    }
                }
            }
            try? await resolver.resolve(APSManager.self)?.determineBasalSync()
            await MainActor.run { busy = false; done() }
        }
    }

    private func chip(_ g: Double, _ label: String) -> some View {
        Button { grams = g } label: {
            VStack(spacing: 2) {
                Text("\(Int(g)) g").font(.headline).foregroundStyle(.primary)
                Text(label).font(.caption).foregroundStyle(.blue)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color(.tertiarySystemFill))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(grams == g ? Color.orange : .clear, lineWidth: 2))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private func row(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.subheadline)
    }

    var body: some View {
        let s = PlanConfig.settings
        let look = PlanEngine.addPreview(plan, grams: grams, at: Date(), s)
        let f = Self.clock
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Button { grams = max(0, grams - 5) } label: {
                            Text("\u{2212}5").font(.title3.weight(.semibold)).frame(width: 64, height: 52)
                                .background(Color(.tertiarySystemFill)).clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        Text("\(Int(grams)) g")
                            .font(.system(size: 40, weight: .bold)).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange, lineWidth: 2))
                        Button { grams = min(s.addMaxGrams, grams + 5) } label: {
                            Text("+5").font(.title3.weight(.semibold)).frame(width: 64, height: 52)
                                .background(Color(.tertiarySystemFill)).clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    HStack(spacing: 8) {
                        chip(portion, "1 portion")
                        chip(portion * 2, "2 portions")
                        chip(portion * 3, "3 portions")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        row("Now", "\(Int(grams)) g go in at once.")
                        row("Limit", "Later carbs limit \(Int(PlanEngine.limit(plan, s))) g \u{2192} \(Int(look.limit)) g, so the \"still \(Int(s.afterLevel))\" extras keep their room.")
                        row("Ends", "\(f.string(from: plan.endAt)) \u{2192} \(f.string(from: look.endAt)).")
                        if let next = look.next, let n = plan.nextPortion {
                            let moved = abs(next.timeIntervalSince(plan.portions[n].due)) > 30
                            row("Next", moved
                                ? "\(Int(plan.portions[n].grams)) g moves from \(f.string(from: plan.portions[n].due)) to \(f.string(from: next)), \(Int(plan.gapMinutes)) min after this. Each still only at \(Int(plan.long ? s.longLine : s.laterLine)) or more and not falling."
                                : "\(Int(plan.portions[n].grams)) g stays at \(f.string(from: next)). Each still only at \(Int(plan.long ? s.longLine : s.laterLine)) or more and not falling.")
                        }
                        row("Meal", "\(Int(look.mealGrams)) g of \(Int(s.addMaxGrams)) g most for one meal.")
                    }
                    Divider()
                    if let c = calculated {
                        HStack {
                            Text("Bolus").font(.headline)
                            Spacer()
                            Stepper(String(format: "%.2f U", units), value: $units, in: 0 ... max(0, c), step: 0.05)
                                .fixedSize()
                                .disabled(c < 0.05)
                        }
                        Text(why.isEmpty ? "Trio's calculator for these grams with what is on board now. Lower it if you like; it never goes above this." : why)
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        HStack { ProgressView(); Text("Working out the bolus").foregroundStyle(.secondary) }
                    }
                    if !look.ok, grams >= 1 {
                        Text(look.why).font(.footnote).foregroundStyle(.red)
                    }
                    Button { add(give: true) } label: {
                        Text(String(format: "Add %d g and give %.2f U", Int(grams), units))
                            .font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.blue).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(!look.ok || busy || units < 0.05)
                    .opacity(!look.ok || units < 0.05 ? 0.4 : 1)
                    Button { add(give: false) } label: {
                        Text("Add \(Int(grams)) g only (the loop doses)")
                            .font(.headline).foregroundStyle(.blue)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color(.tertiarySystemFill)).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(!look.ok || busy)
                    .opacity(!look.ok ? 0.4 : 1)
                    Text("The bolus asks for Face ID. Can be used again; each time adds its grams and \(Int(plan.gapMinutes)) minutes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("Add to \(plan.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { done() } } }
        }
        .onAppear {
            if grams == 0 { grams = portion }
            calculate()
        }
        .onChange(of: grams) { _, _ in calculated = nil; calculate() }
    }
}
