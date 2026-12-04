import Charts
import CoreData
import LoopKitUI
import SwiftUI
import Swinject

extension Treatments {
    struct RootView: BaseView {
        enum FocusedField {
            case carbs
            case fat
            case protein
            case bolus
        }

        @FocusState private var focusedField: FocusedField?

        let resolver: Resolver

        @State var state = StateModel()

        @State private var showPresetSheet = false
        @State private var showSavedMealSheet = false
        @State private var showRescueSheet = false
        @State private var autofocus: Bool = true
        @State private var calculatorDetent = PresentationDetent.large
        @State private var pushed: Bool = false
        @State private var debounce: DispatchWorkItem?
        // Photo Carb Estimation
        @State private var showPhotoCarbSheet = false
        @State private var showAPIKeyRequiredAlert = false
        @StateObject private var aiInsightsState = AIInsightsConfig.StateModel()
        @State private var showFatProteinOrderBanner = false

        private enum Config {
            static let dividerHeight: CGFloat = 2
            static let spacing: CGFloat = 3
        }

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        private var formatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 2
            formatter.maximumFractionDigits = 3
            return formatter
        }

        private var bolusProgressFormatter: NumberFormatter {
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

        private var mealFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 3
            formatter.maximumFractionDigits = 0
            return formatter
        }

