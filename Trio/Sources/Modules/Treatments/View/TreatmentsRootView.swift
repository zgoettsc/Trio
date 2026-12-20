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
        /// The new meal's name field. It has no toolbar of its own, so the keyboard is put away
        /// by Done (on the keyboard and beside the field) or by picking a size or speed.
        @FocusState private var ateNameFocused: Bool

        let resolver: Resolver

        @State var state = StateModel()

        @State private var showPresetSheet = false
        @State private var showSavedMealSheet = false
        @State private var showRescueSheet = false
        /// Version C of the page: one tab per thing you came to do.
        enum TreatmentTab: String, CaseIterable {
            case meal = "Meal"
            case carbs = "Carbs"
            case bolus = "Bolus"
            case rescue = "Rescue"
        }

        @State private var tab: TreatmentTab = .meal
        /// The Meal flow's step: 1 what, 2 how much, 3 the dose. One question per screen.
        @State private var mealStep = 1
        /// The slider's value while it is being dragged (the forecast is redone when it is let go).
        @State private var planShareDraft: Double?
        @State private var planScheduleOpen = false
        /// The name typed for a new meal on step 1 of the unified plan.
        @State private var planNewName = ""
        /// A proposal from the meal's name is on its way.
        @State private var planNamePending = false
        @State private var mealSearch = ""
        /// The judge's proposal being explained ("Why?").
        @State private var judgeWhy: JudgeProposal?
        /// The meal whose strategies are open (step 2, "Strategy C").
        @State private var strategiesFor: String?
        /// The meal just saved for later (step 1 says so once).
        @State private var savedForLater: String?
        /// Bumped when a proposal is accepted or dismissed, so its card goes away.
        @State private var judgeTick = 0
        /// Bumped when "Last time" is scored or answered, so the card reads it again.
        @State private var lastTimeTick = 0
        @State private var showSavedMeals = false
        @State private var showWhatIAte = false
        /// Meals of the last three days still waiting for a name.
        @State private var ateToName = 0
        @State private var mealPageId: String?
        @State private var newMealMode = false
        @State private var rescuePick: RescuePick?
        @State private var rescueEditing: RescuePreset?
        @State private var showRescueAdd = false
        @State private var rescueList: [RescuePreset] = []
        @State private var showRescueFoods = false
        @State private var rescueLogging = false
        @State private var rescueTimeSet = false
        @State private var rescueDate = Date()
        /// A photo taken straight from the Meal tab (no estimator screen).
        @State private var showMealCamera = false
        @State private var mealPhoto: UIImage?
        @State private var photoPending = false
        @State private var photoNote: String?
        @State private var photoMatch: MealPreset?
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
                    }) { // the Carbs tab keeps the full estimator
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
                        state.carbs = max(0, state.carbs - 10)
                        handleDebouncedInput()
                    }) {
                        Text("−10")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.blue.opacity(0.15))
                            .foregroundColor(.blue)
                            .cornerRadius(8)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        state.carbs = max(0, state.carbs - 5)
                        handleDebouncedInput()
                    }) {
                        Text("−5")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.blue.opacity(0.15))
                            .foregroundColor(.blue)
                            .cornerRadius(8)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        state.carbs += 5
                        handleDebouncedInput()
                    }) {
                        Text("+5")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 9)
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
                        Text("+10")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 9)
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


        @ViewBuilder private var timeRow: some View {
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
                        state.dateTouched = true
                    } label: { Text("Now") }.buttonStyle(.borderless).foregroundColor(.secondary)
                        .padding(.trailing, 5)
                } else {
                    Button { state.date = state.date.addingTimeInterval(-15.minutes.timeInterval) } label: { Image(systemName: "minus.circle") }.tint(.blue).buttonStyle(.borderless)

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
                    } label: { Image(systemName: "plus.circle") }.tint(.blue).buttonStyle(.borderless)
                }
            }
        }

        @ViewBuilder private var doseBanners: some View {
            // Tough Meal auto-suggestion banner
            if state.toughMeals, !state.planOn, state.toughMealAutoSuggested, !state.useToughMeal {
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

            // Unified meal plan: Reduced Bolus, Super Bolus and Tough Meal are removed.
            if !state.planOn, state.fattyMeals || state.sweetMeals || state.toughMeals {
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
        }

        @ViewBuilder private var recommendationAndBolus: some View {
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

            if let note = state.lowGuardNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Color.blue)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let reason = state.noDoseReason {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let note = state.waitingElsewhereNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
        }

        @ViewBuilder private var externalRow: some View {
            HStack {
                Text("External Insulin")
                Spacer()
                Toggle("", isOn: $state.externalInsulin).toggleStyle(CheckboxToggleStyle())
            }
        }

        var body: some View {
            ZStack(alignment: .center) {
                VStack {
                    List {
                        stepHeader

                        if tab == .meal {
                            // Type-erased: this page's view type had grown so deeply nested that Swift
                            // overflowed the main thread's stack working it out when the page opened
                            // (crash of 2026-12-13, 2:01 pm). Erasing the meal flow cuts that depth.
                            AnyView(mealFlow)
                        }

                        if tab == .carbs {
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

                            Section {
                            carbsTextField()

                            if state.useFPUconversion, !state.planOn {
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

                                timeRow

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
                        }

                        if tab == .rescue {
                            rescueSection
                        } else if tab != .meal || mealStep == 3 {
                            // The last hours and the forecast with this dose, wherever insulin can be
                            // given: the Carbs and Bolus pages, and the Meal flow's dose step.
                            Section {
                                ForecastChart(state: state, chartHeight: 70)
                                    .padding(.vertical, 2)
                            }.listRowBackground(Color.chart)

                            doseSection
                            if planDoseStep { planLaterCard }

                            treatmentButton
                        }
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
                // Rescue is a tab now; the stock "Presets" and the older "Meals" buttons are gone:
                // a meal is one thing, the saved meals on the Meal tab.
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
                // After configureView: the page's own services are only there once it has run.
                if let manager = resolver.resolve(SettingsManager.self) { RescueLog.mergeOnce(manager) }
                rescueList = resolver.resolve(SettingsManager.self)?.settings.rescuePresets ?? []
                // Opened with a meal already chosen: start at "how much".
                if mealStep == 1, state.atePresetId != nil || state.ateSize != nil { mealStep = 2 }
                state.reloadAtePresets()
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
                RescueCarbsSheet(onLogged: { state.hideModal() })
            }
            .sheet(item: $rescuePick) { pick in
                RescueCarbsSheet(initialPreset: pick.preset, initialCarbs: pick.grams, onLogged: { state.hideModal() })
            }
            .sheet(isPresented: $showRescueFoods) {
                NavigationStack {
                    List {
                        ForEach(rescueList) { preset in
                            HStack(spacing: 10) {
                                Text(preset.emoji ?? "🍬")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name)
                                    Text("\(RescueLog.text(preset.carbs)) g" + (preset.isFast ? " · fast" : "") + (preset.onWatch ? " · starred" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Edit") { rescueEditing = preset }.buttonStyle(.borderless)
                            }
                            .swipeActions {
                                Button(role: .destructive) { deleteRescue(preset) } label: { Label("Delete", systemImage: "trash") }
                            }
                        }
                        Button { showRescueAdd = true } label: { Label("Add a rescue food", systemImage: "plus") }
                    }
                    .navigationTitle("Rescue foods")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showRescueFoods = false } } }
                    .sheet(item: $rescueEditing) { preset in
                        RescuePresetEditSheet(preset: preset) { saveRescue($0) }
                    }
                    .sheet(isPresented: $showRescueAdd) {
                        RescuePresetEditSheet(preset: nil) { saveRescue($0) }
                    }
                }
            }
            .sheet(isPresented: $showWhatIAte, onDismiss: {
                state.reloadAtePresets()
                Task { ateToName = await countToName() }
            }) {
                WhatIAteView()
            }
            .task { ateToName = await countToName() }
            .sheet(isPresented: $showSavedMeals, onDismiss: { state.reloadAtePresets() }) {
                SavedMealsSheet { meal in
                    pickMeal(meal)
                }
            }
            .sheet(
                isPresented: Binding(get: { mealPageId != nil }, set: { if !$0 { mealPageId = nil } }),
                onDismiss: {
                    state.reloadAtePresets()
                    Task { await state.ateSelectionChanged() }
                }
            ) {
                NavigationStack {
                    MealPageView(mealId: mealPageId ?? "", onUseOnce: { letter in
                        state.ateStrategyOnce = letter
                        mealPageId = nil
                    })
                }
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
            .fullScreenCover(isPresented: $showMealCamera) {
                AIInsightsConfig.ImagePicker(
                    image: $mealPhoto,
                    sourceType: UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
                )
                .ignoresSafeArea()
            }
            .onChange(of: mealPhoto) { _, image in
                if let image { mealPhotoTaken(image) }
            }
            .sheet(isPresented: $showPhotoCarbSheet) {
                NavigationStack {
                AIInsightsConfig.PhotoCarbEstimateView(
                    state: aiInsightsState,
                    onAcceptCarbs: { carbs in
                        keepPhoto()
                        // On a saved meal the photo is a second opinion: the meal's own dosing stays.
                        if state.atePresetId == nil || tab != .meal {
                            state.carbs = carbs
                            handleDebouncedInput()
                        }
                    },
                    onPickMeal: presetsOn && state.atePresetId == nil ? pickFromPhoto : nil,
                    onKeepPhotoOnly: { keepPhoto() }
                )
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { showPhotoCarbSheet = false }
                    }
                }
                }
            }
        }

        /// The photo looked like a saved meal and that meal was chosen.
        private func pickFromPhoto(_ meal: MealPreset) {
            keepPhoto()
            state.ateStrategyOnce = nil
            state.atePresetId = meal.id
            newMealMode = false
            tab = .meal
        }

        /// Keeps the photo just taken with this meal, with what it estimated.
        private func keepPhoto() {
            guard let image = aiInsightsState.selectedFoodImage else { return }
            state.keepAtePhoto(
                image,
                grams: aiInsightsState.carbEstimateResult.map { Double(truncating: $0.totalCarbs as NSNumber) }
            )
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
            // Unified meal plan: a meal can be logged while the pod is busy with another bolus; this
            // one is then given when the pod is free (see planBusyRow).
            let shouldDisplayBolusProgress = !state.planPodBusy && state.isBolusInProgress && state.amount > 0 &&
                !state.externalInsulin && (state.carbs == 0 || state.fat == 0 || state.protein == 0)

            var treatmentButtonBackground = Color(.systemBlue)
            if limitExceeded {
                treatmentButtonBackground = Color(.systemRed)
            } else if disableTaskButton {
                treatmentButtonBackground = Color(.systemGray)
            }

            return Section {
                if state.canHoldBolus, !shouldDisplayBolusProgress {
                    holdRow
                        .listRowBackground(Color.chart)
                }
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

            if state.holdBolus, state.canHoldBolus { bolusString = String(localized: "Hold Bolus") }

            // Note: when a pump bolus is in progress, the row is rendered by `bolusInProgressView`
            // (Home-style card), so this label's in-progress branch is intentionally absent.

            switch (hasInsulin, hasCarbs, hasFatOrProtein) {
            case (true, true, true):
                return Text("Log Meal and \(bolusString)")
            case (true, true, false):
                // Meal flow: the button says exactly what it will do.
                if tab == .meal, !state.externalInsulin, !bolusString.contains("Max IOB") {
                    // Unified meal plan: the button says what happens now and what comes later.
                    if state.planOn, state.planActive {
                        let later = Int(state.planLater.reduce(0.0) { $0 + $1.grams }.rounded())
                        let dose = state.planWait
                            ? "\(state.amount.description) U waits"
                            : (state.planPodBusy ? "\(state.amount.description) U when the pod is free" : "give \(state.amount.description) U")
                        return Text("Log \(state.carbs.description) g, \(dose)" + (later > 0 ? ", \(later) g later" : ""))
                    }
                    if let split = state.lowGuardSplit {
                        return Text(
                            "Log \(state.carbs.description) g, give \(split.now.description) U now, hold \(split.held.description) U"
                        )
                    }
                    let verb = state.holdBolus && state.canHoldBolus ? "hold" : "give"
                    return Text("Log \(state.carbs.description) g and \(verb) \(state.amount.description) U")
                }
                // Unified meal plan, "Just carbs" with a bolus: say so when the bolus will wait.
                if state.planOn, !state.externalInsulin, state.planWait || state.planPodBusy {
                    return Text(
                        "Log \(state.carbs.description) g, \(state.amount.description) U "
                            + (state.planWait ? "waits" : "when the pod is free")
                    )
                }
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

        private var presetsOn: Bool { MealPresetConfig.enabled && MealPlanConfig.suggestEnabled }

        private func mealPill(_ text: String, on: Bool = false) -> some View {
            Text(text)
                .font(.subheadline)
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor : Color(.tertiarySystemFill)))
                .foregroundStyle(on ? Color.white : Color.primary)
        }

        /// Meal tab: straight to the camera. The photo is kept with the meal and the estimate
        /// arrives a few seconds later; nothing has to be decided on another screen.
        private func openPhoto() {
            mealPhoto = nil
            showMealCamera = true
        }

        /// What to ask besides the carbs, so a new meal's size and speed can be filled in.
        private static let photoAsk =
            "Also give, each on a line of its own: FAT_GRAMS: number, PROTEIN_GRAMS: number, ABSORPTION: fast, normal or slow (slow when fat plus protein is high or the meal is large and mixed; fast for mostly sugar or refined starch with little fat). NOW_PERCENT: a whole number from 0 to 100, the share of the carbs that should be counted at once (100 for food that digests quickly; lower when fat, protein or fibre slow it). LONG_MEAL: yes or no (yes only for meals known to arrive late and keep absorbing for many hours, such as curry with rice, pizza or a large pasta dish)."

        /// The number that follows a tag in an answer ("now_percent: 60"), or nil.
        private static func planNumber(after tag: String, in raw: String) -> Double? {
            guard let range = raw.range(of: tag) else { return nil }
            let tail = raw[range.upperBound...].prefix(14)
            let digits = tail.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber || $0 == "." })
            return Double(String(digits))
        }

        /// Yes or no after a tag ("long_meal: yes"), or nil.
        private static func planYes(after tag: String, in raw: String) -> Bool? {
            guard let range = raw.range(of: tag) else { return nil }
            let tail = raw[range.upperBound...].prefix(10)
            if tail.contains("yes") { return true }
            if tail.contains("no") { return false }
            return nil
        }

        /// "about 60 g, 60% now, Long meal" for the line under the meal's name.
        private static func planProposalWords(grams: Double?, nowPercent: Double?, long: Bool?) -> String {
            var parts: [String] = []
            if let grams, grams >= 1 { parts.append("about \(Int(grams.rounded())) g") }
            if long == true { parts.append("Long meal") } else if let nowPercent { parts.append("\(Int((nowPercent / 5).rounded() * 5))% now") }
            return parts.joined(separator: ", ")
        }

        /// The photo was taken: keep it, then fetch the estimate in the background.
        private func mealPhotoTaken(_ image: UIImage) {
            state.keepAtePhoto(image, grams: nil)
            photoNote = nil
            photoMatch = nil
            // What the carbs in all were when the photo was taken: its proposal fills step 2 only if
            // they are still that when the estimate comes back.
            let totalAtPhoto = state.planTotal
            guard AIInsightsConfig.Config.isAPIKeyConfigured else {
                photoNote = "Photo kept. No estimate: the Claude API key is not set (Settings > AI Insights)."
                return
            }
            photoPending = true
            Task { @MainActor in
                aiInsightsState.selectedFoodImage = image
                // The meal's name is sent with the picture: it tells the estimate what it is looking at.
                let photoMealName = (state.atePreset?.name ?? state.ateNewName).trimmingCharacters(in: .whitespacesAndNewlines)
                aiInsightsState.foodDescription = photoMealName.isEmpty
                    ? Self.photoAsk
                    : "The person says this meal is: \(photoMealName). " + Self.photoAsk
                await aiInsightsState.estimateCarbsFromPhoto()
                aiInsightsState.foodDescription = ""
                photoPending = false
                guard let result = aiInsightsState.carbEstimateResult else {
                    photoNote = "Photo kept. The estimate did not come back" + (aiInsightsState.carbEstimateError.map { ": \($0)" } ?? ".")
                    return
                }
                let grams = Double(truncating: result.totalCarbs as NSNumber)
                state.atePhotoGrams = grams
                let raw = result.rawResponse.lowercased()
                var speed = "normal"
                if let range = raw.range(of: "absorption:") {
                    let tail = raw[range.upperBound...].prefix(20)
                    if tail.contains("slow") { speed = "slow" } else if tail.contains("fast") { speed = "fast" }
                }
                // Unified meal plan: the photo (with the name) proposes the carbs, the share counted now and
                // whether it is a long meal. All three stay his to change on step 2.
                if state.planOn {
                    if state.atePresetId == nil, tab == .meal, mealStep == 2, state.planTotal == totalAtPhoto {
                        let percent = Self.planNumber(after: "now_percent:", in: raw)
                        let long = Self.planYes(after: "long_meal:", in: raw)
                        await state.planApplyProposal(grams: grams, nowPercent: percent, long: long)
                        photoNote = "Proposed from the photo: "
                            + Self.planProposalWords(grams: grams, nowPercent: percent, long: long) + ". Change anything."
                    } else if state.atePresetId == nil {
                        // The estimate came back late (the carbs were changed, or the dose step is showing):
                        // it is shown, and nothing is changed.
                        photoNote = "Photo: about \(Int(grams.rounded())) g. Nothing was changed."
                    } else {
                        photoNote = "Photo: about \(Int(grams.rounded())) g."
                    }
                    return
                }
                // A new meal: the photo picks the nearest size and the speed. Both stay yours to change.
                if state.atePresetId == nil {
                    let sizes = ["small", "medium", "large"]
                    let nearest = sizes.min {
                        abs(Double(truncating: state.ateSizeCarbs($0) as NSNumber) - grams)
                            < abs(Double(truncating: state.ateSizeCarbs($1) as NSNumber) - grams)
                    } ?? "medium"
                    state.ateSize = nearest
                    state.ateSpeed = speed
                    photoNote = "Photo: about \(Int(grams.rounded())) g, \(speed). Set to \(nearest), \(speed); change either if you disagree."
                    let text = (result.items.map(\.name).joined(separator: " ") + " " + (result.notes ?? "")).lowercased()
                    photoMatch = presetsOn ? MealPresetStore.shared.all.first { meal in
                        let name = meal.name.lowercased().trimmingCharacters(in: .whitespaces)
                        return name.count >= 4 && text.contains(name)
                    } : nil
                }
            }
        }

        private func strategyLine(_ preset: MealPreset) -> String {
            guard preset.allStrategies.count > 1 else { return preset.usedText }
            let which = state.ateStrategyOnce != nil ? "this meal only" : "default"
            return "Strategy \(preset.currentLetter) (\(which)) · \(preset.usedText)"
        }

        /// The chosen saved meal: its photo button, which strategy doses it, and the way to its page.
        @ViewBuilder private func chosenMealLine(_ preset: MealPreset) -> some View {
            HStack(spacing: 10) {
                Button {
                    openPhoto()
                } label: {
                    if let file = state.atePhotoFile,
                       let image = UIImage(contentsOfFile: MealPresetStore.photoFolder.appendingPathComponent(file).path)
                    {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 46, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                    } else {
                        VStack(spacing: 2) {
                            Image(systemName: "camera")
                            Text("Photo").font(.system(size: 9))
                        }
                        .frame(width: 46, height: 46)
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3])))
                    }
                }
                .buttonStyle(.borderless)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Image(systemName: preset.starred ? "star.fill" : "fork.knife")
                            .font(.caption)
                            .foregroundStyle(preset.starred ? Color.yellow : Color.secondary)
                        Text(preset.name).font(.subheadline.weight(.semibold))
                    }
                    Text(strategyLine(preset))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Details") { mealPageId = preset.id }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                Button {
                    state.ateStrategyOnce = nil
                    state.atePresetId = nil
                    state.atePhotoFile = nil
                    state.atePhotoGrams = nil
                    photoNote = nil
                    mealStep = 1
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove this meal")
            }
            if photoPending {
                Text("Estimating from the photo…").font(.caption).foregroundStyle(.secondary)
            } else if state.atePhotoGrams == nil, let photoNote {
                Text(photoNote).font(.caption).foregroundStyle(.secondary)
            }
            if let grams = state.atePhotoGrams {
                let setGrams = Double(preset.carbsTotal)
                HStack {
                    Text("Photo says about \(Int(grams.rounded())) g. \(preset.name) is set at \(Int(setGrams)) g.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if setGrams > 0, grams < setGrams * 0.85, state.atePortion != "smaller" {
                        Button("Use Smaller") { state.atePortion = "smaller" }.font(.caption).buttonStyle(.borderless)
                    } else if setGrams > 0, grams > setGrams * 1.15, state.atePortion != "bigger" {
                        Button("Use Bigger") { state.atePortion = "bigger" }.font(.caption).buttonStyle(.borderless)
                    }
                }
            }
        }

        /// The Meal tab: a saved meal (starred chips, or the whole list), or a new one by size and
        /// speed, with a photo for either.
        /// How many meals of the last three days have no name yet.
        private func countToName() async -> Int {
            let meals = await AteLoader.load()
            return meals.filter { meal in
                guard let mark = AteNames.shared.mark(for: meal.key) else { return meal.ownName == nil }
                if let name = mark.n, !name.isEmpty { return false }
                if mark.s == "hidden" || mark.s == "forgot" { return false }
                return meal.ownName == nil
            }.count
        }

        private var whatIAteRow: some View {
            Button {
                showWhatIAte = true
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("What I ate").font(.subheadline).fontWeight(.semibold).foregroundStyle(Color.primary)
                        Text(
                            ateToName == 0 ? "everything has a name"
                                : ateToName == 1 ? "1 meal to name" : "\(ateToName) meals to name"
                        )
                        .font(.caption)
                        .foregroundStyle(ateToName == 0 ? Color.secondary : Color.purple)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(ateToName == 0 ? Color(.tertiarySystemFill) : Color.purple.opacity(0.18))
                )
            }
            .buttonStyle(.borderless)
        }

        /// Step 2: which strategy doses this meal, and the way to all of them.
        @ViewBuilder private var strategyRow: some View {
            if let preset = state.atePreset {
                let count = preset.liveStrategies.count
                Section {
                    Button { strategiesFor = preset.id } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Strategy \(preset.currentLetter)" + (state.ateStrategyOnce != nil ? " (this time only)" : ""))
                                    .foregroundStyle(Color.primary)
                                Text(MealStrategiesView.words(preset.asStrategy(preset.currentLetter)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Text(count == 1 ? "1 strategy" : "\(count) strategies").font(.subheadline).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.chart)
                .sheet(isPresented: Binding(get: { strategiesFor != nil }, set: { if !$0 { strategiesFor = nil } })) {
                    if let id = strategiesFor {
                        MealStrategiesView(mealId: id, usingLetter: preset.currentLetter) { letter in
                            // Use this one for the meal being entered; nil means "the default".
                            let stored = MealPresetStore.shared.find(id)
                            state.reloadAtePresets()
                            state.ateStrategyOnce = letter == stored?.currentLetter ? nil : letter
                            strategiesFor = nil
                            Task { await state.ateSelectionChanged() }
                        }
                    }
                }
            }
        }

        /// Step 2, a new meal: the way to change its dosing before the dose (2026-12-13). A saved
        /// meal has `strategyRow` for this; a new one had nothing, so the later entries worked out
        /// from its size and speed could not be touched, and a fast or normal meal could not be
        /// given any. Tapping saves the meal under its name (it is saved at the dose anyway),
        /// picks it, and opens its strategies.
        @ViewBuilder private var newMealDosingRow: some View {
            if presetsOn, state.atePresetId == nil, newMealMode {
                let ready = state.carbs > 0 && !state.ateNewName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Section {
                    Button {
                        guard let id = state.saveNewMealToEditDosing(), let meal = MealPresetStore.shared.find(id) else { return }
                        state.reloadAtePresets()
                        pickMeal(meal)
                        // The sheet hangs off the strategy row, which only appears once the meal is picked.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { strategiesFor = id }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Change the dosing for this meal").foregroundStyle(ready ? Color.primary : Color.secondary)
                                Text("Carbs now, later entries (how many, grams, timing) at any speed, hold, long meal.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!ready)
                } footer: {
                    Text(
                        ready
                            ? "Saves the meal under its name first, with the numbers below. Nothing is logged or dosed until the dose step."
                            : "Needs a name and a size (or carbs) first."
                    )
                }
                .listRowBackground(Color.chart)
            }
        }

        // MARK: - The judge's proposal (2026-12-10)

        /// Puts the proposed strategy on the meal being entered. `makeDefault` also makes it what
        /// Trio fills in from now on. Nothing is dosed here: the dose is confirmed on step 3.
        private func acceptProposal(_ proposal: JudgeProposal, makeDefault: Bool) {
            guard let id = state.atePresetId, let meal = MealPresetStore.shared.find(id),
                  let letter = JudgeStore.shared.accept(proposal, meal: meal, makeDefault: makeDefault) else { return }
            state.reloadAtePresets()
            state.ateStrategyOnce = makeDefault ? nil : letter
            judgeWhy = nil
            judgeTick += 1
            Task { await state.ateSelectionChanged() }
        }

        private func dismissProposal(_ proposal: JudgeProposal) {
            JudgeStore.shared.handle(proposal, action: "notNow")
            judgeWhy = nil
            judgeTick += 1
        }

        /// The dose step's hold switch (staged hold): on by itself when glucose is under the line,
        /// for a slow meal that is not rising, or when falling with insulin on board.
        /// Flipping it off gives the whole bolus now. Held, it goes in two parts or all at once.
        @ViewBuilder private var holdRow: some View {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $state.holdBolus) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Staged hold: wait for the rise")
                        if let reason = state.holdReason {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(state.holdBolus ? Color.secondary : Color.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if state.holdBolus {
                    HStack(spacing: 8) {
                        Button { state.holdStaged = true } label: {
                            mealPill("In two parts", on: state.holdStaged).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                        Button { state.holdStaged = false } label: {
                            mealPill("All at once", on: !state.holdStaged).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                    }
                    Text(holdWords)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        /// What the hold will do, in one line under the choice.
        private var holdWords: String {
            let parts = state.holdParts
            let slow = (state.atePreset?.speedTag ?? state.ateSpeed) == "slow"
            let expiry = Int(slow ? HeldBolusConfig.expirySlowMinutes : HeldBolusConfig.expiryMinutes)
            let amounts = parts.second > 0
                ? "Nothing now. Held: \(parts.first.description) U, then \(parts.second.description) U (less if less is needed). "
                : "Nothing now. Held: at most \(parts.first.description) U (less if less is needed). "
            let rule = HeldBolusConfig.rule(startBG: Double(truncating: state.currentBG as NSNumber), staged: parts.second > 0)
            return amounts + rule
                + " No automatic boluses until the first part goes or glucose is \(Int(HeldBolusConfig.smbResumeAt))."
                + " A low or rescue carbs pause it; nothing is dropped before \(expiry) minutes."
        }

        /// Step 2: the proposal for the chosen meal, if one is waiting.
        @ViewBuilder private var judgeCard: some View {
            if judgeTick >= 0, state.ateStrategyOnce == nil, let id = state.atePresetId,
               let meal = MealPresetStore.shared.find(id), let proposal = JudgeStore.shared.proposal(for: meal)
            {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\u{2726} Try a new strategy").font(.headline)
                            Spacer()
                            Text(proposal.uses.count == 1 ? "from 1 meal" : "from \(proposal.uses.count) meals")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(proposal.headline).font(.subheadline)
                        ForEach(Array(proposal.changes(from: meal).enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .top) {
                                Text(line.label).font(.subheadline)
                                Spacer()
                                Text(line.text).font(.subheadline.weight(.semibold)).multilineTextAlignment(.trailing)
                            }
                        }
                        if let warn = proposal.warn, !warn.isEmpty {
                            Text(warn).font(.caption).foregroundStyle(Color.orange)
                        }
                        if let expect = proposal.expectWords {
                            Text(expect + (proposal.confirmed == true ? " \u{2713} checked twice" : ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button { acceptProposal(proposal, makeDefault: true) } label: {
                            Text("Use it and make it the default")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple))
                                .foregroundStyle(Color.white)
                        }
                        .buttonStyle(.borderless)
                        Button { acceptProposal(proposal, makeDefault: false) } label: {
                            Text("Use it this time only")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill)))
                                .foregroundStyle(Color.primary)
                        }
                        .buttonStyle(.borderless)
                        HStack(spacing: 8) {
                            Button { judgeWhy = proposal } label: { mealPill("Why?").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderless)
                            Button { dismissProposal(proposal) } label: { mealPill("Not now").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Color.purple.opacity(0.16))
                .sheet(isPresented: Binding(get: { judgeWhy != nil }, set: { if !$0 { judgeWhy = nil } })) {
                    if let why = judgeWhy {
                        JudgeWhyView(
                            proposal: why,
                            onDefault: { acceptProposal(why, makeDefault: true) },
                            onOnce: { acceptProposal(why, makeDefault: false) },
                            onNotNow: { dismissProposal(why) }
                        )
                    }
                }
            }
        }

        // MARK: - The Meal flow in three steps (2026-12-10)

        /// A saved meal chosen on step 1 (or from the full list): fill it in and go to "how much".
        private func pickMeal(_ meal: MealPreset) {
            state.ateStrategyOnce = nil
            state.ateSize = nil
            state.ateSpeed = nil
            state.atePresetId = meal.id
            state.planFilledFor = nil
            newMealMode = false
            mealSearch = ""
            // Always stops at "how much": the portion, the carbs this time, the time and the later
            // entries are his to look at before the dose. (It used to skip to the dose for a saved
            // meal with no proposal waiting; he called that wrong, 2026-12-11.)
            mealStep = 2
            // The meal section that normally reacts to this is not on screen during step 1.
            Task { @MainActor in
                await state.ateSelectionChanged()
            }
        }

        /// A strategy that holds the bolus switches Hold on; it stays yours to switch off.
        private func applyStrategyHold() {
            if state.atePreset?.hold == true, state.canHoldBolus {
                state.holdBolus = true
                state.holdPercent = 100
                state.holdStaged = true
            }
        }

        /// A new meal, by the name typed (or none): size and speed are chosen on step 2.
        private func startNewMeal(named name: String, propose: Bool = true) {
            state.ateStrategyOnce = nil
            state.atePresetId = nil
            state.ateNewName = String(name.prefix(MealPreset.nameLimit))
            state.planFilledFor = nil
            newMealMode = true
            mealSearch = ""
            mealStep = 2
            let asked = name.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                await state.ateSelectionChanged()
                // Unified meal plan: a proposal from the name alone (carbs, share now, long or not).
                guard state.planOn, propose, !asked.isEmpty, AIInsightsConfig.Config.isAPIKeyConfigured else { return }
                planNamePending = true
                photoNote = nil
                let answer = await aiInsightsState.proposeMeal(named: asked)
                planNamePending = false
                // Only if this is still the same new meal and nothing has been typed or photographed since.
                guard let raw = answer?.lowercased(), state.atePresetId == nil, state.ateNewName == asked, mealStep == 2,
                      state.planTotal == 0, state.atePhotoGrams == nil, state.atePhotoFile == nil else { return }
                let grams = Self.planNumber(after: "carbs_grams:", in: raw)
                let percent = Self.planNumber(after: "now_percent:", in: raw)
                let long = Self.planYes(after: "long_meal:", in: raw)
                guard grams != nil || percent != nil || long != nil else { return }
                await state.planApplyProposal(grams: grams, nowPercent: percent, long: long)
                photoNote = "Proposed from the name: "
                    + Self.planProposalWords(grams: grams, nowPercent: percent, long: long) + ". Change anything."
            }
        }

        /// Saved meals for step 1: what matches the search, else the ones eaten most recently.
        private var stepOneMeals: [MealPreset] {
            let all = MealPresetStore.shared.all
            let query = mealSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !query.isEmpty {
                return Array(
                    all.filter { $0.name.lowercased().contains(query) }
                        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                        .prefix(8)
                )
            }
            // Most recently eaten first; a meal saved ahead and not eaten yet counts from when it was saved.
            func last(_ meal: MealPreset) -> Date {
                meal.useLog?.map(\.date).max() ?? (meal.uses == 0 && meal.updatedAt > Date().addingTimeInterval(-7 * 86400) ? meal.updatedAt : .distantPast)
            }
            return Array(all.sorted { last($0) > last($1) }.prefix(5))
        }

        private func stepMealText(_ meal: MealPreset) -> String {
            let later = meal.portions * meal.portionGrams
            return later > 0 ? "\(meal.carbsNow) + \(later) g" : "\(meal.carbsNow) g"
        }

        /// The top of the page: where you are in the Meal flow, or the way back to it.
        // MARK: - Unified meal plan: step 2 and the wait switch (2026-12-13)

        private func planQuick(_ label: String, _ delta: Decimal) -> some View {
            Button {
                Task { await state.planSetTotal(state.planTotal + delta) }
            } label: {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.borderless)
        }

        private func planSize(_ name: String, _ grams: Int) -> some View {
            Button {
                Task { await state.planSetTotal(Decimal(grams)) }
            } label: {
                VStack(spacing: 1) {
                    Text(name).font(.subheadline.weight(.semibold))
                    Text("\(grams) g").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.borderless)
        }

        // ---- Step 1 --------------------------------------------------------------------------------

        private func planMealSplit(_ meal: MealPreset) -> String {
            let later = meal.portions * meal.portionGrams
            guard later > 0 else { return "All now" }
            return "\(meal.carbsNow) g now, \(later) g later in \(meal.portions)"
        }

        private func planBigButton(_ title: String, back: Color, front: Color, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(front)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(back)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.borderless)
        }

        /// Step 1 of the unified plan: a new meal by name (with an optional photo), a saved meal, or
        /// one of the three things that need no meal.
        private var planStepOne: AnyView {
            let query = mealSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let meals = stepOneMeals
            let name = planNewName.trimmingCharacters(in: .whitespacesAndNewlines)
            return AnyView(Group {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "plus").foregroundStyle(Color.blue)
                        TextField("Type its name", text: $planNewName)
                            .focused($ateNameFocused)
                            .submitLabel(.done)
                            .onSubmit { ateNameFocused = false }
                    }
                    Button {
                        ateNameFocused = false
                        startNewMeal(named: name, propose: false)
                        openPhoto()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Add a photo (optional)").foregroundStyle(name.isEmpty ? Color.secondary : Color.primary)
                                Text(name.isEmpty ? "Type the name first: it is sent with the picture." : "The name is sent with it. Proposes the carbs.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "camera").font(.title3).foregroundStyle(name.isEmpty ? Color.secondary : Color.blue)
                        }
                    }
                    .disabled(name.isEmpty)
                } header: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("What are you eating?").font(.title3.weight(.bold)).foregroundStyle(Color.primary).textCase(nil)
                        Text("New meal")
                    }
                }
                .listRowBackground(Color.chart)

                Section(header: Text("Or pick a saved meal")) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search saved meals", text: $mealSearch)
                            .submitLabel(.done)
                        if !mealSearch.isEmpty {
                            Button { mealSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    ForEach(meals) { meal in
                        Button { pickMeal(meal) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(meal.name).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                                    Text(planMealSplit(meal) + (JudgeStore.shared.proposal(for: meal) != nil ? " \u{00B7} new idea" : ""))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(meal.carbsNow + meal.portions * meal.portionGrams) g").foregroundStyle(Color.blue)
                            }
                        }
                    }
                    if query.isEmpty {
                        Button { showSavedMeals = true } label: {
                            HStack {
                                Text("All meals A to Z")
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote)
                            }
                        }
                    }
                }
                .listRowBackground(Color.chart)

                Section(header: Text("Without a meal")) {
                    HStack(spacing: 8) {
                        planBigButton("Rescue carbs", back: Color.orange.opacity(0.22), front: Color.orange) {
                            tab = .rescue
                            Task { await state.planLeaveMealFlow() }
                        }
                        planBigButton("Just bolus", back: Color.blue.opacity(0.25), front: Color.blue) {
                            tab = .bolus
                            Task { await state.planLeaveMealFlow() }
                        }
                        planBigButton("Just carbs", back: Color(.tertiarySystemFill), front: Color.primary) {
                            tab = .carbs
                            Task { await state.planLeaveMealFlow() }
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                if ateToName > 0 {
                    Section {
                        Button { showWhatIAte = true } label: {
                            HStack {
                                Text(ateToName == 1 ? "1 meal to name" : "\(ateToName) meals to name").foregroundStyle(Color.purple)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listRowBackground(Color.chart)
                }

                Section {
                    Button {
                        ateNameFocused = false
                        startNewMeal(named: name)
                    } label: {
                        Text(name.isEmpty ? "Next: new meal" : "Next: \(name), new meal")
                            .font(.headline)
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: 35)
                    }
                    .listRowBackground(Color(.systemBlue))
                } header: {
                    Text("Nothing is saved until you log on step 3.")
                        .font(.caption)
                        .textCase(nil)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            })
        }

        // ---- Step 2 --------------------------------------------------------------------------------

        /// The meal's name as the title, with the photo and Details.
        private var planTitleRow: some View {
            let preset = state.atePreset
            let title = preset?.name ?? (state.ateNewName.isEmpty ? "New meal" : state.ateNewName)
            let under: String = {
                guard let preset else { return "New meal: saved when you log it" }
                return preset.uses == 0 ? "Saved meal, not eaten yet"
                    : (preset.uses == 1 ? "Saved meal, eaten once" : "Saved meal, eaten \(preset.uses) times")
            }()
            return VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title2.weight(.bold)).foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                        Text(under).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { openPhoto() } label: {
                        Image(systemName: state.atePhotoFile == nil ? "camera" : "checkmark.circle.fill").font(.title3)
                    }
                    .buttonStyle(.borderless)
                    if let preset {
                        Button("Details") { mealPageId = preset.id }
                            .buttonStyle(.borderless)
                            .padding(.leading, 10)
                    }
                }
                if photoPending {
                    Text("Estimating from the photo\u{2026}").font(.caption).foregroundStyle(.secondary)
                } else if planNamePending {
                    Text("Proposing from the name\u{2026}").font(.caption).foregroundStyle(.secondary)
                } else if let note = photoNote {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        /// Asked once for a saved meal that carries the old slow split's extra.
        private func planExtraCard(_ question: (typed: Int, saved: Int)) -> some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Asked once for this meal").font(.subheadline.weight(.semibold)).foregroundStyle(Color.orange)
                    Text("It was saved as \(question.saved) g for the \(question.typed) g you typed: the old slow split added half again to the later carbs.")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button {
                            Task { await state.planAnswerExtra(useTyped: true) }
                        } label: {
                            Text("Use \(question.typed) g")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color.blue)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.borderless)
                        Button {
                            Task { await state.planAnswerExtra(useTyped: false) }
                        } label: {
                            Text("Keep \(question.saved) g")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color(.tertiarySystemFill))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.borderless)
                    }
                    Text("Using \(question.typed) g changes the saved meal: the extra comes off its later carbs. Keeping \(question.saved) g leaves it as it is.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Color.chart)
        }

        /// Step 2 of the unified plan, laid out as in the mock-up.
        private var planStepTwo: AnyView {
            AnyView(Group {
                Section { planTitleRow }
                    .task(id: state.atePresetId ?? "") {
                        JudgeConfig.migrateOnce()
                        // A saved meal eaten more than 8 hours ago gets its result filled in, for "Last time".
                        guard state.planOn, let id = state.atePresetId else { return }
                        if await MealGlucose.scoreMeal(id) {
                            state.reloadAtePresets()
                            await state.planRecheckFast()
                            lastTimeTick += 1
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                judgeCard
                planLastTimeSection
                if let question = state.planExtraQuestion { planExtraCard(question) }
                planEntrySection
                Section { timeRow }.listRowBackground(Color.chart)
                stepNext
            })
        }

        /// "Last time": shown for a saved meal eaten before, unless the meal judge's card is showing.
        @ViewBuilder private var planLastTimeSection: some View {
            let settings = PlanConfig.settings
            if lastTimeTick >= 0, settings.lastTimeOn, state.ateStrategyOnce == nil, let id = state.atePresetId,
               let meal = MealPresetStore.shared.find(id), JudgeStore.shared.proposal(for: meal) == nil,
               let use = state.planLastUse(meal)
            {
                let carbs = use.enteredGrams ?? (use.carbsNow + use.carbsLater)
                let result = LastTimeResult(
                    carbs: carbs, peak: use.peak ?? 0, peakMinutes: use.peakMinutes, minutesAbove180: use.minutesAbove180 ?? 0,
                    lowest: use.lowest ?? 100, lowestMinutes: use.lowestMinutes, rescueGrams: use.rescueGrams ?? 0,
                    curve: use.curve, ratio: use.ratio
                )
                let saved = meal.typedTotal ?? (meal.carbsNow + meal.portions * meal.portionGrams)
                Section {
                    PlanLastTimeCard(
                        use: use, carbs: carbs,
                        advice: PlanEngine.lastTimeAdvice(
                            result, hasLater: meal.portions > 0, current: Double(saved), ratioNow: RatioAt.value(), settings
                        ),
                        settings: settings,
                        savedTotal: saved == Int(carbs.rounded()) ? nil : saved,
                        fast: PlanEngine.isFast([use.early ?? []], settings),
                        answered: state.planLastTimeAnswer(use),
                        onUse: { total, later in
                            Task {
                                await state.planUseLastTime(use: use, total: total, later: later)
                                lastTimeTick += 1
                            }
                        },
                        onKeep: {
                            state.planKeepLastTime(use)
                            lastTimeTick += 1
                        },
                        onAllNow: {
                            Task {
                                await state.planUseLastTime(use: use, total: saved, later: false, allNow: true)
                                lastTimeTick += 1
                            }
                        },
                        fastAlready: state.planFast != nil || meal.portions == 0
                    )
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
        }

        /// Carbs in all, the Now and Later slider, the Long meal switch, the later schedule.
        @ViewBuilder private var planEntrySection: some View {
            let sizes = MealPlanConfig.current
            let total = Double(truncating: state.planTotal as NSNumber)
            let share = planShareDraft ?? state.planShare
            let nowGrams = planShareDraft == nil ? Int(truncating: state.carbs as NSNumber) : Int((total * share).rounded())
            let laterGrams = max(0, Int(total.rounded()) - nowGrams)
            Section(header: Text("Carbs in all")) {
                VStack(spacing: 10) {
                    HStack(spacing: 6) {
                        planQuick("\u{2212}10", -10)
                        planQuick("\u{2212}5", -5)
                        HStack(spacing: 4) {
                            TextField(
                                "0",
                                value: Binding<Decimal>(
                                    get: { state.planTotal },
                                    set: { value in Task { await state.planSetTotal(value) } }
                                ),
                                format: .number
                            )
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .font(.title.weight(.bold))
                            .foregroundStyle(Color.orange)
                            .focused($ateNameFocused)
                            Text("g").foregroundStyle(Color.orange)
                        }
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange, lineWidth: 1.5))
                        planQuick("+5", 5)
                        planQuick("+10", 10)
                    }
                    HStack(spacing: 8) {
                        planSize("Small", sizes.gramsSmall)
                        planSize("Medium", sizes.gramsMedium)
                        planSize("Large", sizes.gramsLarge)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Color.chart)

            Section(header: Text("Now and later")) {
                VStack(spacing: 6) {
                    if state.planFast != nil {
                        Text(
                            state.planShareTouched ? "You split it. It rose fast last time."
                                : "Fast meal: all counted now. Move the slider to split it anyway."
                        )
                        .font(.subheadline).foregroundStyle(Color.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Now").font(.caption).foregroundStyle(.secondary)
                            Text("\(nowGrams) g").font(.title2.weight(.bold)).foregroundColor(.orange)
                                + Text("  \(Int((share * 100).rounded()))%").font(.subheadline).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("Later").font(.caption).foregroundStyle(.secondary)
                            Text("\(laterGrams) g").font(.title2.weight(.bold))
                        }
                    }
                    Slider(
                        value: Binding<Double>(get: { planShareDraft ?? state.planShare }, set: { planShareDraft = $0 }),
                        in: 0 ... 1,
                        step: 0.05,
                        onEditingChanged: { editing in
                            guard !editing, let value = planShareDraft else { return }
                            Task {
                                await state.planSetShare(value)
                                planShareDraft = nil
                            }
                        }
                    )
                    HStack {
                        Text("All later: slowest").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("All now: fastest").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Color.chart)

            Section {
                Toggle(isOn: Binding<Bool>(get: { state.planLong }, set: { value in Task { await state.planSetLong(value) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Long meal")
                        Text(planLongWords).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .listRowBackground(Color.chart)

            let later = state.planLater
            if !later.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Later schedule").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button(planScheduleOpen ? "Done" : "Change") { planScheduleOpen.toggle() }
                                .buttonStyle(.borderless)
                        }
                        Text(planScheduleLine(later)).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                        Text(planScheduleWords).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    if planScheduleOpen {
                        Stepper("Portions: \(max(1, state.planCount))", value: $state.planCount, in: 1 ... 10)
                        Stepper("First after: \(state.planFirst) min", value: $state.planFirst, in: 0 ... 240, step: 15)
                        Stepper("Then every: \(state.planGap) min", value: $state.planGap, in: 15 ... 120, step: 5)
                    }
                } footer: {
                    Text("What you type is what is entered: nothing is added.")
                }
                .listRowBackground(Color.chart)
            }
        }

        /// "3 x 18 g at 3:52 PM, 4:37 PM, 5:22 PM", or each portion when they differ.
        private func planScheduleLine(_ later: [(grams: Double, minutes: Int)]) -> String {
            let times = later.map { laterClock($0.minutes) }.joined(separator: ", ")
            let grams = later.map { Int($0.grams.rounded()) }
            if Set(grams).count == 1, let each = grams.first { return "\(later.count) x \(each) g at \(times)" }
            return grams.map { "\($0) g" }.joined(separator: ", ") + " at " + times
        }

        // ---- Step 3 --------------------------------------------------------------------------------

        /// The dose step of the unified plan (the Meal flow's step 3).
        private var planDoseStep: Bool { state.planOn && tab == .meal && mealStep == 3 }

        private func planStat(_ title: String, _ value: String, _ under: String, _ color: Color) -> some View {
            VStack(spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title3.weight(.bold)).foregroundStyle(color)
                Text(under).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }

        /// The top of the dose step: the title, then glucose with its trend, insulin on board and carbs on board.
        private var planDoseTop: AnyView {
            let glucose = state.currentBG > 0 ? "\(Int(truncating: state.currentBG as NSNumber))" : "--"
            let iob = formatter.string(from: Double(truncating: state.iob as NSNumber) as NSNumber) ?? "0"
            return AnyView(Group {
                Section {
                    HStack(spacing: 0) {
                        planStat("Glucose", glucose, state.planTrendWord.isEmpty ? " " : state.planTrendWord, Color.primary)
                        Divider()
                        planStat("Insulin on board", "\(iob) U", "IOB", Color.insulin)
                        Divider()
                        planStat("Carbs on board", "\(state.cob) g", "COB", Color.orange)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("The dose").font(.title2.weight(.bold)).foregroundStyle(Color.primary).textCase(nil)
                }
                .listRowBackground(Color.chart)
            })
        }

        /// The recommendation and the bolus; on the unified plan's dose step it is the "Now" card,
        /// with the carbs entered now above and the give or wait choice under the bolus.
        private var doseSection: AnyView {
            AnyView(
                Section {
                    if tab == .carbs {
                        doseBanners
                    }
                    if planDoseStep {
                        HStack {
                            Text("Carbs entered now")
                            Spacer()
                            Text("\(state.carbs.description) g").fontWeight(.semibold).foregroundStyle(Color.orange)
                        }
                    }
                    recommendationAndBolus
                    if (planDoseStep && state.planActive) || (state.planOn && tab == .carbs),
                       state.amount > 0, state.carbs > 0, !state.externalInsulin
                    {
                        planWaitBlock
                    }
                    if tab == .bolus {
                        timeRow
                    }
                    if tab != .meal {
                        externalRow
                    }
                } header: {
                    if planDoseStep { Text("Now").foregroundStyle(Color.orange) }
                }
                .listRowBackground(Color.chart)
            )
        }

        /// The "Later" card of the dose step: each portion with its clock time.
        private var planLaterCard: AnyView {
            let later = state.planLater
            let settings = PlanConfig.settings
            let ends = state.date.addingTimeInterval((state.planLong ? settings.longHours : settings.planHours) * 3600)
            return AnyView(Group {
                if !later.isEmpty {
                    Section {
                        ForEach(Array(later.enumerated()), id: \.offset) { _, entry in
                            HStack {
                                Text("\(Int(entry.grams.rounded())) g")
                                Spacer()
                                Text(laterClock(entry.minutes)).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Later").foregroundStyle(Color.orange)
                    } footer: {
                        Text("The loop doses for each as it goes in. Ends \(Self.clockFormatter.string(from: ends)).")
                    }
                    .listRowBackground(Color.chart)
                }
            })
        }

        private var planLongWords: String {
            let s = PlanConfig.settings
            return "Like Indian or pasta. Later carbs wait under \(Int(s.longLine)), none early in the first \(Int(s.longSoonerNotBeforeMinutes)) minutes, ends after \(Self.planHours(s.longHours)) h."
        }

        private static func planHours(_ value: Double) -> String {
            value == value.rounded() ? "\(Int(value))" : String(format: "%.1f", value)
        }

        private var planScheduleWords: String {
            let s = PlanConfig.settings
            let line = Int(state.planLong ? s.longLine : s.laterLine)
            let hours = Self.planHours(state.planLong ? s.longHours : s.planHours)
            let wanted = Int((Double(truncating: state.planTotal as NSNumber) - Double(truncating: state.carbs as NSNumber)).rounded())
            let scheduled = Int(state.planLater.reduce(0.0) { $0 + $1.grams }.rounded())
            let trimmed = wanted > scheduled
                ? " The limit on later carbs is \(scheduled) g here: \(wanted - scheduled) g of what you typed is not scheduled."
                : ""
            return "Each goes in at its time if glucose is \(line) or more and not falling. Early if rising fast or stuck at \(Int(s.stuckLevel)). After these, more go in only at \(Int(s.afterLevel)) or more. Ends after \(hours) h." + trimmed
        }

        /// Give the Now bolus at once, or let it wait for the rise: what will happen, then the switch.
        @ViewBuilder private var planWaitRow: some View {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.planWait ? "Waits for the rise" : (state.planPodBusy ? "Goes when the pod is free" : "Given now"))
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.insulin)
                    Text(planWaitWords)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.insulin.opacity(0.18))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Picker(
                    "Now bolus",
                    selection: Binding<Bool>(
                        get: { state.planWait },
                        set: { value in
                            state.planWait = value
                            state.planWaitTouched = true
                        }
                    )
                ) {
                    Text("Give now").tag(false)
                    Text("Wait for the rise").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(state.forecastHeld)
            }
            .padding(.vertical, 4)
        }

        private var planWaitWords: String {
            let s = PlanConfig.settings
            guard state.planWait else {
                if state.planPodBusy {
                    return "The pod is busy with another bolus. This one goes as soon as it is free: never more than you approve here, less if less is called for by then."
                }
                return state.planWaitWhy.isEmpty
                    ? "The bolus is given when you log."
                    : "The bolus is given when you log. You switched it: it would wait because \(state.planWaitWhy)."
            }
            let why = state.planWaitWhy.isEmpty ? "you switched it on" : state.planWaitWhy
            let locked = state.forecastHeld ? " It cannot be given now." : ""
            return "Waits for the rise: \(why).\(locked) Never while the forecast is under \(Int(s.forecastStop)).\(s.turnOn ? " \(Int(s.turnPercent))% goes when glucose turns up (two readings up, \(Int(s.turnUp)) or more, from \(Int(s.turnFloor))); the rest at \(Int(s.restLevel)) and up \(Int(s.restRise)) in 15 minutes." : "") Or all at \(Int(s.goRisingAt)) rising, or after \(Int(s.clockMinutes)) minutes if \(Int(s.clockLevel)) or more. Less if less is called for; the rest keeps waiting. No automatic boluses until it goes or glucose is \(Int(s.smbBackAt)). A low or rescue pauses it; nothing is dropped."
        }

        @ViewBuilder private var stepHeader: some View {
            Section {
                HStack(spacing: 10) {
                    if tab != .meal || mealStep > 1 {
                        Button {
                            if tab != .meal {
                                tab = .meal
                                mealStep = 1
                            } else {
                                mealStep -= 1
                                if state.planWaitFrozen {
                                    state.planWaitFrozen = false
                                    state.planEvaluateWait()
                                }
                            }
                        } label: {
                            Label("Back", systemImage: "chevron.left").labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.borderless)
                    }
                    Spacer()
                    if tab == .meal {
                        HStack(spacing: 6) {
                            ForEach(1 ... 3, id: \.self) { index in
                                Capsule()
                                    .fill(index <= mealStep ? Color.accentColor : Color(.tertiarySystemFill))
                                    .frame(width: 26, height: 4)
                            }
                        }
                    } else {
                        Text(tab == .carbs ? "Carbs only" : tab == .bolus ? "Bolus only" : "Rescue")
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    // Balances the Back button so the middle stays centred.
                    if tab != .meal || mealStep > 1 {
                        Label("Back", systemImage: "chevron.left").labelStyle(.titleAndIcon).hidden()
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }

        /// Step 2, between the meal and the time: the unified plan's entry (carbs in all, the Now and
        /// Later slider, the Long tick, the schedule), or the earlier rows. Type-erased to keep the
        /// page's view type shallow (see the note in `body`).
        private var stepTwoMiddle: AnyView {
            AnyView(Group {
                strategyRow
                newMealDosingRow
                stepLater
            })
        }

        /// The give or wait choice of the unified plan. Type-erased, as above.
        private var planWaitBlock: AnyView { AnyView(planWaitRow) }

        @ViewBuilder private var mealFlow: some View {
            if mealStep == 1 {
                stepOneAny
            } else if mealStep == 2 {
                stepTwoAny
            } else {
                stepThreeTopAny
            }
        }

        // Each step is type-erased, unified plan or earlier screens, to keep this page's view type shallow.
        private var stepOneAny: AnyView { state.planOn ? planStepOne : AnyView(stepWhat) }

        private var stepTwoAny: AnyView {
            if state.planOn { return planStepTwo }
            return AnyView(Group {
                judgeCard
                mealSection
                stepTwoMiddle
                Section { timeRow }.listRowBackground(Color.chart)
                stepNext
            })
        }

        private var stepThreeTopAny: AnyView { state.planOn ? planDoseTop : AnyView(stepSummary) }

        /// Step 1: what are you eating? Search, the most recent meals, a new one, or something else.
        @ViewBuilder private var stepWhat: some View {
            let query = mealSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let meals = presetsOn ? stepOneMeals : []
            if let saved = savedForLater {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Saved: \(saved)").fontWeight(.semibold)
                        Text("Not logged. Pick it here when you eat it.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.green.opacity(0.18))
            }
            Section(header: Text("What are you eating?").textCase(nil).font(.headline).foregroundStyle(Color.primary)) {
                if presetsOn {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search or type a new meal", text: $mealSearch)
                            .focused($ateNameFocused)
                            .submitLabel(.done)
                            .onSubmit { ateNameFocused = false }
                        if !mealSearch.isEmpty {
                            Button { mealSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    if !query.isEmpty, !meals.contains(where: { $0.name.caseInsensitiveCompare(query) == .orderedSame }) {
                        Button { startNewMeal(named: query) } label: {
                            Label("New meal \u{201C}\(query)\u{201D}", systemImage: "plus")
                        }
                    }
                    ForEach(meals) { meal in
                        Button { pickMeal(meal) } label: {
                            HStack {
                                Text(meal.name).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                                if meal.uses == 0 {
                                    Text("saved, not eaten yet").font(.caption2.weight(.semibold)).foregroundStyle(Color.purple)
                                }
                                if JudgeStore.shared.proposal(for: meal) != nil {
                                    Text("\u{2726} new idea")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.purple.opacity(0.22)))
                                        .foregroundStyle(Color.purple)
                                }
                                Spacer()
                                Text(stepMealText(meal)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if query.isEmpty {
                        Button { showSavedMeals = true } label: {
                            HStack {
                                Text("All meals A to Z")
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote)
                            }
                        }
                        Button { startNewMeal(named: "") } label: { Label("New meal", systemImage: "plus") }
                    }
                } else {
                    Button { startNewMeal(named: "") } label: { Label("A meal, by size and speed", systemImage: "fork.knife") }
                }
            }
            .listRowBackground(Color.chart)

            Section(header: Text("Something else")) {
                HStack(spacing: 8) {
                    Button { state.planActive = false; state.planFilledFor = nil; tab = .carbs } label: { mealPill("Just carbs").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderless)
                    Button { state.planActive = false; state.planFilledFor = nil; tab = .bolus } label: { mealPill("Just a bolus").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderless)
                    Button { state.planActive = false; state.planFilledFor = nil; tab = .rescue } label: { mealPill("Rescue").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderless)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if ateToName > 0 {
                Section {
                    Button { showWhatIAte = true } label: {
                        HStack {
                            Text(ateToName == 1 ? "1 meal to name" : "\(ateToName) meals to name")
                                .foregroundStyle(Color.purple)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.chart)
            }
        }

        /// The carbs that will be entered later for this meal, each with its clock time.
        private var laterEntries: [(grams: Double, minutes: Int)] {
            if state.planOn { return state.planLater }
            return (state.atePresetSplit ?? state.slowMealSplit)?.later ?? []
        }

        private static let clockFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            return formatter
        }()

        private func laterClock(_ minutes: Int) -> String {
            Self.clockFormatter.string(from: state.date.addingTimeInterval(Double(minutes) * 60))
        }

        private var laterTotalText: String {
            let later = Int(laterEntries.reduce(0.0) { $0 + $1.grams }.rounded())
            let now = Int(truncating: state.carbs as NSNumber)
            return "\(now + later) g in all. Smaller or bigger changes these too."
        }

        private var stepMealName: String {
            if let preset = state.atePreset { return preset.name }
            if !state.ateNewName.isEmpty { return state.ateNewName }
            if let size = state.ateSize { return size + " meal" }
            return "Meal"
        }

        /// Nothing to dose yet: no saved meal, no size, no carbs.
        private var stepNothingChosen: Bool {
            if state.planOn, state.planTotal > 0 { return false }
            return state.carbs == 0 && state.atePresetId == nil && state.ateSize == nil
        }

        /// Step 2: the later carb entries, listed.
        @ViewBuilder private var stepLater: some View {
            let later = laterEntries
            if !later.isEmpty {
                Section(
                    header: Text(MealPlanConfig.autoEnabled ? "Entered later for you" : "Later carbs (recorded only)"),
                    footer: Text(laterTotalText)
                ) {
                    ForEach(Array(later.enumerated()), id: \.offset) { _, entry in
                        HStack {
                            Text("\(Int(entry.grams.rounded())) g")
                            Spacer()
                            Text(laterClock(entry.minutes)).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.chart)
            }
        }

        /// Step 2: on to the dose.
        private var stepNext: some View {
            Section {
                Button {
                    applyStrategyHold()
                    if state.planOn {
                        // Worked out once more, then kept as shown while the dose step is on screen.
                        state.planEvaluateWait()
                        state.planWaitFrozen = true
                    }
                    mealStep = 3
                } label: {
                    Text(state.planOn ? "Next: the dose" : "Next: dose")
                        .font(.headline)
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: 35)
                }
                .disabled(stepNothingChosen)
                .listRowBackground(stepNothingChosen ? Color(.systemGray) : Color(.systemBlue))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                // A new meal can be set up ahead of time: saved with these numbers, nothing logged.
                if presetsOn, state.atePresetId == nil, newMealMode, !state.planOn {
                    let ready = state.carbs > 0 && !state.ateNewName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        guard let name = state.saveNewMealForLater() else { return }
                        savedForLater = name
                        state.ateSize = nil
                        state.ateSpeed = nil
                        state.ateNewName = ""
                        newMealMode = false
                        mealStep = 1
                        Task { await state.ateSelectionChanged() }
                    } label: {
                        Text("Save for later, log nothing").frame(maxWidth: .infinity, alignment: .center)
                    }
                    .disabled(!ready)
                }
            } footer: {
                if presetsOn, state.atePresetId == nil, newMealMode, !state.planOn {
                    Text("\u{201C}Save for later\u{201D} keeps the meal with these numbers: no carbs, no insulin, nothing in History. It needs a name and a size.")
                }
            }
        }

        /// Step 3: what is being logged, above the forecast, the dose and the Hold switch.
        @ViewBuilder private var stepSummary: some View {
            let later = laterEntries
            Section {
                HStack {
                    Text(stepMealName)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Text("\(state.carbs.description) g now").foregroundStyle(.secondary)
                }
                if !later.isEmpty {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Entered later")
                            Text(later.map { laterClock($0.minutes) }.joined(separator: " \u{00B7} "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(later.count) \u{00D7} \(Int((later.first?.grams ?? 0).rounded())) g").foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(Color.chart)
        }

        private var mealSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if let preset = state.atePreset {
                        chosenMealLine(preset)
                        if !state.planOn {
                            ateChipRow(["smaller", "usual", "bigger"], selection: $state.atePortion)
                        }
                    } else if !presetsOn || newMealMode {
                        Button {
                            openPhoto()
                        } label: {
                            HStack {
                                Image(systemName: state.atePhotoFile == nil ? "camera" : "checkmark.circle.fill")
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(state.atePhotoFile == nil ? "Take a photo" : "Photo kept with this meal")
                                        .font(.subheadline.weight(.semibold))
                                    Text(
                                        photoPending ? "Estimating from the photo…"
                                            : (photoNote ?? "picks a size and speed for you, and is kept with the meal")
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.borderless)
                        if let match = photoMatch {
                            Button {
                                state.ateSize = nil
                                state.ateSpeed = nil
                                state.ateStrategyOnce = nil
                                state.atePresetId = match.id
                                newMealMode = false
                                photoMatch = nil
                            } label: {
                                mealPill("Looks like \(match.name): use it", on: true)
                            }
                            .buttonStyle(.borderless)
                        }
                        if !state.planOn {
                            ateChipRow(["small", "medium", "large"], selection: $state.ateSize)
                            ateChipRow(["fast", "normal", "slow"], selection: $state.ateSpeed)
                        }
                        if presetsOn {
                            HStack {
                                TextField("Name it to save it (optional)", text: $state.ateNewName)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.subheadline)
                                    .focused($ateNameFocused)
                                    .submitLabel(.done)
                                    .onSubmit { ateNameFocused = false }
                                if ateNameFocused {
                                    Button("Done") { ateNameFocused = false }
                                        .buttonStyle(.borderless)
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                        }
                    }
                    if !state.planOn {
                        Text(ateSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ateNudgeRow
                    }
                }
                .padding(.vertical, 4)
                .onChange(of: state.ateSize) { _, _ in ateNameFocused = false }
                .onChange(of: state.ateSpeed) { _, _ in ateNameFocused = false }
                .onChange(of: state.atePresetId) { _, _ in
                    Task { await state.ateSelectionChanged() }
                }
                .onChange(of: state.ateStrategyOnce) { _, _ in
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

        private func saveRescue(_ preset: RescuePreset) {
            var settings = state.settingsManager.settings
            if let index = settings.rescuePresets.firstIndex(where: { $0.id == preset.id }) {
                settings.rescuePresets[index] = preset
            } else {
                settings.rescuePresets.append(preset)
            }
            state.settingsManager.settings = settings
            rescueList = settings.rescuePresets
        }

        private func deleteRescue(_ preset: RescuePreset) {
            var settings = state.settingsManager.settings
            settings.rescuePresets.removeAll { $0.id == preset.id }
            state.settingsManager.settings = settings
            rescueList = settings.rescuePresets
        }

        /// The Rescue tab (2026-12-14, as in the mock-up): one card per rescue food with half, one, one
        /// and a half and two of the item. One tap logs it and goes back to Trio's main screen.
        @ViewBuilder private var rescueSection: some View {
            Section {
                HStack {
                    Text(state.currentBG > 0 ? "\(Int(truncating: state.currentBG as NSNumber))" : "–")
                        .font(.headline).foregroundStyle(state.currentBG > 0 && state.currentBG < 80 ? Color.red : Color.primary)
                    Text(state.planTrendWord.isEmpty ? "" : "and \(state.planTrendWord)").foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "IOB %.1f U", Double(truncating: state.iob as NSNumber))).font(.caption).foregroundStyle(.secondary)
                }
            }
            .listRowBackground(state.currentBG > 0 && state.currentBG < 80 ? Color.red.opacity(0.12) : Color.chart)
            // When it was eaten: the meal flow's time row. "Now" until tapped, then 15-minute steps,
            // never later than now (owner, 2026-12-20, as in the mock-up "Rescue with a time").
            Section {
                HStack {
                    HStack {
                        Text("Time").foregroundStyle(.secondary)
                        Image(systemName: "clock").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !rescueTimeSet {
                        Button {
                            rescueDate = Date()
                            rescueTimeSet = true
                        } label: { Text("Now") }.buttonStyle(.borderless).foregroundColor(.secondary)
                    } else {
                        Button { rescueDate = rescueDate.addingTimeInterval(-15 * 60) } label: { Image(systemName: "minus.circle") }
                            .tint(.blue).buttonStyle(.borderless)
                        DatePicker("Time", selection: $rescueDate, in: ...Date(), displayedComponents: [.hourAndMinute])
                            .controlSize(.mini).labelsHidden()
                        Button { rescueDate = min(rescueDate.addingTimeInterval(15 * 60), Date()) } label: { Image(systemName: "plus.circle") }
                            .tint(.blue).buttonStyle(.borderless)
                    }
                }
            }
            .listRowBackground(Color.chart)
            Section(
                footer: Text(
                    rescueTimeSet && Date().timeIntervalSince(rescueDate) >= 60
                        ? "Tap an amount: it is logged as eaten at \(rescueDate.formatted(date: .omitted, time: .shortened)). The pause and the loop count from then. Rescue carbs are not counted or dosed."
                        : "Tap an amount: it is logged and you are back on the main screen. Fast foods first while under 80. Rescue carbs are not counted or dosed."
                )
            ) {
                ForEach(RescuePreset.ordered(rescueList, glucose: state.currentBG)) { preset in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text(preset.emoji ?? "🍬").font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name).font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                                Text("\(RescueLog.text(preset.carbs)) g each" + (preset.isFast ? " · fast" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 8) {
                            ForEach(RescueLog.times, id: \.label) { times in
                                Button {
                                    guard !rescueLogging else { return }
                                    rescueLogging = true
                                    Task {
                                        await RescueLog.now(preset, times: times.value, at: rescueTimeSet ? rescueDate : nil)
                                        rescueLogging = false
                                        rescueTimeSet = false
                                        state.hideModal()
                                    }
                                } label: {
                                    VStack(spacing: 1) {
                                        Text(times.label).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                                        Text("\(RescueLog.text(RescueLog.grams(preset, times.value))) g").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill)))
                                }
                                .buttonStyle(.borderless)
                                .disabled(rescueLogging)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button {
                    rescuePick = RescuePick(preset: nil, grams: 15)
                } label: {
                    HStack {
                        Text("Other amount").foregroundStyle(Color.primary)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
            }
            .listRowBackground(Color.chart)
            Section {
                Button { showRescueFoods = true } label: {
                    Text("Edit rescue foods").frame(maxWidth: .infinity)
                }
            }
            .listRowBackground(Color.clear)
        }

        private var ateSummary: String {
            if let preset = state.atePreset, let split = state.atePresetSplit {
                let later = Int(split.later.reduce(0.0) { $0 + $1.grams }.rounded())
                let tail = later > 0
                    ? (MealPlanConfig.autoEnabled ? ", \(later) g entered later" : ", \(later) g later recorded only")
                    : ""
                return "\(Int(split.now)) g now" + tail + " · " + preset.usedText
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
            if presetsOn, !newMealMode { return "pick a saved meal, or New meal" }
            return MealPlanConfig.suggestEnabled ? "pick a size to fill in carbs and bolus" : "label only, no dose"
        }

        /// Carbs of the size or saved meal picked, moved up or down for this entry only. The
        /// suggested bolus follows unless the bolus was changed by hand.
        @ViewBuilder private var ateNudgeRow: some View {
            if MealPlanConfig.suggestEnabled, state.ateSize != nil || state.atePresetId != nil, let filled = state.ateFilledCarbs {
                let now = Int(truncating: state.carbs as NSNumber)
                let base = Int(truncating: filled as NSNumber)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Carbs this time").font(.subheadline)
                        Text(now == base ? "as saved" : "\(now > base ? "+" : "")\(now - base) g this time; saved amount stays \(base) g")
                            .font(.caption)
                            .foregroundStyle(now == base ? Color.secondary : Color.purple)
                    }
                    Spacer()
                    Button { Task { await state.ateNudgeCarbs(by: -5) } } label: {
                        Image(systemName: "minus.circle.fill").font(.title2)
                    }
                    .buttonStyle(.borderless)
                    .disabled(now <= 5)
                    Text("\(now) g").font(.headline).monospacedDigit().frame(minWidth: 52)
                    Button { Task { await state.ateNudgeCarbs(by: 5) } } label: {
                        Image(systemName: "plus.circle.fill").font(.title2)
                    }
                    .buttonStyle(.borderless)
                }
                if now != base {
                    Button("Back to \(base) g") { Task { await state.ateNudgeCarbs(by: filled - state.carbs) } }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.semibold))
                }
            }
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
                !state.planPodBusy && state.isBolusInProgress && state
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

/// A rescue food or a plain amount picked on the Rescue tab.
struct RescuePick: Identifiable {
    let id = UUID()
    let preset: RescuePreset?
    let grams: Decimal?
}

/// Every change to a saved meal goes to the record, with the whole list as it then stands,
/// so the dashboard shows the same foods and strategies as the phone.
enum FoodLog {
    private static let sentKey = "FoodLog.sentListSize"

    /// Every saved meal as it stands, for Z-Score (the last ten uses of each).
    static func listJSON() -> String {
        var slim = MealPresetStore.shared.presets
        for index in slim.indices {
            slim[index].useLog = slim[index].useLog.map { Array($0.suffix(10)) }
            // The tags as they stand, worked out where not set, so the dashboard shows the same.
            slim[index].size = slim[index].sizeTag
            slim[index].speed = slim[index].speedTag
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(slim)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    /// A mark of the list last sent: its length and a simple sum of its bytes.
    private static func mark(_ list: String) -> String {
        var sum: UInt64 = 5381
        for byte in list.utf8 { sum = (sum &* 33) &+ UInt64(byte) }
        return "\(list.utf8.count)-\(sum)"
    }

    static func noteSent(_ list: String) {
        UserDefaults.standard.set(mark(list), forKey: sentKey)
    }

    /// Sends the list when it differs from the one last sent. Called on every sync, so a meal
    /// saved by a path that did not send the list still reaches Z-Score within minutes
    /// (2026-12-12: three meals named while dosing were missing from "My meals" because that
    /// path recorded the name without the list).
    static func sendListIfChanged() {
        let list = listJSON()
        guard list != "[]", UserDefaults.standard.string(forKey: sentKey) != mark(list) else { return }
        noteSent(list)
        TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .foodChanged, timestamp: Date(), windowId: nil,
            payload: ["action": .string("list"), "source": .string("sync"), "list": .string(list)]
        ))
    }

    static func changed(
        _ action: String,
        meal: MealPreset,
        strategy: String? = nil,
        changes: [String] = [],
        source: String = "phone"
    ) {
        let list = listJSON()
        noteSent(list)
        TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .foodChanged,
            timestamp: Date(),
            windowId: nil,
            payload: [
                "action": .string(action),
                "meal": .string(meal.name),
                "mealId": .string(meal.id),
                "strategy": .string(strategy ?? meal.currentLetter),
                "changes": .string(changes.joined(separator: "; ")),
                "source": .string(source),
                "list": .string(list)
            ]
        ))
    }
}

struct MealReading: Identifiable {
    let date: Date
    let value: Double
    var id: Date { date }
}

enum MealGlucose {
    /// Glucose readings since a date, oldest first.
    static func load(since: Date) async -> [MealReading] {
        let context = CoreDataStack.shared.newTaskContext()
        guard let results = try? await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate(format: "date >= %@", since as NSDate),
            key: "date",
            ascending: true
        ) else { return [] }
        return await context.perform { () -> [MealReading] in
            guard let rows = results as? [GlucoseStored] else { return [] }
            return rows.compactMap { row in
                guard let date = row.date else { return nil }
                return MealReading(date: date, value: Double(row.glucose))
            }
        }
    }

    /// Rescue carbs since a date (time, grams), oldest first.
    static func rescues(since: Date) async -> [(date: Date, grams: Double)] {
        let context = CoreDataStack.shared.newTaskContext()
        guard let results = try? await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: CarbEntryStored.self,
            onContext: context,
            predicate: NSPredicate(format: "date >= %@ AND isFPU == NO AND isRescueCarbs == YES", since as NSDate),
            key: "date",
            ascending: true
        ) else { return [] }
        return await context.perform { () -> [(date: Date, grams: Double)] in
            guard let rows = results as? [CarbEntryStored] else { return [] }
            return rows.compactMap { row in
                guard let date = row.date else { return nil }
                return (date: date, grams: Double(row.carbs))
            }
        }
    }

    /// Meal carb entries since a date (not rescues, not a plan's later portions), oldest first.
    static func meals(since: Date) async -> [Date] {
        let context = CoreDataStack.shared.newTaskContext()
        guard let results = try? await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: CarbEntryStored.self,
            onContext: context,
            predicate: NSPredicate(
                format: "date >= %@ AND isFPU == NO AND (isRescueCarbs == NO OR isRescueCarbs == nil) AND carbs >= 5", since as NSDate
            ),
            key: "date",
            ascending: true
        ) else { return [] }
        return await context.perform { () -> [Date] in
            guard let rows = results as? [CarbEntryStored] else { return [] }
            return rows.compactMap { row in
                let note = (row.note ?? "").lowercased()
                guard let date = row.date, !note.contains("later carbs"), !note.hasPrefix("slow meal") else { return nil }
                return date
            }
        }
    }

    /// Scores one meal's uses that are 8 hours old (glucose, rescues). True when anything changed.
    static func scoreMeal(_ id: String) async -> Bool {
        guard let meal = MealPresetStore.shared.find(id),
              let oldest = (meal.useLog ?? []).filter({
                  ($0.earlyDue(Date()) && $0.date > Date().addingTimeInterval(-30 * 24 * 3600))
                      || (!$0.fullyScored && $0.date < Date().addingTimeInterval(-8 * 3600))
              }).map(\.date).min()
        else { return false }
        let since = max(oldest.addingTimeInterval(-600), Date().addingTimeInterval(-90 * 24 * 3600))
        let glucose = await load(since: since)
        let rescues = await self.rescues(since: since)
        let meals = await self.meals(since: since)
        return MealPresetStore.shared.score(
            glucose: glucose.map { (date: $0.date, value: $0.value) }, rescues: rescues, meals: meals, only: meal.id
        )
    }
}

/// The carb ratio in effect at a time, from Trio's own schedule (grams per unit).
enum RatioAt {
    static func value(_ date: Date = Date()) -> Double? {
        guard let storage = TrioApp.resolver.resolve(FileStorage.self),
              let ratios = storage.retrieve(OpenAPS.Settings.carbRatios, as: CarbRatios.self),
              !ratios.schedule.isEmpty else { return nil }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let sorted = ratios.schedule.sorted { $0.offset < $1.offset }
        let entry = sorted.last { $0.offset <= minute } ?? sorted[0]
        return Double(truncating: entry.ratio as NSNumber)
    }
}

/// Step 2, "Last time" (2026-12-13): how this meal went the last time (8 hours after), with its
/// curve, and a suggestion by rule. Nothing changes unless he taps "Use".
struct PlanLastTimeCard: View {
    let use: MealUse
    let carbs: Double
    let advice: LastTimeAdvice
    let settings: PlanSettings
    /// The meal is already set to this many grams (nil: same as last time).
    let savedTotal: Int?
    /// Last time it rose this much this early (a fast meal), or nil.
    let fast: (rise: Double, at: Int)?
    let answered: String?
    let onUse: (Int, Bool) -> Void
    let onKeep: () -> Void
    /// "High first, then low": count it all now from here on (nil when it already is).
    var onAllNow: (() -> Void)?
    /// The meal already starts all now (fast, or no later portions).
    var fastAlready = false

    static func ratioText(_ r: Double) -> String { r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r) }

    private static let when: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    private func duration(_ minutes: Int) -> String {
        if minutes <= 0 { return "none" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60)"
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var curveView: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let y: (Double) -> CGFloat = { v in h - CGFloat((min(max(v, 40), 300) - 40) / 260) * h }
            let points = (use.curve ?? []).enumerated().compactMap { k, v -> CGPoint? in
                v < 0 ? nil : CGPoint(x: w * CGFloat(k) / 48, y: y(v))
            }
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.green.opacity(0.08))
                    .frame(width: w, height: max(0, y(70) - y(180)))
                    .offset(y: y(180))
                Path { p in p.move(to: CGPoint(x: 0, y: y(180))); p.addLine(to: CGPoint(x: w, y: y(180))) }
                    .stroke(Color.orange.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    for q in points.dropFirst() { p.addLine(to: q) }
                }
                .stroke(Color.primary.opacity(0.8), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                let x = w * CGFloat(settings.lastLateMinutes / 480)
                Path { p in p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h)) }
                    .stroke(Color.blue.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                Text(duration(Int(settings.lastLateMinutes))).font(.caption2).foregroundStyle(Color.blue)
                    .offset(x: x + 3, y: -1)
            }
        }
        .frame(height: 54)
        .accessibilityLabel("Last time's glucose over the 8 hours after the meal")
    }

    private var line: Text {
        switch advice {
        case .earlier:
            return Text("High first, then low: the insulin came late, not too much of it. ")
                + Text("Same total, all counted now").bold() + Text(fastAlready ? " (this meal already starts that way)." : ".")
        case let .ratioCovers(then, now, percent):
            return Text("Your ratio is 1:\(Self.ratioText(now)) now (was 1:\(Self.ratioText(then))): already \(percent)% more insulin for the same grams. ")
                + Text("Keep \(savedTotal ?? Int(carbs.rounded())) g.").bold()
        case let .more(total, extra, later):
            return Text(later ? "The high came after \(duration(Int(settings.lastLateMinutes))). " : "The high came in the first \(duration(Int(settings.lastLateMinutes))). ")
                + Text("Try \(total) g").bold()
                + Text(later ? ": the extra \(extra) g in the later part." : ": the extra \(extra) g counted now.")
        case let .less(total, cut, later):
            return Text("Low at \(Int(use.lowest ?? 0)), \(duration(use.lowestMinutes ?? 0)) after. ")
                + Text("Try \(total) g").bold()
                + Text(later ? ": \(cut) g fewer, from the later part." : ": \(cut) g fewer, counted now.")
        case let .none(words):
            return Text(words).foregroundColor(.secondary)
        }
    }

    var body: some View {
        let peak = use.peak ?? 0, above = use.minutesAbove180 ?? 0, lowest = use.lowest ?? 100
        let rescue = use.rescueGrams ?? 0
        let suggested: Int? = {
            switch advice {
            case let .more(total, _, _): return total
            case let .less(total, _, _): return total
            case .none, .earlier, .ratioCovers: return nil
            }
        }()
        let later: Bool = {
            switch advice {
            case let .more(_, _, l): return l
            case let .less(_, _, l): return l
            case .none, .earlier, .ratioCovers: return false
            }
        }()
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last time").font(.subheadline.weight(.semibold)).foregroundStyle(Color.blue)
                Spacer()
                Text(
                    Self.when.string(from: use.date)
                        + ((use.windowMinutes ?? 480) < 470 ? ", until the next meal at \(duration(use.windowMinutes ?? 0))" : "")
                ).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                stat("\(Int(carbs.rounded())) g", "carbs", .primary)
                stat("\(Int(peak))", "peak", peak > 180 ? .orange : .primary)
                stat(duration(above), "above 180", above > 0 ? .orange : .primary)
                if lowest < settings.lastLowLine {
                    stat("\(Int(lowest))", "lowest", .red)
                } else if rescue > 0 {
                    stat("\(Int(rescue)) g", "rescue", .red)
                } else {
                    stat("none", "lows", .green)
                }
            }
            if use.curve != nil { curveView }
            if let fast {
                HStack(spacing: 8) {
                    Text("Fast").font(.caption.weight(.semibold)).foregroundStyle(Color.orange)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16)).clipShape(RoundedRectangle(cornerRadius: 8))
                    Text("Up \(Int(fast.rise)) in the first \(fast.at) minutes.").font(.subheadline)
                }
            }
            line.font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if case .earlier = advice, let onAllNow, !fastAlready {
                if let answered {
                    Text(answered).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Button { onAllNow() } label: {
                        Text("Count it all now from here on").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44).background(Color.blue)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.borderless)
                }
            }
            if let suggested {
                if let answered {
                    Text(answered).font(.subheadline).foregroundStyle(.secondary)
                } else if let savedTotal, savedTotal == suggested {
                    Text("This meal is already set to \(savedTotal) g.").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        Button { onUse(suggested, later) } label: {
                            Text("Use \(suggested) g").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 44).background(Color.blue)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.borderless)
                        Button { onKeep() } label: {
                            Text("Keep \(savedTotal ?? Int(carbs.rounded())) g").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, minHeight: 44).background(Color(.tertiarySystemFill))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.borderless)
                    }
                    Text("One meal is thin evidence: fat, a walk or a bad site can look the same. Using it sets this meal to \(suggested) g from now on; you can change it any time.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .background(Color.chart)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.blue.opacity(0.6), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// Meal tab > All saved meals: starred, eaten in the last 7 days, everything else.
struct SavedMealsSheet: View {
    let onPick: (MealPreset) -> Void

    @Environment(\.dismiss) var dismiss
    @State var meals: [MealPreset] = MealPresetStore.shared.all
    @State var search = ""
    @State var openId = ""
    @State var showOpen = false

    init(onPick: @escaping (MealPreset) -> Void) {
        self.onPick = onPick
    }

    private func shown(_ list: [MealPreset]) -> [MealPreset] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty ? list : list.filter { $0.name.lowercased().contains(query) }
    }

    private func byName(_ a: MealPreset, _ b: MealPreset) -> Bool {
        a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    /// The same order as the Z-Score meals page: starred first, then every meal by name.
    private var starred: [MealPreset] { shown(meals.filter(\.starred)).sorted(by: byName) }

    private func letter(_ meal: MealPreset) -> String {
        guard let first = meal.name.trimmingCharacters(in: .whitespaces).uppercased().first, first.isLetter else { return "#" }
        return String(first)
    }

    /// Every meal (the starred ones too), by first letter.
    private var groups: [(letter: String, meals: [MealPreset])] {
        Dictionary(grouping: shown(meals), by: letter)
            .map { (letter: $0.key, meals: $0.value.sorted(by: byName)) }
            .sorted { a, b in a.letter == "#" ? false : (b.letter == "#" ? true : a.letter < b.letter) }
    }

    private func letterHeader(_ one: String) -> some View {
        Text(one == groups.first?.letter ? "All meals: \(one)" : one).id("letter-" + one)
    }

    /// The letters down the side: tap or drag to jump.
    private func letterIndex(_ proxy: ScrollViewProxy) -> some View {
        let letters = groups.map(\.letter)
        return VStack(spacing: 2) {
            ForEach(letters, id: \.self) { one in
                Text(one)
                    .font(.caption2).fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 16)
            }
        }
        .padding(.vertical, 6)
        .background(Color.chart.opacity(0.85))
        .clipShape(Capsule())
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { value in
                guard !letters.isEmpty else { return }
                let at = Int((value.location.y - 6) / 18)
                let pick = letters[min(max(at, 0), letters.count - 1)]
                proxy.scrollTo("letter-" + pick, anchor: .top)
            }
        )
        .padding(.trailing, 2)
    }

    private func detail(_ meal: MealPreset) -> String {
        var text = "\(meal.carbsNow) g now"
        if meal.carbsLater > 0 { text += ", \(meal.carbsLater) g later" }
        if meal.allStrategies.count > 1 { text += " · \(meal.currentLetter)" }
        return text + " · \(meal.sizeTag), \(meal.speedTag) · " + meal.usedText
    }

    private func reload() { meals = MealPresetStore.shared.all }

    private func row(_ meal: MealPreset) -> some View {
        Button {
            onPick(meal)
            dismiss()
        } label: {
            HStack {
                Image(systemName: meal.starred ? "star.fill" : "fork.knife")
                    .foregroundStyle(meal.starred ? Color.yellow : Color.secondary)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(meal.name).foregroundStyle(Color.primary)
                    Text(detail(meal)).font(.caption).foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                openId = meal.id
                showOpen = true
            } label: { Label("Details", systemImage: "info.circle") }
            Button {
                var changed = meal
                changed.starred.toggle()
                MealPresetStore.shared.save(changed)
                reload()
            } label: { Label(meal.starred ? "Remove the star" : "Star", systemImage: "star") }
            Button(role: .destructive) {
                MealPresetStore.shared.remove(meal.id)
                FoodLog.changed("deleted", meal: meal)
                reload()
            } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .trailing) {
            Button {
                openId = meal.id
                showOpen = true
            } label: { Label("Details", systemImage: "info.circle") }
                .tint(.blue)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if !starred.isEmpty {
                    Section(header: Text("Starred")) { ForEach(starred) { row($0) } }
                        .listRowBackground(Color.chart)
                }
                ForEach(groups, id: \.letter) { group in
                    Section(header: letterHeader(group.letter)) {
                        ForEach(group.meals) { row($0) }
                    }
                    .listRowBackground(Color.chart)
                }
                Section(
                    footer: Text(
                        "Tap a meal to choose it. Swipe it, or press and hold, for its page with the dosing strategies, and to star or delete it. A new meal is saved from the Meal tab by giving it a name."
                    )
                ) {
                    NavigationLink(destination: PhotoAgainstYouView()) {
                        Label("Photo against you", systemImage: "camera").foregroundStyle(Color.primary)
                    }
                }
                .listRowBackground(Color.chart)
            }
            .overlay(alignment: .trailing) {
                if groups.count > 1 { letterIndex(proxy) }
            }
            }
            .searchable(text: $search, prompt: "Search your meals")
            .trioSettingsBackground()
            .navigationTitle("Saved meals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showOpen) {
                MealPageView(mealId: openId, onUseOnce: nil)
            }
            .onChange(of: showOpen) { _, open in
                if !open { reload() }
            }
        }
    }
}

/// What the photo said against what was entered, meal by meal.
struct PhotoAgainstYouView: View {
    @State var log: [MealPhotoRecord] = MealPresetStore.shared.photoLog.reversed()

    init() {}

    private var average: String {
        guard !log.isEmpty else { return "" }
        let gap = log.reduce(0.0) { $0 + ($1.photoGrams - $1.enteredGrams) } / Double(log.count)
        let grams = Int(abs(gap).rounded())
        return grams == 0 ? "On average the photo and you agree." :
            "On average the photo is \(grams) g \(gap < 0 ? "under" : "over") you."
    }

    var body: some View {
        List {
            if log.isEmpty {
                Text("No meals with a photo yet. Take a photo on the Meal tab; what it estimated and what you entered are both kept here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.chart)
            } else {
                Section(footer: Text("Which of the two was closer to how the meal went is worked out on the dashboard.")) {
                    Text("\(log.count) meal\(log.count == 1 ? "" : "s") with both numbers. " + average)
                        .font(.footnote)
                }
                .listRowBackground(Color.chart)
                Section(header: Text("Photo · you")) {
                    ForEach(log) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.meal)
                                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(Int(item.photoGrams.rounded()))").foregroundStyle(.secondary)
                            Text("\(Int(item.enteredGrams.rounded())) g").fontWeight(.semibold)
                        }
                    }
                }
                .listRowBackground(Color.chart)
            }
        }
        .scrollContentBackground(.hidden)
        .trioSettingsBackground()
        .navigationTitle("Photo against you")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One saved meal: what it did each time it was eaten, and its dosing strategies.
struct MealPageView: View {
    let mealId: String
    let onUseOnce: ((String) -> Void)?

    @Environment(\.dismiss) var dismiss
    @State var meal: MealPreset?
    @State var readings: [MealReading] = []
    @State var useIndex = 0
    @State var confirmDelete = false

    init(mealId: String, onUseOnce: ((String) -> Void)?) {
        self.mealId = mealId
        self.onUseOnce = onUseOnce
    }

    private func reload() { meal = MealPresetStore.shared.find(mealId) }

    /// Newest first.
    private var uses: [MealUse] { (meal?.useLog ?? []).reversed() }

    private func window(_ use: MealUse) -> [MealReading] {
        let from = use.date.addingTimeInterval(-30 * 60)
        let to = use.date.addingTimeInterval(8 * 3600)
        return readings.filter { $0.date >= from && $0.date <= to }
    }

    private func dosed(_ use: MealUse) -> String {
        var text = "\(Int(use.carbsNow)) g now"
        if use.carbsLater > 0 { text += ", \(Int(use.carbsLater)) g later" }
        text += ", " + String(format: "%.2f", use.units) + " U · " + use.outcomeText
        return text
    }

    private func results(_ letter: String) -> String {
        guard let meal else { return "" }
        let all = meal.usesOf(letter)
        let scored = all.filter(\.scored)
        var text = all.isEmpty ? "not used yet" : (all.count == 1 ? "used once" : "used \(all.count) times")
        if !scored.isEmpty {
            let above = scored.reduce(0) { $0 + ($1.minutesAbove180 ?? 0) } / scored.count
            let peaks = scored.compactMap(\.peak).map { Int($0) }
            let lows = scored.filter { ($0.lowest ?? 100) < 70 }.count
            text += " · \(above) min above 180 on average"
            if let low = peaks.min(), let high = peaks.max() { text += low == high ? " · peak \(high)" : " · peaks \(low) to \(high)" }
            text += lows == 0 ? " · no low" : " · \(lows) with a low"
        }
        return text
    }

    @ViewBuilder private func photos(_ meal: MealPreset) -> some View {
        let withPhoto = uses.filter { $0.photo != nil }
        if !withPhoto.isEmpty {
            Section(header: Text("Photos")) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(withPhoto) { use in
                            VStack(spacing: 3) {
                                if let file = use.photo,
                                   let image = UIImage(contentsOfFile: MealPresetStore.photoFolder.appendingPathComponent(file).path)
                                {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 96, height: 72)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                Text(use.date.formatted(.dateTime.day().month(.abbreviated)) + " · " + use.strategy)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .onTapGesture {
                                if let index = uses.firstIndex(where: { $0.id == use.id }) { useIndex = index }
                            }
                        }
                    }
                }
            }
            .listRowBackground(Color.chart)
        }
    }

    @ViewBuilder private var history: some View {
        if uses.isEmpty {
            Section {
                Text("Nothing logged with this meal yet. Its chart and results appear here after the first time.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.chart)
        } else {
            let use = uses[min(useIndex, uses.count - 1)]
            let points = window(use)
            Section(header: Text("How it went")) {
                HStack {
                    Text(use.date.formatted(date: .abbreviated, time: .shortened) + " · strategy " + use.strategy)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("‹ older") { useIndex = min(useIndex + 1, uses.count - 1) }
                        .buttonStyle(.borderless)
                        .disabled(useIndex >= uses.count - 1)
                    Button("newer ›") { useIndex = max(useIndex - 1, 0) }
                        .buttonStyle(.borderless)
                        .disabled(useIndex == 0)
                }
                .font(.caption)
                if points.count > 3 {
                    Chart {
                        RuleMark(y: .value("High", 180))
                            .foregroundStyle(Color.secondary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3]))
                        RuleMark(x: .value("Meal", use.date))
                            .foregroundStyle(Color.orange.opacity(0.6))
                        ForEach(points) { point in
                            LineMark(x: .value("Time", point.date), y: .value("Glucose", point.value))
                        }
                    }
                    .chartYScale(domain: 50 ... max(220, (points.map(\.value).max() ?? 220) + 10))
                    .frame(height: 140)
                } else {
                    Text("No glucose readings kept for this meal.").font(.footnote).foregroundStyle(.secondary)
                }
                Text(dosed(use)).font(.footnote)
                if let photo = use.photoGrams {
                    Text("Photo said about \(Int(photo.rounded())) g.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Color.chart)
        }
    }

    var body: some View {
        Form {
            if let meal {
                Section {
                    HStack {
                        Label(meal.name, systemImage: meal.starred ? "star.fill" : "fork.knife").font(.headline)
                        Spacer()
                        Button(meal.starred ? "Starred" : "Star") {
                            var changed = meal
                            changed.starred.toggle()
                            MealPresetStore.shared.save(changed)
                            reload()
                        }
                        .buttonStyle(.borderless)
                    }
                    Text("meal · \(meal.sizeTag), \(meal.speedTag) · " + meal.usedText).font(.footnote).foregroundStyle(.secondary)
                    NavigationLink(destination: MealDosingEditView(mealId: mealId)) {
                        Label("Edit this meal: name and dosing", systemImage: "slider.horizontal.3")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .listRowBackground(Color.chart)

                photos(meal)
                history

                Section(
                    header: Text("Dosing strategies"),
                    footer: Text(
                        "A change to the dosing is saved as a new strategy; the old one stays with the meals it dosed. The default is what the watch and the Meal tab use. Results cover the 8 hours after each meal and are a hint, not proof: portions differ."
                    )
                ) {
                    ForEach(meal.liveStrategies.reversed()) { strategy in
                        NavigationLink(destination: MealStrategyView(mealId: mealId, letter: strategy.letter, onUseOnce: onUseOnce)) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text("Strategy " + strategy.letter).fontWeight(.semibold)
                                    if strategy.letter == meal.currentLetter {
                                        Text("DEFAULT")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor))
                                            .foregroundStyle(Color.white)
                                    }
                                }
                                Text(strategy.summary).font(.caption)
                                Text(results(strategy.letter)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listRowBackground(Color.chart)

                Section {
                    Button("Delete this meal", role: .destructive) { confirmDelete = true }
                }
                .listRowBackground(Color.chart)
            } else {
                Text("This meal is no longer saved.").listRowBackground(Color.chart)
            }
        }
        .scrollContentBackground(.hidden)
        .trioSettingsBackground()
        .navigationTitle(meal?.name ?? "Meal")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .task {
            let oldest = (MealPresetStore.shared.find(mealId)?.useLog ?? []).map(\.date).min() ?? Date()
            let since = max(oldest.addingTimeInterval(-3600), Date().addingTimeInterval(-90 * 24 * 3600))
            let loaded = await MealGlucose.load(since: since)
            readings = loaded
            let rescues = await MealGlucose.rescues(since: since)
            let meals = await MealGlucose.meals(since: since)
            if MealPresetStore.shared.score(
                glucose: loaded.map { (date: $0.date, value: $0.value) }, rescues: rescues, meals: meals, only: mealId
            ) { reload() }
        }
        .confirmationDialog("Delete \(meal?.name ?? "this meal")?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let meal {
                    MealPresetStore.shared.remove(meal.id)
                    FoodLog.changed("deleted", meal: meal)
                }
                dismiss()
            }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("The meals you logged with it stay in your record under its name.")
        }
    }
}

/// One dosing strategy of a meal: its numbers, every meal it dosed, and what can be done with it.
struct MealStrategyView: View {
    let mealId: String
    let letter: String
    let onUseOnce: ((String) -> Void)?

    @Environment(\.dismiss) var dismiss
    @State var meal: MealPreset?
    @State var confirmDelete = false

    init(mealId: String, letter: String, onUseOnce: ((String) -> Void)?) {
        self.mealId = mealId
        self.letter = letter
        self.onUseOnce = onUseOnce
    }

    var body: some View {
        Form {
            if let meal, let strategy = meal.strategy(letter) {
                let isDefault = meal.currentLetter == letter
                let uses = Array(meal.usesOf(letter).reversed())
                Section(header: Text("The dosing")) {
                    LabeledContent("Counted now", value: "\(strategy.carbsNow) g")
                    if strategy.portions > 0 {
                        LabeledContent("Later carbs", value: "\(strategy.portions) × \(strategy.portionGrams) g")
                        LabeledContent("First one after", value: MealStrategy.clock(strategy.laterStart))
                        LabeledContent("Then every", value: "\(strategy.portionMinutes) min")
                        LabeledContent("Give up after", value: "\(strategy.giveUpHours) h")
                        LabeledContent("Most later carbs", value: "\(strategy.capLater) g")
                    } else {
                        LabeledContent("Later carbs", value: "none")
                    }
                    if let from = strategy.from, !strategy.changes.isEmpty {
                        Text(
                            "Made from \(from) on \(strategy.createdAt.formatted(date: .abbreviated, time: .omitted)) (\(strategy.source)): "
                                + strategy.changes.joined(separator: "; ") + "."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.chart)

                Section(header: Text("Each time it was used")) {
                    if uses.isEmpty {
                        Text("Not used yet.").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(uses) { use in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                use.date.formatted(date: .abbreviated, time: .shortened)
                                    + (use.portion == "usual" ? "" : " · \(use.portion)") + " · \(use.source)"
                            )
                            Text(use.outcomeText).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.chart)

                Section(
                    footer: Text(
                        isDefault
                            ? "This is the default. To delete it, make another strategy the default first."
                            : "Deleting keeps the meals it dosed in your record, marked with its letter. The letter is not used again."
                    )
                ) {
                    if !isDefault {
                        Button("Make this the default") {
                            var changed = meal
                            changed.makeDefaultStrategy(letter)
                            MealPresetStore.shared.save(changed)
                            FoodLog.changed("default", meal: changed, strategy: letter)
                            dismiss()
                        }
                    }
                    if let onUseOnce, !isDefault {
                        Button("Use once for this meal") { onUseOnce(letter) }
                    }
                    if !isDefault {
                        Button("Delete this strategy", role: .destructive) { confirmDelete = true }
                    }
                }
                .listRowBackground(Color.chart)
            } else {
                Text("This strategy is no longer there.").listRowBackground(Color.chart)
            }
        }
        .scrollContentBackground(.hidden)
        .trioSettingsBackground()
        .navigationTitle("Strategy " + letter)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { meal = MealPresetStore.shared.find(mealId) }
        .confirmationDialog("Delete strategy \(letter)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if var changed = MealPresetStore.shared.find(mealId) {
                    changed.deleteStrategy(letter)
                    MealPresetStore.shared.save(changed)
                    FoodLog.changed("strategyDeleted", meal: changed, strategy: letter)
                }
                dismiss()
            }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("Its meals stay in your record with their charts. It leaves the comparison and cannot be chosen again.")
        }
    }
}

/// Editing a meal's dosing. Saving never overwrites a strategy that has dosed a meal: it adds one.
struct MealDosingEditView: View {
    let mealId: String

    @Environment(\.dismiss) var dismiss
    @State var draft = MealPreset()
    @State var loaded = false
    @State var makeDefault = true
    @State var askDefault = false

    init(mealId: String) {
        self.mealId = mealId
    }

    private var stored: MealPreset? { MealPresetStore.shared.find(mealId) }

    private var changes: [String] {
        guard let stored else { return [] }
        return (stored.strategy(stored.currentLetter) ?? stored.asStrategy(stored.currentLetter)).differences(to: draft.asStrategy(""))
    }

    private var inPlace: Bool {
        guard let stored else { return true }
        return stored.usesOf(stored.currentLetter).isEmpty && (stored.uses == 0 || stored.strategies != nil)
    }

    private var nextLetter: String {
        let count = stored?.allStrategies.count ?? 1
        return count < 26 ? String(Character(UnicodeScalar(UInt8(65 + count)))) : "S\(count + 1)"
    }

    private func save(asDefault: Bool? = nil) {
        let makeDefault = asDefault ?? self.makeDefault
        guard var meal = stored else { return }
        meal.name = String(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(MealPreset.nameLimit))
        if meal.name.isEmpty { meal.name = "Meal" }
        meal.starred = draft.starred
        meal.size = draft.size
        meal.speed = draft.speed
        meal.longMeal = draft.longMeal
        let made = changes
        let letter = meal.addStrategy(edited: draft, source: "phone", makeDefault: makeDefault)
        MealPresetStore.shared.save(meal)
        FoodLog.changed(letter == nil ? "renamed" : "strategy", meal: meal, strategy: letter, changes: made)
        dismiss()
    }

    var body: some View {
        MealPresetEditView(preset: $draft, ceiling: MealPresetConfig.ceilingLater)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    if changes.isEmpty {
                        Text("No dosing number changed.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("What changes: " + changes.joined(separator: "; ") + ".").font(.footnote)
                        if inPlace {
                            Text("This strategy has not dosed a meal yet, so it is changed as it is.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Saved as strategy \(nextLetter). You are asked whether it becomes the default.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        // A new strategy never becomes the default without being asked
                        // (2026-12-04: an edit made mid-meal silently became the default).
                        if !changes.isEmpty, !inPlace { askDefault = true } else { save() }
                    } label: {
                        Text(changes.isEmpty ? "Save" : (inPlace ? "Save the dosing" : "Save as strategy \(nextLetter)"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                .background(.bar)
                .confirmationDialog(
                    "Make strategy \(nextLetter) the default for this meal?",
                    isPresented: $askDefault,
                    titleVisibility: .visible
                ) {
                    Button("Yes, use \(nextLetter) from now on") { save(asDefault: true) }
                    Button("No, keep \(stored?.currentLetter ?? "A") as the default") { save(asDefault: false) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The default is what Trio fills in when you pick this meal. Either way the new strategy is saved and can be used once or made the default later.")
                }
            }
            .onAppear {
                if !loaded, let stored {
                    draft = stored
                    loaded = true
                }
            }
    }
}

// MARK: - What I ate

/// One meal as it was eaten: carb entries less than 45 minutes apart count as one, with the
/// boluses given around them and a watch label if there was one. The same rule as Z-Score's
/// "What I ate", so both list the same meals under the same key.
struct AteMeal: Identifiable, Equatable {
    let key: Int
    let date: Date
    let end: Date
    let carbs: Double
    let bolus: Double
    /// "medium, normal" from the watch label, when there was one.
    let label: String?
    /// A name it already has without being asked: a note on the carbs, or the saved meal it was dosed as.
    let ownName: String?
    let trace: [MealReading]
    let startBG: Double?
    let peak: Double?
    let low: Double?
    let minutesAbove: Int
    /// Less than two hours of glucose after it yet.
    let measuring: Bool

    var id: Int { key }

    static func == (a: AteMeal, b: AteMeal) -> Bool { a.key == b.key && a.carbs == b.carbs && a.trace.count == b.trace.count }

    var what: String {
        if let label { return label.prefix(1).uppercased() + label.dropFirst() }
        return carbs > 0 ? "\(Int(carbs.rounded())) g carbs" : "No carbs entered"
    }

    var entered: String {
        var parts: [String] = []
        if carbs > 0 { parts.append("\(Int(carbs.rounded())) g") }
        if bolus > 0 { parts.append(String(format: "%.2f U", bolus)) }
        return parts.isEmpty ? "nothing entered" : parts.joined(separator: " and ")
    }
}

enum AteLoader {
    private static let skipNotes = ["rescue", "estimator edit", "ate label", "slow meal"]

    /// "M normal" as the watch label store keeps it, spelled out.
    private static func spelled(_ text: String) -> String? {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let size = ["S": "small", "M": "medium", "L": "large"][parts[0]] else { return nil }
        return "\(size), \(parts[1])"
    }

    /// The meals of the last `days` days, newest first.
    static func load(days: Int = 3) async -> [AteMeal] {
        let now = Date()
        let since = now.addingTimeInterval(-Double(days) * 86400)
        let context = CoreDataStack.shared.newTaskContext()

        var entries: [(date: Date, carbs: Double, note: String)] = []
        if let results = try? await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: CarbEntryStored.self,
            onContext: context,
            predicate: NSPredicate(format: "date >= %@ AND isFPU == NO AND carbs > 0", since as NSDate),
            key: "date",
            ascending: true
        ) {
            entries = await context.perform { () -> [(date: Date, carbs: Double, note: String)] in
                guard let rows = results as? [CarbEntryStored] else { return [] }
                var out: [(date: Date, carbs: Double, note: String)] = []
                for row in rows {
                    guard let date = row.date, !row.isRescueCarbs else { continue }
                    let note = row.note ?? ""
                    let lower = note.trimmingCharacters(in: .whitespaces).lowercased()
                    if lower.hasPrefix("rescue") { continue }
                    // The later portions of a slow meal are entered by Trio, not eaten then:
                    // they belong to the meal they were planned for and are never a meal of their own.
                    if lower.hasPrefix("slow meal") { continue }
                    out.append((date: date, carbs: row.carbs, note: note))
                }
                return out
            }
        }

        var boluses: [(date: Date, units: Double)] = []
        if let results = try? await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: NSPredicate(format: "timestamp >= %@ AND bolus != nil", since.addingTimeInterval(-1800) as NSDate),
            key: "timestamp",
            ascending: true
        ) {
            boluses = await context.perform { () -> [(date: Date, units: Double)] in
                guard let rows = results as? [PumpEventStored] else { return [] }
                var out: [(date: Date, units: Double)] = []
                for row in rows {
                    guard let date = row.timestamp, let bolus = row.bolus, !bolus.isSMB, let amount = bolus.amount else { continue }
                    out.append((date: date, units: amount.doubleValue))
                }
                return out
            }
        }

        let readings = await MealGlucose.load(since: since.addingTimeInterval(-3600))
        let labels = await MainActor.run { WatchLabelStore.shared.labels.filter { $0.text != "no food" && $0.date >= since } }
        let saved = MealPresetStore.shared.all

        // Carb entries less than 45 minutes after the last one join its meal.
        var groups: [(start: Date, end: Date, carbs: Double, note: String?)] = []
        for entry in entries {
            let trimmed = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            let name: String? = trimmed.isEmpty || skipNotes.contains(where: { lower.hasPrefix($0) }) ? nil : trimmed
            if let last = groups.last, entry.date.timeIntervalSince(last.end) <= 45 * 60 {
                groups[groups.count - 1] = (start: last.start, end: entry.date, carbs: last.carbs + entry.carbs, note: last.note ?? name)
            } else {
                groups.append((start: entry.date, end: entry.date, carbs: entry.carbs, note: name))
            }
        }
        // A watch label with no carbs entered is a meal too.
        for label in labels {
            let covered = groups.contains { label.date >= $0.start.addingTimeInterval(-45 * 60) && label.date <= $0.end.addingTimeInterval(45 * 60) }
            if !covered { groups.append((start: label.date, end: label.date, carbs: 0, note: nil)) }
        }
        groups.sort { $0.start < $1.start }

        var out: [AteMeal] = []
        for (index, group) in groups.enumerated() {
            let near = { (date: Date) -> Bool in
                date >= group.start.addingTimeInterval(-45 * 60) && date <= group.end.addingTimeInterval(45 * 60)
            }
            // Results cover the 8 hours after, or up to the next meal.
            var limit = min(group.start.addingTimeInterval(8 * 3600), now)
            if index + 1 < groups.count { limit = min(limit, groups[index + 1].start) }
            let after = readings.filter { $0.date >= group.start && $0.date <= limit }
            let trace = readings.filter { $0.date >= group.start.addingTimeInterval(-30 * 60) && $0.date <= group.start.addingTimeInterval(4 * 3600) }
            let start = readings
                .filter { abs($0.date.timeIntervalSince(group.start)) <= 20 * 60 }
                .min { abs($0.date.timeIntervalSince(group.start)) < abs($1.date.timeIntervalSince(group.start)) }
            let lowest = after.map(\.value).min()
            let label = labels.first { near($0.date) }
            let dosedAs = saved.first { meal in (meal.useLog ?? []).contains { near($0.date) } }
            let own = boluses.filter { $0.date >= group.start.addingTimeInterval(-30 * 60) && $0.date <= group.end.addingTimeInterval(60 * 60) }
            out.append(AteMeal(
                key: AteNames.key(group.start),
                date: group.start,
                end: group.end,
                carbs: group.carbs,
                bolus: own.reduce(0) { $0 + $1.units },
                label: label.flatMap { spelled($0.text) },
                ownName: group.note ?? dosedAs?.name,
                trace: trace,
                startBG: start?.value,
                peak: after.map(\.value).max(),
                low: lowest.flatMap { $0 < 70 ? $0 : nil },
                minutesAbove: after.filter { $0.value > 180 }.count * 5,
                measuring: (after.last?.date ?? group.start) < group.start.addingTimeInterval(2 * 3600)
            ))
        }
        return out.reversed()
    }

    /// Sends names given here to Z-Score and reads the ones given there.
    static func sync() async {
        await AlgorithmTelemetryFirestoreUploader.shared.syncHealth(keychain: BaseKeychain(), force: true)
    }
}

/// The small glucose trace on a "What I ate" row: half an hour before to four hours after,
/// with a mark at the meal and a dotted line at 180.
struct AteSpark: View {
    let meal: AteMeal

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let x = { (date: Date) -> CGFloat in
                CGFloat((date.timeIntervalSince(meal.date) + 1800) / (4.5 * 3600)) * w
            }
            let y = { (value: Double) -> CGFloat in
                h - CGFloat((min(max(value, 40), 260) - 40) / 220) * h
            }
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: y(180)))
                    path.addLine(to: CGPoint(x: w, y: y(180)))
                }
                .stroke(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 0.8, dash: [2, 2]))
                Path { path in
                    path.move(to: CGPoint(x: x(meal.date), y: 0))
                    path.addLine(to: CGPoint(x: x(meal.date), y: h))
                }
                .stroke(Color.orange, lineWidth: 1)
                Path { path in
                    for (index, reading) in meal.trace.enumerated() {
                        let point = CGPoint(x: x(reading.date), y: y(reading.value))
                        if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
                .stroke(meal.low != nil ? Color.red : Color.primary, lineWidth: 1.6)
            }
        }
        .frame(width: 64, height: 30)
        .accessibilityHidden(true)
    }
}

/// One meal on the "What I ate" lists: when, what was entered, how it went.
struct AteRow: View {
    let meal: AteMeal
    let title: String
    let dim: Bool

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2).fontWeight(.semibold)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.22))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(meal.date.formatted(date: .omitted, time: .shortened) + (meal.label != nil ? " · watch" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Text(title).font(.body).fontWeight(.semibold).foregroundStyle(dim ? Color.secondary : Color.primary)
                Text(meal.entered + (title == meal.what || meal.label == nil ? "" : " · " + (meal.label ?? "")))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    if let peak = meal.peak {
                        tag(meal.measuring ? "\(Int(peak)) so far" : "peak \(Int(peak))", peak > 180 ? .purple : .gray)
                    }
                    if let low = meal.low {
                        tag("low \(Int(low))", .red)
                    } else if meal.minutesAbove > 0 {
                        tag("\(meal.minutesAbove) min above 180", .purple)
                    } else if meal.peak != nil, !meal.measuring {
                        tag("in range", .green)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 4)
            AteSpark(meal: meal)
        }
        .padding(.vertical, 2)
    }
}

/// Meal tab > What I ate: every meal still waiting for a name, and the ones already named.
/// Naming a meal here or on Z-Score clears it in both.
struct WhatIAteView: View {
    @Environment(\.dismiss) var dismiss
    @State var meals: [AteMeal] = []
    @State var loaded = false
    @State var tab = 0
    @State var picking: AteMeal?
    /// Bumped when a mark changes, so the lists are worked out again.
    @State var round = 0
    @State var lastNamed: (key: Int, text: String)?

    /// The name a meal has, and why it has none: "hidden", "forgot" or nil.
    private func standing(_ meal: AteMeal) -> (name: String?, state: String?) {
        guard let mark = AteNames.shared.mark(for: meal.key) else { return (meal.ownName, nil) }
        if let name = mark.n, !name.isEmpty { return (name, nil) }
        if mark.s == "hidden" || mark.s == "forgot" { return (nil, mark.s) }
        return (meal.ownName, nil)
    }

    private var toName: [AteMeal] {
        _ = round
        return meals.filter { let s = standing($0); return s.name == nil && s.state == nil }
    }

    private var named: [AteMeal] {
        _ = round
        return meals.filter { let s = standing($0); return s.name != nil || s.state == "forgot" }
    }

    private func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide))
    }

    private func byDay(_ list: [AteMeal]) -> [(day: String, meals: [AteMeal])] {
        var out: [(day: String, meals: [AteMeal])] = []
        for meal in list {
            let name = day(meal.date)
            if let last = out.last, last.day == name {
                out[out.count - 1].meals.append(meal)
            } else {
                out.append((day: name, meals: [meal]))
            }
        }
        return out
    }

    private func reload() async {
        meals = await AteLoader.load()
        loaded = true
        await AteLoader.sync()
        round += 1
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("", selection: $tab) {
                        Text(toName.isEmpty ? "To name" : "To name · \(toName.count)").tag(0)
                        Text("Named").tag(1)
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

                let list = tab == 0 ? toName : named
                if list.isEmpty {
                    Section {
                        Text(
                            !loaded ? "Loading…"
                                : tab == 0 ? "Nothing to name. Every meal of the last three days has a name."
                                : "Nothing named in the last three days."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.chart)
                }
                ForEach(byDay(list), id: \.day) { group in
                    Section(header: Text(group.day)) {
                        ForEach(group.meals) { meal in
                            let s = standing(meal)
                            Button {
                                picking = meal
                            } label: {
                                AteRow(
                                    meal: meal,
                                    title: s.name ?? (s.state == "forgot" ? "Not remembered" : meal.what),
                                    dim: s.state == "forgot"
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowBackground(Color.chart)
                }
                Section(
                    footer: Text(
                        tab == 0
                            ? "Everything eaten in the last three days that has no name yet, newest first. Tap one to say what it was. The same list as \"to name\" on Z-Score: naming it in either place clears it in both."
                            : "Tap a meal to change what it was."
                    )
                ) {}
            }
            .scrollContentBackground(.hidden)
            .trioSettingsBackground()
            .navigationTitle("What I ate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if let last = lastNamed {
                    HStack {
                        Text(last.text).font(.subheadline).foregroundStyle(.white)
                        Spacer()
                        Button("Undo") {
                            AteNames.shared.mark(key: last.key, name: nil, state: "none")
                            lastNamed = nil
                            round += 1
                            Task { await AteLoader.sync() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Color.green.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                    .padding(.horizontal, 12).padding(.bottom, 6)
                }
            }
            .sheet(item: $picking) { meal in
                WhatWasItView(meal: meal, current: standing(meal).name) { text in
                    round += 1
                    lastNamed = (key: meal.key, text: text)
                    let key = meal.key
                    Task {
                        await AteLoader.sync()
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        if lastNamed?.key == key { lastNamed = nil }
                    }
                }
            }
            .task { await reload() }
        }
    }
}

/// "What was it?": pick something eaten before, or give a new name. A new name becomes a saved
/// meal with what was entered this time.
struct WhatWasItView: View {
    let meal: AteMeal
    let current: String?
    /// Called with a line saying what was done, after the mark is set.
    let onDone: (String) -> Void

    @Environment(\.dismiss) var dismiss
    @State var search = ""
    @State var saved: [MealPreset] = MealPresetStore.shared.all

    init(meal: AteMeal, current: String?, onDone: @escaping (String) -> Void) {
        self.meal = meal
        self.current = current
        self.onDone = onDone
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func shown(_ list: [MealPreset]) -> [MealPreset] {
        let q = query.lowercased()
        return q.isEmpty ? list : list.filter { $0.name.lowercased().contains(q) }
    }

    private func byName(_ a: MealPreset, _ b: MealPreset) -> Bool {
        a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    /// Minutes into the day, for "eaten around this time before".
    private func minutes(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// Saved meals eaten within 90 minutes of this time of day before, most often first.
    private var aroundNow: [MealPreset] {
        let at = minutes(meal.date)
        let counted: [(meal: MealPreset, count: Int)] = shown(saved).compactMap { one in
            let count = (one.useLog ?? []).filter { use in
                let gap = abs(minutes(use.date) - at)
                return min(gap, 1440 - gap) <= 90 && abs(use.date.timeIntervalSince(meal.date)) > 3600
            }.count
            return count > 0 ? (meal: one, count: count) : nil
        }
        return counted.sorted { $0.count > $1.count }.prefix(3).map(\.meal)
    }

    private var starred: [MealPreset] { shown(saved.filter(\.starred)).sorted(by: byName) }

    private func letter(_ one: MealPreset) -> String {
        guard let first = one.name.trimmingCharacters(in: .whitespaces).uppercased().first, first.isLetter else { return "#" }
        return String(first)
    }

    private var groups: [(letter: String, meals: [MealPreset])] {
        Dictionary(grouping: shown(saved), by: letter)
            .map { (letter: $0.key, meals: $0.value.sorted(by: byName)) }
            .sorted { a, b in a.letter == "#" ? false : (b.letter == "#" ? true : a.letter < b.letter) }
    }

    private var isNew: Bool {
        !query.isEmpty && !saved.contains { $0.name.lowercased() == query.lowercased() }
    }

    private func used(_ one: MealPreset) -> String {
        let count = max(one.uses, (one.useLog ?? []).count)
        return count == 0 ? "not eaten yet" : count == 1 ? "eaten once" : "eaten \(count) times"
    }

    private func finish(_ text: String) {
        dismiss()
        onDone(text)
    }

    private func choose(_ one: MealPreset) {
        AteNames.shared.mark(key: meal.key, name: one.name, state: nil)
        finish("\(meal.date.formatted(date: .omitted, time: .shortened)) is \(one.name)")
    }

    /// A new name: saved as a meal, unstarred, with what was entered this time as its dosing.
    private func makeNew() {
        let name = String(query.prefix(MealPreset.nameLimit))
        var made = MealPreset()
        made.name = name
        made.starred = false
        made.portions = 0
        let size = meal.label?.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) }
        let speed = meal.label?.split(separator: ",").last.map { String($0).trimmingCharacters(in: .whitespaces) }
        let bySize = ["small": 20, "medium": 40, "large": 60]
        let grams = meal.carbs > 0 ? Int(meal.carbs.rounded()) : (size.flatMap { bySize[$0] } ?? 15)
        made.carbsNow = min(max(grams, 5), 150)
        if let size, bySize[size] != nil { made.size = size }
        if let speed, ["fast", "normal", "slow"].contains(speed) { made.speed = speed }
        MealPresetStore.shared.save(made)
        FoodLog.changed("added", meal: made, source: "named")
        AteNames.shared.mark(key: meal.key, name: name, state: nil)
        finish("\(meal.date.formatted(date: .omitted, time: .shortened)) is \(name), a new meal")
    }

    private func row(_ one: MealPreset) -> some View {
        Button { choose(one) } label: {
            HStack(spacing: 8) {
                Image(systemName: one.starred ? "star.fill" : "fork.knife")
                    .foregroundStyle(one.starred ? Color.yellow : Color.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(one.name).foregroundStyle(Color.primary).lineLimit(1)
                    Text(used(one)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let current, current.lowercased() == one.name.lowercased() {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private func letterHeader(_ one: String) -> some View {
        Text(one == groups.first?.letter ? "All meals: \(one)" : one).id("ate-letter-" + one)
    }

    private func letterIndex(_ proxy: ScrollViewProxy) -> some View {
        let letters = groups.map(\.letter)
        return VStack(spacing: 2) {
            ForEach(letters, id: \.self) { one in
                Text(one)
                    .font(.caption2).fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22, height: 16)
            }
        }
        .padding(.vertical, 6)
        .background(Color.chart.opacity(0.85))
        .clipShape(Capsule())
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { value in
                guard !letters.isEmpty else { return }
                let at = Int((value.location.y - 6) / 18)
                proxy.scrollTo("ate-letter-" + letters[min(max(at, 0), letters.count - 1)], anchor: .top)
            }
        )
        .padding(.trailing, 2)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        AteRow(meal: meal, title: meal.what, dim: false)
                    }
                    .listRowBackground(Color.chart)

                    if isNew {
                        Section(
                            footer: Text("Saved as a meal with what you entered this time (\(meal.entered)). It shows on Z-Score too.")
                        ) {
                            Button { makeNew() } label: {
                                Label("New meal: \"\(query)\"", systemImage: "plus.circle.fill")
                                    .fontWeight(.semibold)
                            }
                        }
                        .listRowBackground(Color.chart)
                    }
                    if !aroundNow.isEmpty {
                        Section(header: Text("Eaten around this time before")) { ForEach(aroundNow) { row($0) } }
                            .listRowBackground(Color.chart)
                    }
                    if !starred.isEmpty {
                        Section(header: Text("Starred")) { ForEach(starred) { row($0) } }
                            .listRowBackground(Color.chart)
                    }
                    ForEach(groups, id: \.letter) { group in
                        Section(header: letterHeader(group.letter)) {
                            ForEach(group.meals) { row($0) }
                        }
                        .listRowBackground(Color.chart)
                    }
                    Section(
                        footer: Text("Type or say a name in the search field: it filters your meals as you go, and offers to save a new one when none matches.")
                    ) {
                        Button {
                            AteNames.shared.mark(key: meal.key, name: nil, state: "hidden")
                            finish("\(meal.date.formatted(date: .omitted, time: .shortened)) removed: not a meal")
                        } label: {
                            Label("Not a meal", systemImage: "xmark.circle").foregroundStyle(Color.primary)
                        }
                        Button {
                            AteNames.shared.mark(key: meal.key, name: nil, state: "forgot")
                            finish("\(meal.date.formatted(date: .omitted, time: .shortened)) marked as not remembered")
                        } label: {
                            Label("I don't remember", systemImage: "questionmark.circle").foregroundStyle(Color.primary)
                        }
                    }
                    .listRowBackground(Color.chart)
                }
                .scrollContentBackground(.hidden)
                .overlay(alignment: .trailing) {
                    if groups.count > 1 { letterIndex(proxy) }
                }
            }
            .searchable(
                text: $search,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search, or say or type a new name"
            )
            .trioSettingsBackground()
            .navigationTitle("What was it?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// "Why?": the times the meal was eaten on one chart, the lows labelled, one pill for a meal
/// that counted differently, and one sentence on what the new strategy does.
struct JudgeWhyView: View {
    let proposal: JudgeProposal
    let onDefault: () -> Void
    let onOnce: () -> Void
    let onNotNow: () -> Void
    /// The middle button's words: "this time only" while entering the meal, otherwise it adds
    /// the strategy without making it the default.
    var onceLabel = "Use it this time only"

    @Environment(\.dismiss) private var dismiss

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM"
        return formatter
    }()

    private struct Point: Identifiable {
        let id: String
        let meal: String
        let minute: Double
        let glucose: Double
    }

    private func label(_ use: JudgeProposal.Use) -> String {
        Self.day.string(from: Date(timeIntervalSince1970: use.t / 1000))
    }

    private var points: [Point] {
        proposal.uses.flatMap { use in
            use.chart.compactMap { pair -> Point? in
                guard pair.count == 2 else { return nil }
                return Point(id: "\(use.t)-\(pair[0])", meal: label(use), minute: pair[0], glucose: pair[1])
            }
        }
    }

    private var lows: [Point] {
        proposal.uses.compactMap { use -> Point? in
            guard let low = use.low, let minute = use.lowMin, minute <= 240 else { return nil }
            return Point(id: "low-\(use.t)", meal: label(use), minute: minute, glucose: low)
        }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    Text(proposal.headline)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.purple.opacity(0.18))

                Section {
                    Chart {
                        RectangleMark(yStart: .value("Low", 70), yEnd: .value("High", 180))
                            .foregroundStyle(Color.green.opacity(0.10))
                        ForEach(points) { point in
                            LineMark(x: .value("Minutes", point.minute), y: .value("Glucose", point.glucose))
                                .foregroundStyle(by: .value("Meal", point.meal))
                                .interpolationMethod(.catmullRom)
                        }
                        ForEach(lows) { point in
                            PointMark(x: .value("Minutes", point.minute), y: .value("Glucose", point.glucose))
                                .foregroundStyle(Color.red)
                                .annotation(position: .bottom) {
                                    Text("\(Int(point.glucose)) at \(Int(point.minute)) min").font(.caption2.weight(.bold))
                                }
                        }
                    }
                    .chartXScale(domain: 0 ... 240)
                    .chartXAxis {
                        AxisMarks(values: [0.0, 60.0, 120.0, 180.0, 240.0]) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let minutes = value.as(Double.self) { Text(minutes == 0 ? "meal" : "+\(Int(minutes / 60)) h") }
                            }
                        }
                    }
                    .frame(height: 190)
                    ForEach(Array(proposal.unusual.enumerated()), id: \.offset) { _, item in
                        Text("\(item.when): \(item.text)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.orange.opacity(0.2)))
                            .foregroundStyle(Color.orange)
                    }
                }

                Section {
                    Text(proposal.does).font(.subheadline.weight(.semibold))
                    if let warn = proposal.warn, !warn.isEmpty {
                        Text(warn).font(.caption).foregroundStyle(Color.orange)
                    }
                    if let expect = proposal.expectWords {
                        Text(expect).font(.caption)
                    }
                    if proposal.confirmed == true {
                        Text("\u{2713} Two separate answers agreed").font(.caption.weight(.semibold)).foregroundStyle(Color.green)
                    }
                    if let settings = proposal.settings, !settings.isEmpty {
                        Text("Your settings since these meals: " + settings.joined(separator: "; ") + ".")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let last = proposal.scores?.last {
                        Text(
                            "Its last prediction for this meal \(last.hit ? "held" : "missed"): lowest \(Int(last.got.lowest)) (expected \(Int(last.expect.lowest)) or above), peak \(Int(last.got.peak)) (expected \(Int(last.expect.peak)) or under)."
                        )
                        .font(.caption)
                        .foregroundStyle(last.hit ? Color.green : Color.orange)
                    }
                }

                Section {
                    Button {
                        onDefault()
                        dismiss()
                    } label: {
                        Text("Use it and make it the default").font(.headline).frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.purple)
                    .foregroundStyle(Color.white)
                    Button {
                        onOnce()
                        dismiss()
                    } label: {
                        Text(onceLabel).frame(maxWidth: .infinity)
                    }
                    Button {
                        onNotNow()
                        dismiss()
                    } label: {
                        Text("Not now").frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("Why this strategy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Back") { dismiss() } } }
        }
    }
}

// MARK: - A meal's strategies (2026-12-10)

/// Every strategy a meal has, in words: which is the default, which is in use now, where each
/// came from and how often it has been used. One can be used for this meal only, opened and
/// changed, or a new one made.
struct MealStrategiesView: View {
    let mealId: String
    /// The strategy on the meal being entered.
    let usingLetter: String?
    /// Use this strategy for the meal being entered (the caller works out whether it is the default).
    let onUse: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var meal: MealPreset?

    static func words(_ strategy: MealStrategy) -> String {
        var text = "\(strategy.carbsNow) g now"
        if strategy.portions > 0, strategy.portionGrams > 0 {
            text += ", then \(strategy.portions) \u{00D7} \(strategy.portionGrams) g"
            text += strategy.portions > 1
                ? " every \(strategy.portionMinutes) minutes from \(MealStrategy.clock(strategy.laterStart))"
                : " after \(MealStrategy.clock(strategy.laterStart))"
        } else {
            text += ", nothing later"
        }
        if strategy.hold == true { text += ", bolus held until rising" }
        return text
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM"
        return formatter
    }()

    private func origin(_ strategy: MealStrategy) -> String {
        switch strategy.source {
        case "ai": return "from the judge"
        case "rules": return "from the fixed rules"
        case "dashboard": return "from Z-Score"
        case "watch": return "from the watch"
        default: return strategy.letter == "A" && strategy.from == nil ? "how it was first saved" : "yours"
        }
    }

    private func used(_ strategy: MealStrategy, in meal: MealPreset) -> String {
        let uses = meal.usesOf(strategy.letter)
        guard let last = uses.map(\.date).max() else { return "not used yet" }
        return (uses.count == 1 ? "used once" : "used \(uses.count) times") + " \u{00B7} " + Self.day.string(from: last)
    }

    private func reload() { meal = MealPresetStore.shared.find(mealId) }

    var body: some View {
        NavigationStack {
            List {
                if let meal {
                    ForEach(meal.liveStrategies.reversed()) { strategy in
                        let isDefault = strategy.letter == meal.currentLetter
                        let inUse = strategy.letter == (usingLetter ?? meal.currentLetter)
                        Section {
                            NavigationLink {
                                MealStrategyEditView(mealId: mealId, letter: strategy.letter, onUse: { letter in
                                    onUse(letter)
                                    dismiss()
                                }, onSaved: reload)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Text(strategy.letter).font(.headline)
                                        if isDefault {
                                            Text("default")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(Color.accentColor.opacity(0.22)))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                        Spacer()
                                        if inUse {
                                            Text("using now \u{2713}").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    Text(Self.words(strategy))
                                    Text(origin(strategy) + " \u{00B7} " + used(strategy, in: meal))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 2)
                            }
                            if !inUse {
                                Button("Use this time") {
                                    onUse(strategy.letter)
                                    dismiss()
                                }
                            }
                        }
                        .listRowBackground(inUse ? Color.accentColor.opacity(0.12) : Color.chart)
                    }
                    Section(
                        footer: Text("Tap a strategy to open it. How each one went (peak, lows, the chart) is on the meal's Details page.")
                    ) {
                        NavigationLink {
                            MealStrategyEditView(mealId: mealId, letter: meal.currentLetter, onUse: { letter in
                                onUse(letter)
                                dismiss()
                            }, onSaved: reload)
                        } label: {
                            Label("New strategy", systemImage: "plus")
                        }
                    }
                    .listRowBackground(Color.chart)
                } else {
                    Text("This meal is no longer saved.")
                }
            }
            .navigationTitle(meal?.name ?? "Strategies")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Back") { dismiss() } } }
            .onAppear(perform: reload)
        }
    }
}

/// One strategy, opened: its numbers, the entries it would make if the meal were eaten now, and,
/// once something is changed, the question of how to save it. A strategy that has dosed a meal
/// is never overwritten: a change becomes a new one, so its results stay its own.
struct MealStrategyEditView: View {
    let mealId: String
    let letter: String
    let onUse: (String) -> Void
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false
    @State private var carbsNow = 40
    @State private var portions = 0
    @State private var portionGrams = 15
    @State private var laterStart = 45
    @State private var portionMinutes = 45
    @State private var hold = false
    /// Belongs to the meal, not to this strategy: saved as soon as it is flipped.
    @State private var longMeal = false
    @State private var original: MealStrategy?

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    private var edited: MealStrategy? {
        guard var copy = original else { return nil }
        copy.carbsNow = carbsNow
        copy.portions = portions
        if portions > 0 {
            copy.portionGrams = portionGrams
            copy.laterStart = laterStart
            copy.portionMinutes = portionMinutes
        }
        copy.hold = hold ? true : (original?.hold == nil ? nil : false)
        return copy
    }

    private var changes: [String] {
        guard let original, let edited else { return [] }
        return original.differences(to: edited)
    }

    private var entries: [(grams: Int, at: Date)] {
        guard portions > 0 else { return [] }
        return (0 ..< portions).map { index in
            (portionGrams, Date().addingTimeInterval(Double(laterStart + index * portionMinutes) * 60))
        }
    }

    private func save(makeDefault: Bool) {
        guard var meal = MealPresetStore.shared.find(mealId), let edited else { return }
        var draft = meal
        draft.carbsNow = edited.carbsNow
        draft.portions = edited.portions
        draft.portionGrams = edited.portionGrams
        draft.laterStart = edited.laterStart
        draft.portionMinutes = edited.portionMinutes
        draft.capLater = max(meal.capLater, edited.portions * edited.portionGrams)
        draft.hold = edited.hold
        let made = changes
        let saved = meal.addStrategy(edited: draft, source: "phone", makeDefault: makeDefault)
        MealPresetStore.shared.save(meal)
        FoodLog.changed("strategy", meal: meal, strategy: saved, changes: made)
        onSaved()
        if let saved { onUse(saved) }
        dismiss()
    }

    var body: some View {
        Form {
            Section {
                Stepper("Carbs now: \(carbsNow) g", value: $carbsNow, in: 5 ... 150, step: 5)
            }
            Section(header: Text("Entered later")) {
                Stepper("How many entries: \(portions)", value: $portions, in: 0 ... 8)
                if portions > 0 {
                    Stepper("Grams each: \(portionGrams) g", value: $portionGrams, in: 5 ... 60, step: 5)
                    Stepper("First one after: \(MealStrategy.clock(laterStart))", value: $laterStart, in: 15 ... 180, step: 15)
                    Stepper("Then every: \(portionMinutes) min", value: $portionMinutes, in: 15 ... 120, step: 15)
                }
            }
            Section {
                Toggle("Hold bolus until rising", isOn: $hold)
            }
            Section(
                footer: Text(
                    "For a meal that arrives late and lasts for hours. The later entries then need higher glucose (the Long Meals lines in Settings > Meal Sizes and Slow Meals), and a low or rescue carbs make them wait instead of ending them. It applies to every strategy of this meal and is saved as soon as you flip it."
                )
            ) {
                Toggle("Long meal", isOn: $longMeal)
                    .onChange(of: longMeal) { _, new in
                        guard loaded, var meal = MealPresetStore.shared.find(mealId), (meal.longMeal ?? false) != new else { return }
                        meal.longMeal = new ? true : nil
                        MealPresetStore.shared.save(meal)
                    }
            }
            Section(
                header: Text("If eaten now"),
                footer: Text("\(carbsNow + portions * (portions > 0 ? portionGrams : 0)) g in all.")
            ) {
                HStack {
                    Text("\(carbsNow) g")
                    Spacer()
                    Text("now").foregroundStyle(.secondary)
                }
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    HStack {
                        Text("\(entry.grams) g")
                        Spacer()
                        Text(Self.clock.string(from: entry.at)).foregroundStyle(.secondary)
                    }
                }
            }
            if changes.isEmpty {
                Section(
                    footer: Text(
                        "Nothing changed yet. A change to a strategy that has been used is saved as a new one, so this one's results stay its own."
                    )
                ) {}
            } else {
                Section(
                    header: Text("Save as a new strategy?"),
                    footer: Text("Either way it is saved and can be made the default later. You go back to the meal with it filled in.")
                ) {
                    Text("What changes: " + changes.joined(separator: "; ") + ".").font(.footnote)
                    Button {
                        save(makeDefault: true)
                    } label: {
                        Text("Use it from now on (default)").font(.headline).frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.accentColor)
                    .foregroundStyle(Color.white)
                    Button {
                        save(makeDefault: false)
                    } label: {
                        Text("Use it this time only").frame(maxWidth: .infinity)
                    }
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        .navigationTitle("Strategy " + letter)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded, let meal = MealPresetStore.shared.find(mealId) else { return }
            loaded = true
            let found = meal.strategy(letter) ?? meal.asStrategy(letter)
            original = found
            carbsNow = found.carbsNow
            portions = found.portions
            portionGrams = max(5, found.portionGrams)
            laterStart = max(15, found.laterStart)
            portionMinutes = max(15, found.portionMinutes)
            hold = found.hold ?? false
            longMeal = meal.longMeal ?? false
        }
    }
}