        private var gluoseFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            if state.units == .mmolL {
                formatter.maximumIntegerDigits = 2
                formatter.maximumFractionDigits = 1
            } else {
                formatter.maximumIntegerDigits = 3
                formatter.maximumFractionDigits = 0
            }
            return formatter
        }

        private var fractionDigits: Int {
            if state.units == .mmolL {
                return 1
            } else { return 0 }
        }

        /// Handles macro input (carb, fat, protein) in a debounced fashion.
        func handleDebouncedInput() {
            debounce?.cancel()
            debounce = DispatchWorkItem { [self] in
                Task {
                    await state.updateForecasts()
                    state.insulinCalculated = await state.calculateInsulin()
                }
            }
            if let debounce = debounce {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: debounce)
            }
        }

        @ViewBuilder private func proteinAndFat() -> some View {
            HStack {
                HStack {
                    Text("Fat")
                    TextFieldWithToolBar(
                        text: $state.fat,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .fat) },
                        nextTextField: { focusedField = nextField(from: .fat) },
                        unitsText: String(localized: "g", comment: "Units for carbs")
                    )
                    .focused($focusedField, equals: .fat)
                    .onChange(of: state.fat) {
                        state.evaluateToughMealAutoSuggestion()
                    }
                }

                Divider().foregroundStyle(.primary).fontWeight(.bold).frame(width: 10)

                HStack {
                    Text("Protein")
                    TextFieldWithToolBar(
                        text: $state.protein,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .protein) },
                        nextTextField: { focusedField = nextField(from: .protein) },
                        unitsText: String(localized: "g", comment: "Units for carbs")
                    )
                    .focused($focusedField, equals: .protein)
                }
            }
        }

        @ViewBuilder private func carbsTextField() -> some View {
            VStack(spacing: 8) {
                HStack {
                    Text("Carbs")

                    Spacer()
                    TextFieldWithToolBar(
                        text: $state.carbs,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .carbs) },
                        nextTextField: { focusedField = nextField(from: .carbs) },
                        unitsText: String(localized: "g", comment: "Units for carbs")
                    )
                    .focused($focusedField, equals: .carbs)
                    .onChange(of: state.carbs) {
                        handleDebouncedInput()
                        state.evaluateToughMealAutoSuggestion()
                    }
                }

                // Quick-add carb buttons
                HStack(spacing: 8) {
                    // Photo AI button - always visible
                    Button(action: {
                        if AIInsightsConfig.Config.isAPIKeyConfigured {
                            showPhotoCarbSheet = true
                        } else {
                            showAPIKeyRequiredAlert = true
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "camera.fill")
                                .font(.caption)
                            Text("Photo")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.mint.opacity(0.15))
                        .foregroundColor(.mint)
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        state.carbs += 5
                        handleDebouncedInput()
                    }) {
                        Text("+5g")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.blue.opacity(0.15))
                            .foregroundColor(.blue)
                            .cornerRadius(8)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        state.carbs += 10
                        handleDebouncedInput()
                    }) {
                        Text("+10g")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.blue.opacity(0.15))
                            .foregroundColor(.blue)
                            .cornerRadius(8)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    // Clear button
                    if state.carbs > 0 {
                        Button(action: {
                            state.carbs = 0
                            handleDebouncedInput()
                        }) {
                            Text("Clear")
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        /// Determines the next field to focus on based on the current focused field.
        ///
        /// This function handles the tab order navigation between input fields,
        /// taking into account whether fat/protein fields are visible based on user settings.
        ///
        /// - Parameter current: The currently focused field
        /// - Returns: The next field that should receive focus, or nil if there is no next field
        private func nextField(from current: FocusedField) -> FocusedField? {
            // If fat/protein fields are hidden, skip them in navigation
            let showFPU = state.useFPUconversion

            switch current {
            case .fat:
                return .bolus
            case .protein:
                return .fat
            case .carbs:
                return showFPU ? .protein : .bolus
            case .bolus:
                return .carbs
            }
        }

        /// Determines the previous field to focus on based on the current focused field.
        ///
        /// This function handles the reverse tab order navigation between input fields,
        /// taking into account whether fat/protein fields are visible based on user settings.
        ///
        /// - Parameter current: The currently focused field
        /// - Returns: The previous field that should receive focus, or nil if there is no previous field
        private func previousField(from current: FocusedField) -> FocusedField? {
            let showFPU = state.useFPUconversion

            switch current {
            case .fat:
                return .protein
            case .protein:
                return .carbs
            case .carbs:
                return .bolus
            case .bolus:
                return showFPU ? .fat : .carbs
            }
        }

        var body: some View {
            ZStack(alignment: .center) {
                VStack {
                    List {
                        Section {
                            ForecastChart(state: state)
                                .padding(.vertical)
                        }.listRowBackground(Color.chart)

                        // SmartSense sensitivity widget
                        if state.smartSenseEnabled, let result = state.smartSenseResult {
                            Section {
                                SmartSenseSummaryView(
                                    result: result,
                                    userOverride: $state.smartSenseOverride,
                                    maxAdjustment: state.smartSenseMaxAdjustment
                                )
                            }
                            .listRowBackground(Color.chart)
                            .listRowInsets(EdgeInsets())
                        }

                        // Detected Cronometer meals (last 4 hours)
                        if state.smartSenseEnabled, !state.detectedMeals.filter({ $0.detectedAt > Date().addingTimeInterval(-4 * 60 * 60) }).isEmpty {
                            Section {
                                CronometerMealPickerView(
                                    meals: state.detectedMeals,
                                    onSelect: { meal in
                                        state.selectDetectedMeal(meal)
                                        handleDebouncedInput()
                                    },
                                    onDismiss: {
                                        // User chose to skip — do nothing
                                    }
                                )
                            }
                            .listRowBackground(Color.chart)
                            .listRowInsets(EdgeInsets())
                        }

                        ateSection

                        Section {
                            carbsTextField()

                            if state.useFPUconversion {
                                proteinAndFat()

                                if showFatProteinOrderBanner {
                                    HStack {
                                        Image(systemName: "arrow.left.arrow.right")
                                        Text("The order of Fat and Protein inputs has changed.").font(.callout)
                                        Spacer()
                                        Button {
                                            PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange = true
                                            withAnimation { showFatProteinOrderBanner = false }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .listRowBackground(Color.orange.opacity(0.75))
                                    .transition(.opacity)
                                }
                            }

                            // Time
                            HStack {
                                // Semi-hacky workaround to make sure the List renders the horizontal divider properly between the `Time` and `Note` rows within the Section
                                HStack {
                                    Text("")
                                    Image(systemName: "clock").padding(.leading, -7)
                                }

                                Spacer()
                                if !pushed {
                                    Button {
                                        pushed = true
                                    } label: { Text("Now") }.buttonStyle(.borderless).foregroundColor(.secondary)
                                        .padding(.trailing, 5)
                                } else {
                                    Button { state.date = state.date.addingTimeInterval(-15.minutes.timeInterval) }
                                    label: { Image(systemName: "minus.circle") }.tint(.blue).buttonStyle(.borderless)

                                    DatePicker(
                                        "Time",
                                        selection: $state.date,
                                        displayedComponents: [.hourAndMinute]
                                    ).controlSize(.mini)
                                        .labelsHidden()
                                        .onChange(of: state.date) { _, _ in
                                            // Trigger simulation when date changes to update forecasts for backdated carbs
                                            Task {
                                                // `updateForecasts()` does update the `simulatedDetermination` of type `Determination?` var on the main thread, so I can use this to pass its cob value into the bolus calc manager
                                                await state.updateForecasts()
                                                state.insulinCalculated = await state.calculateInsulin()
                                            }
                                        }
                                    Button {
                                        state.date = state.date.addingTimeInterval(15.minutes.timeInterval)
                                    }
                                    label: { Image(systemName: "plus.circle") }.tint(.blue).buttonStyle(.borderless)
                                }
                            }

                            // Notes
                            HStack {
                                Image(systemName: "square.and.pencil")
                                TextFieldWithToolBarString(
                                    text: $state.note,
                                    placeholder: String(localized: "Note..."),
                                    maxLength: 25
                                )
                            }
                        }.listRowBackground(Color.chart)

                        Section {
                            // Tough Meal auto-suggestion banner
                            if state.toughMeals, state.toughMealAutoSuggested, !state.useToughMeal {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("High fat & protein meal detected")
                                            .font(.footnote.bold())
                                        Text(
                                            "This meal has \(NSDecimalNumber(decimal: state.fat + state.protein))g combined fat & protein. Enable Tough Meal for extended coverage?"
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Enable") {
                                        state.useToughMeal = true
                                        state.evaluateToughMealGates()
                                    }
                                    .font(.footnote.bold())
                                    .buttonStyle(.borderedProminent)
                                    .tint(.orange)
                                }
                                .padding(.vertical, 4)
                            }

                            // Tough Meal high BG warning
                            if state.toughMealHighBGWarning {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.red)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("High Starting BG")
                                            .font(.footnote.bold())
                                        Text(
                                            "BG is \(NSDecimalNumber(decimal: state.currentBG)) mg/dL. Consider a correction first. Tough Meal works best when starting in range."
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }

                            // Tough Meal high IOB warning
                            if state.toughMealHighIOBWarning {
                                HStack(spacing: 8) {
                                    Image(systemName: "info.circle.fill")
                                        .foregroundStyle(.yellow)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Active Insulin Present")
                                            .font(.footnote.bold())
                                        Text(
                                            "IOB is \(NSDecimalNumber(decimal: state.iob))u. Enhanced delivery will activate once active insulin decreases."
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }

                            if state.fattyMeals || state.sweetMeals || state.toughMeals {
                                HStack(spacing: 10) {
                                    if state.fattyMeals {
                                        Toggle(isOn: $state.useFattyMealCorrectionFactor) {
                                            Text("Reduced Bolus")
                                        }
                                        .toggleStyle(RadioButtonToggleStyle())
                                        .font(.footnote)
                                        .onChange(of: state.useFattyMealCorrectionFactor) {
                                            Task {
                                                state.insulinCalculated = await state.calculateInsulin()
                                                if state.useFattyMealCorrectionFactor {
                                                    state.useSuperBolus = false
                                                }
                                            }
                                        }
                                    }
                                    if state.sweetMeals {
                                        Toggle(isOn: $state.useSuperBolus) {
                                            Text("Super Bolus")
                                        }
                                        .toggleStyle(RadioButtonToggleStyle())
                                        .font(.footnote)
                                        .onChange(of: state.useSuperBolus) {
                                            Task {
                                                state.insulinCalculated = await state.calculateInsulin()
                                                if state.useSuperBolus {
                                                    state.useFattyMealCorrectionFactor = false
                                                }
                                            }
                                        }
                                    }
                                    if state.toughMeals {
                                        Toggle(isOn: $state.useToughMeal) {
                                            Text("Tough Meal")
                                        }
                                        .toggleStyle(RadioButtonToggleStyle())
                                        .font(.footnote)
                                        .onChange(of: state.useToughMeal) {
                                            state.evaluateToughMealGates()
                                        }
                                    }
                                }
                            }

                            HStack {
                                HStack {
                                    Text("Recommendation")
                                    Button(action: {
                                        state.showInfo.toggle()
                                    }, label: {
                                        Image(systemName: "info.circle")
                                    })
                                        .foregroundStyle(.blue)
                                        .buttonStyle(PlainButtonStyle())
                                }
                                Spacer()
                                Button {
                                    state.amount = state.insulinCalculated
                                } label: {
                                    HStack {
                                        Text(
                                            formatter
                                                .string(from: Double(state.insulinCalculated) as NSNumber) ?? ""
                                        )

                                        Text(
                                            String(
                                                localized:
                                                " U",
                                                comment: "Unit in number of units delivered (keep the space character!)"
                                            )
                                        ).foregroundColor(.secondary)
                                    }
                                }
                                .disabled(state.insulinCalculated == 0 || state.amount == state.insulinCalculated)
                                .buttonStyle(.bordered).padding(.trailing, -10)
                            }

                            HStack {
                                Text("Bolus")
                                Spacer()
                                TextFieldWithToolBar(
                                    text: $state.amount,
                                    placeholder: "0",
                                    textColor: colorScheme == .dark ? .white : .blue,
                                    maxLength: 5,
                                    numberFormatter: formatter,
                                    showArrows: true,
                                    previousTextField: { focusedField = previousField(from: .bolus) },
                                    nextTextField: { focusedField = nextField(from: .bolus) },
                                    unitsText: String(localized: "U", comment: "Units for bolus amount")
                                ).focused($focusedField, equals: .bolus)
                                    .onChange(of: state.amount) {
                                        Task {
                                            await state.updateForecasts()
                                        }
                                    }
                            }

                            HStack {
                                Text("External Insulin")
                                Spacer()
                                Toggle("", isOn: $state.externalInsulin).toggleStyle(CheckboxToggleStyle())
                            }
                        }.listRowBackground(Color.chart)

                        treatmentButton
                    }
                    .listSectionSpacing(sectionSpacing)
                }
                .blur(radius: state.isAwaitingDeterminationResult ? 5 : 0)

                if state.isAwaitingDeterminationResult {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            .padding(.top)
            .ignoresSafeArea(edges: .top)
            .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme))
            .blur(radius: state.showInfo ? 3 : 0)
            .navigationTitle("Treatments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(content: {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.hideModal()
                    } label: {
                        Text("Close")
                    }
                }
                if state.displayPresets {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: {
                            showPresetSheet = true
                        }, label: {
                            HStack {
                                Text("Presets")
                                Image(systemName: "plus")
                            }
                        })
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: {
                        showSavedMealSheet = true
                    }, label: {
                        HStack {
                            Text("Meals")
                            Image(systemName: "bookmark")
                        }
                    })
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: {
                        showRescueSheet = true
                    }, label: {
                        HStack {
                            Text("Rescue")
                            Image(systemName: "shield.fill")
                        }
                    })
                    .tint(.red)
                }
            })
            .onAppear {
                configureView {
                    state.isActive = true
                    Task { @MainActor in
                        state.insulinCalculated = await state.calculateInsulin()
                    }

                    if PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange != true {
                        showFatProteinOrderBanner = true
                    }
                }
            }
            .onDisappear {
                state.isActive = false
                state.addButtonPressed = false

                // Cancel all Combine subscriptions and unregister State from broadcaster
                state.cleanupTreatmentState()
            }
            .sheet(isPresented: $state.showInfo) {
                PopupView(state: state)
            }
            .sheet(isPresented: $showPresetSheet, onDismiss: {
                showPresetSheet = false
            }) {
                MealPresetView(state: state)
            }
            .sheet(isPresented: $showSavedMealSheet) {
                SavedMealPickerView { meal in
                    state.selectSavedMeal(meal)
                    handleDebouncedInput()
                }
            }
            .sheet(isPresented: $showRescueSheet) {
                RescueCarbsSheet()
            }
            .alert("Error while processing Treatment", isPresented: $state.showDeterminationFailureAlert) {
                Button("OK", role: .cancel) {
                    state.hideModal()
                }
            } message: {
                Text("\(state.determinationFailureMessage)")
            }
            .alert(
                "Duplicate carb entry?",
                isPresented: Binding(
                    get: { state.duplicateCarbAlert != nil },
                    set: { if !$0 { state.duplicateCarbAlert = nil } }
                ),
                presenting: state.duplicateCarbAlert
            ) { alert in
                Button("Add anyway") {
                    alert.proceed.resume(returning: true)
                    state.duplicateCarbAlert = nil
                }
                Button("Cancel", role: .cancel) {
                    alert.proceed.resume(returning: false)
                    state.duplicateCarbAlert = nil
                }
            } message: { alert in
                let mins = max(1, alert.secondsAgo / 60)
                let secs = alert.secondsAgo
                let when = secs < 60 ? "\(secs) seconds ago" : "\(mins) minute\(mins == 1 ? "" : "s") ago"
                var parts = ["\(NSDecimalNumber(decimal: alert.existingCarbs).intValue)g carbs"]
                if alert.existingFat > 0 {
                    parts.append("\(NSDecimalNumber(decimal: alert.existingFat).intValue)g fat")
                }
                if alert.existingProtein > 0 {
                    parts.append("\(NSDecimalNumber(decimal: alert.existingProtein).intValue)g protein")
                }
                let summary = parts.joined(separator: ", ")
                return Text("You just entered \(summary) \(when). Add this as a separate entry?")
            }
            .alert("API Key Required", isPresented: $showAPIKeyRequiredAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("Please configure your Claude API key in Settings → AI Insights → API Configuration to use Photo Carb Estimation.")
            }
            .sheet(isPresented: $showPhotoCarbSheet) {
                AIInsightsConfig.PhotoCarbEstimateView(
                    state: aiInsightsState,
                    onAcceptCarbs: { carbs in
                        state.carbs = carbs
                        handleDebouncedInput()
                    }
                )
            }
        }

        var progressText: ProgressText {
            switch (state.amount > 0, state.carbs > 0) {
            case (true, true):
                return .updatingIOBandCOB
            case (false, true):
                return .updatingCOB
            case (true, false):
                return .updatingIOB
            default:
                return .updatingTreatments
            }
        }

        @State private var showConfirmDialogForBolusing = false

        private var bolusWarning: (shouldConfirm: Bool, warningMessage: String, color: Color) {
            let isGlucoseVeryLow = state.currentBG < 54
            let isForecastVeryLow = state.minPredBG < 54

            // Only warn when enacting a bolus via pump
            guard !state.externalInsulin, state.amount > 0 else {
                return (false, "", .primary)
            }

            let warningMessage = isGlucoseVeryLow ? String(localized: "Glucose is very low.") :
                isForecastVeryLow ? String(localized: "Glucose forecast is very low.") :
                ""

            let warningColor: Color = isGlucoseVeryLow ? .red : colorScheme == .dark ? .orange : .accentColor

            let shouldConfirm = state.confirmBolus && (isGlucoseVeryLow || isForecastVeryLow)

            return (shouldConfirm, warningMessage, warningColor)
        }

        var treatmentButton: some View {
            let shouldDisplayBolusProgress = state.isBolusInProgress && state.amount > 0 &&
                !state.externalInsulin && (state.carbs == 0 || state.fat == 0 || state.protein == 0)

            var treatmentButtonBackground = Color(.systemBlue)
            if limitExceeded {
                treatmentButtonBackground = Color(.systemRed)
            } else if disableTaskButton {
                treatmentButtonBackground = Color(.systemGray)
            }

            return Section {
                if shouldDisplayBolusProgress {
                    bolusInProgressView
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                } else {
                    Button {
                        if bolusWarning.shouldConfirm {
                            showConfirmDialogForBolusing = true
                        } else {
                            state.invokeTreatmentsTask()
                        }
                    } label: {
                        HStack {
                            taskButtonLabel
                        }
                        .font(.headline)
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: 35)
                    }
                    .disabled(disableTaskButton)
                    .listRowBackground(treatmentButtonBackground)
                    .shadow(radius: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .confirmationDialog(
                        bolusWarning.warningMessage + " Bolus \(state.amount.description) U?",
                        isPresented: $showConfirmDialogForBolusing,
                        titleVisibility: .visible
                    ) {
                        Button("Cancel", role: .cancel) {}
                        Button(
                            bolusWarning.warningMessage
                                .isEmpty ? String(localized: "Enact Bolus") : String(localized: "Ignore Warning and Enact Bolus"),
                            role: bolusWarning.warningMessage.isEmpty ? nil : .destructive
                        ) {
                            state.invokeTreatmentsTask()
                        }
                    }
                }
            } header: {
                if !bolusWarning.warningMessage.isEmpty {
                    Text(bolusWarning.warningMessage)
                        .textCase(nil)
                        .font(.subheadline)
                        .foregroundColor(bolusWarning.color)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, -22)
                }
            }
        }

        /// Card-style in-progress visualizer matching Home's `bolusView` look:
        /// insulin-tinted background, cross.vial.fill icon, "Bolusing" + "X of Y U" text,
        /// xmark.app cancel, gradient progress bar overlaid at the bottom.
        @ViewBuilder private var bolusInProgressView: some View {
            let progress = state.bolusProgress ?? 0
            let bolusTotal = state.lastPumpBolus?.bolus?.amount as Decimal?
            let bolusFraction = (bolusTotal ?? 0) * progress
            let bolusString: String = {
                guard let bolusTotal = bolusTotal else { return String(localized: "Bolus In Progress...") }
                return (bolusProgressFormatter.string(from: bolusFraction as NSNumber) ?? "0")
                    + String(localized: " of ", comment: "Bolus string partial message: 'x U of y U' in home view")
                    + (Formatter.decimalFormatterWithThreeFractionDigits.string(from: bolusTotal as NSNumber) ?? "0")
                    + String(localized: " U", comment: "Insulin unit")
            }()

            ZStack {
                // background card
                RoundedRectangle(cornerRadius: 15)
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.03921568627, green: 0.133333333, blue: 0.2156862745)
                            : Color.insulin.opacity(0.2)
                    )
                    .frame(height: 56)
                    .shadow(
                        color: colorScheme == .dark
                            ? Color(red: 0.02745098039, green: 0.1098039216, blue: 0.1411764706)
                            : Color.black.opacity(0.33),
                        radius: 3
                    )

                // bolus content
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
                    }
                    .padding(.leading, 5)

                    Spacer()

                    Button { state.cancelBolus() } label: {
                        Image(systemName: "xmark.app")
                            .font(.system(size: 25))
                    }.tint(Color.tabBar)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Cancel bolus")
                }
                .padding(.horizontal, 10)
                .padding(.trailing, 8)
            }
            .padding(.horizontal, 10)
            .overlay(alignment: .bottom) {
                BolusProgressBar(progress: progress)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 15))
        }

        private var taskButtonLabel: some View {
            if pumpBolusLimitExceeded {
                return Text("Max Bolus of \(state.maxBolus.description) U Exceeded")
            } else if externalBolusLimitExceeded {
                return Text("Max External Bolus of \(state.maxExternal.description) U Exceeded")
            } else if carbLimitExceeded {
                return Text("Max Carbs of \(state.maxCarbs.description) g Exceeded")
            } else if fatLimitExceeded {
                return Text("Max Fat of \(state.maxFat.description) g Exceeded")
            } else if proteinLimitExceeded {
                return Text("Max Protein of \(state.maxProtein.description) g Exceeded")
            }

            let hasInsulin = state.amount > 0
            let hasCarbs = state.carbs > 0
            let hasFatOrProtein = state.fat > 0 || state.protein > 0
            var bolusString = state.externalInsulin ? String(localized: "External Insulin") : String(localized: "Enact Bolus")
            // Max IOB limits automatic dosing and the calculator's recommendation, but not a
            // typed bolus. Say so on the button when this bolus would take IOB past it.
            // A warning only: the bolus is still allowed.
            if !state.externalInsulin, state.maxIOB > 0, state.amount > 0, state.iob + state.amount > state.maxIOB {
                let over = NSDecimalNumber(decimal: state.iob + state.amount - state.maxIOB).doubleValue
                bolusString += String(format: " (%.1f U over Max IOB)", over)
            }

            // Note: when a pump bolus is in progress, the row is rendered by `bolusInProgressView`
            // (Home-style card), so this label's in-progress branch is intentionally absent.

            switch (hasInsulin, hasCarbs, hasFatOrProtein) {
            case (true, true, true):
                return Text("Log Meal and \(bolusString)")
            case (true, true, false):
                return Text("Log Carbs and \(bolusString)")
            case (true, false, true):
                return Text("Log FPU and \(bolusString)")
            case (true, false, false):
                return Text(state.externalInsulin ? String(localized: "Log External Insulin") : bolusString)
            case (false, true, true):
                return Text("Log Meal")
            case (false, true, false):
                return Text("Log Carbs")
            case (false, false, true):
                return Text("Log FPU")
            default:
                return Text(state.ateSize != nil || state.atePresetId != nil ? "Log Ate Label" : "Continue Without Treatment")
            }
        }

        /// "Ate": one size and one speed, each a tap to select and a tap again to clear.
        /// A label for the record; carbs and dose are still entered below as before.
        private var ateSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "fork.knife")
                            .foregroundStyle(.orange)
                        Text("Ate")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(ateSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !state.atePresets.isEmpty {
                        // Starred meal presets: one replaces size and speed.
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(state.atePresets) { preset in
                                    let isSelected = state.atePresetId == preset.id
                                    Button {
                                        state.atePresetId = isSelected ? nil : preset.id
                                    } label: {
                                        Label(preset.name, systemImage: "star.fill")
                                            .font(.subheadline)
                                            .padding(.vertical, 8)
                                            .padding(.horizontal, 12)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8)
                                                    .fill(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                                            )
                                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                    if state.atePresetId != nil {
                        ateChipRow(["smaller", "usual", "bigger"], selection: $state.atePortion)
                    } else {
                        ateChipRow(["small", "medium", "large"], selection: $state.ateSize)
                        ateChipRow(["fast", "normal", "slow"], selection: $state.ateSpeed)
                    }
                }
                .padding(.vertical, 4)
                .onChange(of: state.atePresetId) { _, _ in
                    Task { await state.ateSelectionChanged() }
                }
                .onChange(of: state.atePortion) { _, _ in
                    Task { await state.ateSelectionChanged() }
                }
                // A size fills in its carbs and the recommended bolus (stage 2 on); a slow label
                // changes how many carbs count now. Either way the recommendation is redone.
                .onChange(of: state.ateSpeed) { _, _ in
                    Task { await state.ateSelectionChanged() }
                }
                .onChange(of: state.ateSize) { _, _ in
                    Task { await state.ateSelectionChanged() }
                }
            }
            .listRowBackground(Color.chart)
        }

        private var ateSummary: String {
            if let preset = state.atePreset, let split = state.atePresetSplit {
                let later = Int(split.later.reduce(0.0) { $0 + $1.grams }.rounded())
                let tail = later > 0
                    ? (MealPlanConfig.autoEnabled ? ", \(later) g entered later" : ", \(later) g later recorded only")
                    : ""
                return "\(Int(split.now)) g now" + tail + (preset.isDraft ? " · draft" : "")
            }
            if let size = state.ateSize {
                if let split = state.slowMealSplit {
                    let later = Int(split.later.reduce(0.0) { $0 + $1.grams }.rounded())
                    return "slow: \(Int(split.now)) g now, \(later) g entered later"
                }
                if MealPlanConfig.suggestEnabled {
                    let grams = Int(truncating: state.ateSizeCarbs(size) as NSNumber)
                    let changed = state.carbs != state.ateFilledCarbs || state.amount != state.ateFilledBolus
                    return "\(size): \(grams) g" + (changed ? ", changed by you" : ", bolus as recommended")
                }
                return "label: \(size), \(state.ateSpeed ?? "normal")"
            }
            if state.ateSpeed != nil { return "pick a size too" }
            return MealPlanConfig.suggestEnabled ? "pick a size to fill in carbs and bolus" : "label only, no dose"
        }

        private func ateChipRow(_ options: [String], selection: Binding<String?>) -> some View {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    let isSelected = selection.wrappedValue == option
                    Button {
                        selection.wrappedValue = isSelected ? nil : option
                    } label: {
                        Text(option.capitalized)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }

        private var pumpBolusLimitExceeded: Bool {
            !state.externalInsulin && state.amount > state.maxBolus
        }

        private var externalBolusLimitExceeded: Bool {
            state.externalInsulin && state.amount > state.maxExternal
        }

        private var carbLimitExceeded: Bool {
            state.carbs > state.maxCarbs
        }

        private var fatLimitExceeded: Bool {
            state.fat > state.maxFat
        }

        private var proteinLimitExceeded: Bool {
            state.protein > state.maxProtein
        }

        private var limitExceeded: Bool {
            pumpBolusLimitExceeded || externalBolusLimitExceeded || carbLimitExceeded || fatLimitExceeded || proteinLimitExceeded
        }

        private var disableTaskButton: Bool {
            (
                state.isBolusInProgress && state
                    .amount > 0 && !state.externalInsulin && (state.carbs == 0 || state.fat == 0 || state.protein == 0)
            ) || state
                .addButtonPressed || limitExceeded
        }
    }

    struct DividerDouble: View {
        var body: some View {
            VStack(spacing: 2) {
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
            }
            .frame(height: 4)
            .padding(.vertical)
        }
    }

    struct DividerCustom: View {
        var body: some View {
            Rectangle()
                .frame(height: 1)
                .foregroundColor(.gray.opacity(0.65))
                .padding(.vertical)
        }
    }
}
