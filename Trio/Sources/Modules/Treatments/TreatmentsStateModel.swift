import Combine
import CoreData
import Foundation
import LocalAuthentication
import LoopKit
import Observation
import SwiftUI
import Swinject

extension Treatments {
    @Observable final class StateModel: BaseStateModel<Provider> {
        @ObservationIgnored @Injected() var unlockmanager: UnlockManager!
        @ObservationIgnored @Injected() var apsManager: APSManager!
        @ObservationIgnored @Injected() var broadcaster: Broadcaster!
        @ObservationIgnored @Injected() var pumpHistoryStorage: PumpHistoryStorage!
        @ObservationIgnored @Injected() var settings: SettingsManager!
        @ObservationIgnored @Injected() var garminManager: GarminManager!
        @ObservationIgnored @Injected() var nsManager: NightscoutManager!
        @ObservationIgnored @Injected() var carbsStorage: CarbsStorage!
        @ObservationIgnored @Injected() var glucoseStorage: GlucoseStorage!
        @ObservationIgnored @Injected() var determinationStorage: DeterminationStorage!
        @ObservationIgnored @Injected() var bolusCalculationManager: BolusCalculationManager!
        @ObservationIgnored @Injected() var smartSenseManager: SmartSenseManager!
        @ObservationIgnored @Injected() var cronometerMealDetector: CronometerMealDetector!
        @ObservationIgnored @Injected() var signalPipeline: OrefSignalPipeline!
        @ObservationIgnored @Injected() var algorithmTelemetryManager: AlgorithmTelemetryManager!

        var lowGlucose: Decimal = 70
        var highGlucose: Decimal = 180
        var glucoseColorScheme: GlucoseColorScheme = .staticColor

        var predictions: Predictions?
        var amount: Decimal = 0
        var insulinRecommended: Decimal = 0
        var insulinRequired: Decimal = 0
        var units: GlucoseUnits = .mgdL
        var threshold: Decimal = 0
        var maxBolus: Decimal = 0
        var maxExternal: Decimal { maxBolus * 3 }
        var maxIOB: Decimal = 0
        var maxCOB: Decimal = 0
        var errorString: Decimal = 0
        var evBG: Decimal = 0
        var insulin: Decimal = 0
        var isf: Decimal = 0
        var error: Bool = false
        var minGuardBG: Decimal = 0
        var minDelta: Decimal = 0
        var expectedDelta: Decimal = 0
        /// oref's lowest forecast. 999 means "oref did not report one": it returns early on a
        /// calibration, a noisy or stale sensor or an old temp basal, and writes no number. Zero was
        /// read as a real forecast and silently blocked the dose, so the sentinel follows oref's own
        /// convention of 999 for unset.
        static let minPredBGNotKnown: Decimal = 999
        var minPredBG: Decimal = Treatments.StateModel.minPredBGNotKnown
        var lastLoopDate: Date?
        var isAwaitingDeterminationResult: Bool = false
        var carbRatio: Decimal = 0

        var addButtonPressed: Bool = false

        var target: Decimal = 0
        var cob: Int16 = 0
        var iob: Decimal = 0

        var currentBG: Decimal = 0
        var fifteenMinInsulin: Decimal = 0
        var deltaBG: Decimal = 0
        var targetDifferenceInsulin: Decimal = 0
        var targetDifference: Decimal = 0
        var wholeCob: Decimal = 0
        var wholeCobInsulin: Decimal = 0
        var iobInsulinReduction: Decimal = 0
        var wholeCalc: Decimal = 0
        var factoredInsulin: Decimal = 0
        var insulinCalculated: Decimal = 0
        var fraction: Decimal = 0
        var basal: Decimal = 0
        var fattyMeals: Bool = false
        var fattyMealFactor: Decimal = 0
        var useFattyMealCorrectionFactor: Bool = false
        var displayPresets: Bool = true
        var confirmBolus: Bool = false

        var currentBasal: Decimal = 0
        var currentCarbRatio: Decimal = 0
        var currentBGTarget: Decimal = 0
        var currentISF: Decimal = 0

        var sweetMeals: Bool = false
        var sweetMealFactor: Decimal = 0
        var useSuperBolus: Bool = false
        var superBolusInsulin: Decimal = 0

        var toughMeals: Bool = false
        var useToughMeal: Bool = false
        var toughMealHighBGWarning: Bool = false
        var toughMealHighIOBWarning: Bool = false
        var toughMealAutoSuggested: Bool = false

        var meal: [CarbsEntry]?
        var carbs: Decimal = 0
        var fat: Decimal = 0
        var protein: Decimal = 0
        var note: String = ""

        var date = Date()
        var defaultDate = Date()
        /// True once the time was set by hand (or by picking a detected meal). Until then the
        /// entry's time is "now", however long the page has been open: on 2026-12-08 a page left
        /// open since 9:29 am saved a 12:47 pm lunch at 9:29, so Trio saw the bolus and no carbs.
        var dateTouched = false

        /// Brings an untouched time up to now. Called when the app comes back to the front and
        /// again just before saving.
        func freshenDate() {
            guard !dateTouched, abs(date.timeIntervalSinceNow) > 30 else { return }
            let now = Date()
            date = now
            defaultDate = now
        }

        /// "Ate" label chosen on this screen: small / medium / large and fast / normal / slow.
        /// Saved as a label at the entry's time. With stage 2 on (Meal Sizes and Slow Meals)
        /// choosing a size also fills in that size's carbs and the recommended bolus, as the
        /// watch does; both stay editable and nothing is given until the button is pressed.
        var ateSize: String?
        var ateSpeed: String?
        /// Low guard, rule 1: set by the calculator when earlier carbs are not showing up.
        var lowGuardStale: LowGuard.Stale?
        /// The recommendation before rule 1 took anything off (for the note and the record).
        var lowGuardBefore: Decimal = 0
        /// One Face ID for a bolus split by rule 2: the part given now does not ask again.
        private var skipUnlockOnce = false

        /// Low guard, rule 2: glucose is falling into this meal with insulin on board.
        var lowGuardFalling: LowGuard.Falling? {
            guard carbs > 0, amount > 0, !externalInsulin else { return nil }
            return LowGuard.falling(fall15: Double(truncating: deltaBG as NSNumber), iob: Double(truncating: iob as NSNumber))
        }

        /// The hold switch is on for part of the bolus: that part is held until glucose is rising
        /// and the rest is given now. Nil when the switch is off or set to hold all of it.
        /// Staged hold (2026-12-12): the hold now takes the whole bolus and gives it in two parts
        /// itself, so nothing is split off to give at once. Always nil; kept for the callers.
        var lowGuardSplit: (now: Decimal, held: Decimal)? { nil }

        /// The two parts the staged hold would make of this bolus (second is 0 when it is too small to split).
        var holdParts: (first: Decimal, second: Decimal) {
            let total = min(amount, maxBolus)
            guard holdStaged else { return (total, 0) }
            let first = apsManager.roundBolus(amount: total * Decimal(HeldBolusConfig.firstPercent) / 100)
            let second = total - first
            let least = Decimal(HeldBolusConfig.leastUnits)
            return first < least || second < least ? (total, 0) : (first, second)
        }

        /// The share the hold switch offers besides "all of it": the falling rule's setting.
        var holdPartPercent: Int { LowGuardConfig.fallingHeld }

        /// Under the hold switch: why it is on or off, when glucose is falling into this meal.
        var holdReason: String? {
            guard !holdWhy.isEmpty else { return nil }
            if holdOffDay {
                return holdBolus
                    ? "You switched it on. Even date: the comparison leaves it off (\(holdWhy))."
                    : "Even date: the comparison leaves it off. It would be on because \(holdWhy)."
            }
            return holdBolus ? "On because \(holdWhy)." : "You switched it off. Still: \(holdWhy)."
        }

        /// What the low guards are doing to this bolus, in words, for the dose step.
        var lowGuardNote: String? {
            let live = !LowGuardConfig.recordOnly
            var lines: [String] = []
            if let stale = lowGuardStale, carbs > 0 {
                let less: Decimal = apsManager.roundBolus(amount: Decimal(stale.units))
                let grams = Int(stale.staleCarbs.rounded())
                let fall: String = lowGuardGlucose(-stale.fall30)
                let first = "\(grams) g from earlier is not showing up (glucose down \(fall) in 30 min), so it counts at \(stale.countedPercent)%: "
                let second: String = live
                    ? "\(less) U less than the \(lowGuardBefore) U it would have been."
                    : "\(less) U would come off (record only)."
                lines.append(first + second)
            }
            // The falling rule speaks under the hold switch. Only when that switch is not offered
            // (Held Meal Bolus is off) does it get a line here.
            if let falling = lowGuardFalling, !HeldBolusConfig.enabled {
                let onBoard: Decimal = apsManager.roundBolus(amount: Decimal(falling.iob))
                let fall: String = lowGuardGlucose(-falling.fall15)
                lines.append(
                    "Falling \(fall) in 15 min with \(onBoard) U on board: the bolus would be held, but Staged Hold is switched off."
                )
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }

        /// A glucose difference in his units.
        private func lowGuardGlucose(_ value: Double) -> String {
            units == .mgdL ? "\(Int(value.rounded()))" : Decimal(value).formattedAsMmolL
        }

        /// Hold the bolus until glucose is rising above its line (held meal bolus, when switched on).
        var holdBolus: Bool = false

        // MARK: Unified meal plan (2026-12-13)

        /// The unified system is on (Settings > Meals and dosing).
        var planOn: Bool { PlanConfig.enabled }
        /// The meal flow has filled in or changed the plan for this entry.
        var planActive = false
        /// Carbs in all, as typed. Nothing is added to them.
        var planTotal: Decimal = 0
        /// Share of the carbs entered now (the slider).
        var planShare: Double = 1
        var planLong = false
        /// Later portions: how many, minutes to the first, minutes apart.
        var planCount = 0
        var planFirst = 45
        var planGap = 45
        /// The Now bolus waits for the rise; and why. Touched: he flipped the switch himself.
        var planWait = false
        var planWaitWhy = ""
        var planWaitTouched = false
        /// The dose step is showing: give or wait stays as it was shown, so it cannot change under his thumb.
        var planWaitFrozen = false
        /// The calculator gives 0 only because the forecast dips under 54: the sums are offered as a
        /// bolus that waits for the rise, and cannot be given now (2026-12-14).
        var forecastHeld = false
        /// He moved the Now and Later slider himself: the Long meal switch leaves the share alone.
        var planShareTouched = false
        /// The saved meal rose fast last time (rise, minutes): it starts with everything counted now.
        var planFast: (rise: Double, at: Int)?
        /// What the plan numbers were last filled in for (a saved meal, or a new one).
        var planFilledFor: String?
        /// The id of the plan made for this entry, so it can be ended if the carbs are not saved.
        var planMadeId: String?
        /// The pod is busy with another bolus: this one goes on the list and is given when it is free.
        var planPodBusy: Bool { planOn && isBolusInProgress && amount > 0 && carbs > 0 && !externalInsulin && !planWait }

        /// The later carbs as they will be entered: the carbs in all less what is entered now.
        var planLater: [(grams: Double, minutes: Int)] {
            guard planOn, planActive else { return [] }
            let later = Double(truncating: planTotal as NSNumber) - Double(truncating: carbs as NSNumber)
            guard later >= 1, PlanConfig.switches(at: Date()).later else { return [] }
            return PlanEngine.portions(
                later: later, count: max(1, planCount), firstAfterMinutes: Double(planFirst), gapMinutes: Double(planGap),
                from: date, long: planLong, PlanConfig.settings
            ).map { (grams: $0.grams, minutes: Int(($0.due.timeIntervalSince(date) / 60).rounded())) }
        }

        /// Fills the plan from the saved meal picked (its own carbs now and later), or starts a new meal at all now.
        @MainActor func planFill() {
            guard planOn else { return }
            let s = PlanConfig.settings
            if UserDefaults.standard.object(forKey: Self.planEnabledAtKey) == nil {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.planEnabledAtKey)
            }
            if let preset = atePreset, let split = atePresetSplit {
                let key = "meal:\(preset.id):\(atePortion ?? "usual"):\(ateStrategyOnce ?? "")"
                guard planFilledFor != key else { return }
                planFilledFor = key
                planShareTouched = false
                planTotal = Decimal(split.counted.rounded())
                // The typed total, when the saved portions are only a rounding away from it.
                if (atePortion ?? "usual") == "usual", ateStrategyOnce == nil, let typed = preset.typedTotal,
                   abs(Double(typed) - split.counted) < Double(max(1, split.later.count)) { planTotal = Decimal(typed) }
                planShare = split.counted > 0 ? min(1, split.now / split.counted) : 1
                planCount = split.later.count
                planFirst = split.later.first?.minutes ?? Int(s.defaultGapMinutes)
                planGap = split.later.count > 1 ? split.later[1].minutes - split.later[0].minutes : max(15, preset.portionMinutes)
                planLong = preset.longMeal ?? false
                // A meal that rose fast last time: everything counted now, Long meal off (2026-12-14).
                let uses = (preset.useLog ?? []).sorted { $0.date > $1.date }.compactMap(\.early)
                planFast = PlanEngine.isFast(uses, s)
                if planFast != nil {
                    planShare = 1
                    planLong = false
                }
            } else {
                // A photo's estimate does not refill the plan: it is a proposal, applied only on step 2
                // and only while the carbs are as they were when the photo was taken.
                let key = "new"
                guard planFilledFor != key else { return }
                planFilledFor = key
                planShareTouched = false
                planTotal = carbs
                planFast = nil
                planShare = 1
                planCount = 0
                planFirst = Int(s.defaultGapMinutes)
                planGap = Int(s.defaultGapMinutes)
                planLong = false
                carbs = min(planTotal, maxCarbs)
                ateFilledCarbs = carbs
            }
            planActive = true
            planWaitTouched = false
            planWaitFrozen = false
        }

        /// After a meal's record was filled in (step 2 just opened): a meal now known to be fast starts
        /// all now, unless he already moved the slider.
        @MainActor func planRecheckFast() async {
            guard planOn, let preset = atePreset, !planShareTouched else { return }
            let uses = (preset.useLog ?? []).sorted { $0.date > $1.date }.compactMap(\.early)
            let fast = PlanEngine.isFast(uses, PlanConfig.settings)
            let was = planFast != nil
            planFast = fast
            if fast != nil, !was {
                planShare = 1
                planLong = false
                await planApply()
            }
        }

        // MARK: "Last time" (2026-12-13)

        private static let lastTimeAnswersKey = "Plan.lastTimeAnswers"

        /// The newest use of a meal that is 8 hours old and scored.
        func planLastUse(_ meal: MealPreset) -> MealUse? {
            (meal.useLog ?? []).filter { $0.scored && $0.date < Date().addingTimeInterval(-8 * 3600) }.max { $0.date < $1.date }
        }

        /// What he answered for this use, in words (nil: not answered).
        func planLastTimeAnswer(_ use: MealUse) -> String? {
            (UserDefaults.standard.dictionary(forKey: Self.lastTimeAnswersKey) as? [String: String])?[use.id]
        }

        private func planNoteLastTime(_ use: MealUse, _ words: String) {
            var all = UserDefaults.standard.dictionary(forKey: Self.lastTimeAnswersKey) as? [String: String] ?? [:]
            all[use.id] = words
            if all.count > 300 { all = Dictionary(uniqueKeysWithValues: all.suffix(300).map { ($0.key, $0.value) }) }
            UserDefaults.standard.set(all, forKey: Self.lastTimeAnswersKey)
        }

        func planKeepLastTime(_ use: MealUse) {
            planNoteLastTime(use, "You kept it as it was.")
        }

        /// "Use N g": the meal gets a new default strategy with the new total (the change in the
        /// later part, or in the part counted now), and step 2 fills in from it.
        @MainActor func planUseLastTime(use: MealUse, total: Int, later: Bool, allNow: Bool = false) async {
            guard let id = atePresetId, var meal = MealPresetStore.shared.find(id) else { return }
            let nowGrams = meal.carbsNow
            let laterGrams = meal.portions * meal.portionGrams
            let before = meal.typedTotal ?? (nowGrams + laterGrams)
            var edited = meal
            if allNow {
                edited.carbsNow = total
                edited.portions = 0
            } else if later, meal.portions > 0, total - nowGrams >= meal.portions {
                edited.portionGrams = max(1, Int((Double(total - nowGrams) / Double(meal.portions)).rounded()))
                edited.capLater = max(edited.capLater, edited.portions * edited.portionGrams)
            } else {
                edited.carbsNow = max(5, total - laterGrams)
            }
            guard let letter = meal.addStrategy(edited: edited, source: "lastTime", makeDefault: true) else { return }
            meal.typedTotal = total
            MealPresetStore.shared.save(meal)
            FoodLog.changed(
                "strategy", meal: meal, strategy: letter,
                changes: ["carbs in all \(before) g to \(total) g (Last time)"], source: "lastTime"
            )
            planNoteLastTime(use, allNow ? "Set to \(total) g, all counted now." : "Set to \(total) g.")
            reloadAtePresets()
            ateStrategyOnce = nil
            planFilledFor = nil
            await ateSelectionChanged()
        }

        /// The carbs in all for the record: the plan's total inside the meal flow, else what was typed.
        private var planEnteredGrams: Double {
            Double(truncating: (PlanConfig.enabled && planActive ? max(planTotal, carbs) : carbs) as NSNumber)
        }

        /// Rescue carbs, Just bolus or Just carbs pressed on step 1 after a meal was started and left:
        /// the meal's carbs, bolus, name and photo do not follow onto those pages.
        @MainActor func planLeaveMealFlow() async {
            let hadMeal = planActive || atePresetId != nil || !ateNewName.isEmpty
            planActive = false
            planFilledFor = nil
            planWaitTouched = false
            planWaitFrozen = false
            planShareTouched = false
            planFast = nil
            guard planOn, hadMeal else { return }
            atePresetId = nil
            ateStrategyOnce = nil
            ateSize = nil
            ateSpeed = nil
            ateNewName = ""
            atePhotoFile = nil
            atePhotoGrams = nil
            ateFilledCarbs = nil
            ateFilledBolus = nil
            planTotal = 0
            planShare = 1
            planLong = false
            planCount = 0
            carbs = 0
            amount = 0
            forecastHeld = false
            planEvaluateWait()
            await updateForecasts()
            insulinCalculated = await calculateInsulin()
        }

        /// A proposal for a new meal (from its name, or from a photo with the name): carbs in all, the
        /// share counted now, and whether it is a long meal. It fills step 2; everything stays his to change.
        @MainActor func planApplyProposal(grams: Double?, nowPercent: Double?, long: Bool?) async {
            guard planOn, atePresetId == nil else { return }
            let s = PlanConfig.settings
            if let grams, grams >= 1 { planTotal = Decimal(Int(min(grams, 300).rounded())) }
            if long == true {
                planLong = true
                planShare = s.longNowShare
                planCount = s.longPortions
                planFirst = Int(s.longFirstMinutes)
                planGap = Int(s.defaultGapMinutes)
            } else if let percent = nowPercent {
                planShare = min(max((percent / 5).rounded() * 5 / 100, 0), 1)
                if planShare < 1, planCount == 0 {
                    planCount = s.defaultPortions
                    planFirst = Int(s.defaultGapMinutes)
                    planGap = Int(s.defaultGapMinutes)
                }
            }
            await planApply()
        }

        /// Whether the Now bolus waits, by the rules; left alone once he has flipped the switch.
        @MainActor func planEvaluateWait() {
            guard planOn, !planWaitTouched, !planWaitFrozen, !forecastHeld else { return }
            let s = PlanConfig.settings
            // The readings the loop last saw, with the same freshness rule as the watch: an old
            // reading is not fresh, and with no fresh reading the bolus waits.
            let seen = PlanStore.shared.trendNow(s)
            let why = PlanEngine.waitReason(
                trend: seen.trend, fresh: seen.fresh, paused: PlanStore.shared.paused, mealSaysWait: planActive && atePreset?.hold == true,
                on: PlanConfig.switches(at: Date()).wait, s
            )
            planWait = why != nil
            planWaitWhy = why ?? ""
        }

        /// The carbs in all, the slider or the Long tick changed: what is entered now follows, then the forecast and the bolus.
        @MainActor func planApply() async {
            planActive = true
            let followsSuggestion = amount == 0 || amount == ateFilledBolus
            let now = (Double(truncating: planTotal as NSNumber) * planShare).rounded()
            carbs = min(Decimal(Int(now)), maxCarbs)
            ateFilledCarbs = carbs
            planEvaluateWait()
            await updateForecasts()
            insulinCalculated = await calculateInsulin()
            if followsSuggestion {
                amount = insulinCalculated
                ateFilledBolus = amount
            }
            planForecastHold()
        }

        @MainActor func planSetTotal(_ total: Decimal) async {
            planTotal = min(max(total, 0), 300)
            await planApply()
        }

        @MainActor func planSetShare(_ share: Double) async {
            planShare = min(max(share, 0), 1)
            planShareTouched = true
            if planShare < 1, planCount == 0 {
                let s = PlanConfig.settings
                planCount = s.defaultPortions
                planFirst = Int(s.defaultGapMinutes)
                planGap = Int(s.defaultGapMinutes)
            }
            await planApply()
        }

        @MainActor func planSetLong(_ on: Bool) async {
            planLong = on
            if on {
                let s = PlanConfig.settings
                if !planShareTouched { planShare = s.longNowShare }
                planCount = s.longPortions
                planFirst = Int(s.longFirstMinutes)
                planGap = Int(s.defaultGapMinutes)
            }
            await planApply()
        }

        /// Insulin on board, carbs on board and the glucose trend, for the dose step.
        var planTrendWord: String { PlanStore.shared.trendNow(PlanConfig.settings).trend?.word ?? "" }

        private static let planExtraKey = "Plan.extraAnswered"
        /// When the unified meal plan was first seen switched on (seconds since 1970).
        static let planEnabledAtKey = "Plan.enabledAt"

        /// A saved meal that still carries the old slow split's extra (its later carbs were saved at
        /// one and a half times what was typed): the grams typed when it was made, and the grams saved.
        /// Asked once per meal; nil when it does not apply or was answered.
        var planExtraQuestion: (typed: Int, saved: Int)? {
            guard planOn, let preset = atePreset, preset.portions > 0, preset.portionGrams > 0 else { return nil }
            let answered = UserDefaults.standard.stringArray(forKey: Self.planExtraKey) ?? []
            guard !answered.contains(preset.id) else { return nil }
            let now = Double(preset.carbsNow)
            let saved = preset.carbsNow + preset.portions * preset.portionGrams
            // Only the use that made the meal counts (the earliest one, from before the unified plan was
            // switched on). It recorded the grams typed in all: more than the carbs now, less than what
            // was saved, with the later carbs about one and a half times the rest. A later use that
            // happens to fit that pattern says nothing about how the meal was saved.
            let enabledAt = (UserDefaults.standard.object(forKey: Self.planEnabledAtKey) as? Double)
                .map { Date(timeIntervalSince1970: $0) } ?? Date()
            guard let first = (preset.useLog ?? []).min(by: { $0.date < $1.date }), first.date < enabledAt,
                  let typed = first.enteredGrams, typed > now + 1, typed < Double(saved) - 1,
                  abs((Double(saved) - now) - 1.5 * (typed - now)) <= 4 else { return nil }
            return (Int(typed.rounded()), saved)
        }

        /// The answer to that question. "Use what I typed" takes the extra off the saved meal's later
        /// carbs (its carbs now stay); "keep" leaves the meal as it is. Either way it is not asked again.
        @MainActor func planAnswerExtra(useTyped: Bool) async {
            guard let preset = atePreset, let question = planExtraQuestion else { return }
            var answered = UserDefaults.standard.stringArray(forKey: Self.planExtraKey) ?? []
            answered.append(preset.id)
            UserDefaults.standard.set(answered, forKey: Self.planExtraKey)
            if useTyped {
                var meal = preset
                let before = meal.portions * meal.portionGrams
                let later = max(0, question.typed - meal.carbsNow)
                meal.portionGrams = max(1, Int((Double(later) / Double(max(1, meal.portions))).rounded()))
                let after = meal.portions * meal.portionGrams
                MealPresetStore.shared.save(meal)
                FoodLog.changed(
                    "changed", meal: meal,
                    changes: ["later carbs \(before) g to \(after) g: the old slow split's extra taken off"], source: "phone"
                )
                reloadAtePresets()
            }
            planFilledFor = nil
            await ateSelectionChanged()
        }

        /// The size word kept on the record for a new meal typed in grams.
        func planSizeTag(_ grams: Double) -> String {
            let v = MealPlanConfig.current
            let all: [(String, Double)] = [("small", Double(v.gramsSmall)), ("medium", Double(v.gramsMedium)), ("large", Double(v.gramsLarge))]
            return all.min { abs($0.1 - grams) < abs($1.1 - grams) }?.0 ?? "medium"
        }
        /// Always 100 since the staged hold (the hold takes the whole bolus). Kept for the record.
        var holdPercent: Int = 100
        /// Held in two parts (the second only if the meal climbs), or all on the first part's rule.
        var holdStaged: Bool = true
        /// Why the switch came on by itself (or would have, on an "off" day of the comparison). Empty: no reason applies.
        var holdWhy: String = ""
        /// The comparison is running and today is an "off" day: the switch does not come on by itself.
        var holdOffDay: Bool = false
        /// The switch was put on by the falling rule (and so starts on part of the bolus).
        var holdBecauseFalling: Bool = false
        /// The switch is offered: the feature is on, there are carbs and a pump bolus to hold.
        var canHoldBolus: Bool {
            // The unified meal plan has its own "waits for the rise" (planWait below).
            !PlanConfig.enabled && HeldBolusConfig.enabled && amount > 0 && carbs > 0 && !externalInsulin
        }
        /// Glucose it has to be above, rising, before the held bolus is given.
        var holdBolusLine: Int {
            Int(HeldBolusConfig.line(startBG: Double(truncating: currentBG as NSNumber)))
        }
        /// What the size last filled in. Carbs or a bolus that differ from these were typed,
        /// and are left alone when the size or speed changes.
        var ateFilledCarbs: Decimal?
        /// The size or saved meal the carbs were filled in for: picking another one starts again
        /// from its own amount, and drops any "this time" change made to the one before.
        var ateFilledFor: String?
        var ateFilledBolus: Decimal?
        /// A starred meal preset chosen in place of a size, and today's portion of it.
        var atePresetId: String?
        var atePortion: String? = "usual"
        var atePresets: [MealPreset] = MealPresetConfig.enabled && MealPlanConfig.suggestEnabled ? MealPresetStore.shared.starred : []

        /// Another of the meal's strategies, for this meal only ("use once").
        var ateStrategyOnce: String?
        /// A photo taken for this meal: the saved file and what it estimated.
        var atePhotoFile: String?
        var atePhotoGrams: Double?
        /// A name for a new meal: saves it to the list when the treatment is entered.
        var ateNewName: String = ""
        /// Bumped when the saved list changes, so the page reads it again.
        var ateListVersion = 0

        /// The chosen meal, from everything saved (starred or not), with the once-only strategy applied.
        var atePreset: MealPreset? {
            guard MealPresetConfig.enabled, MealPlanConfig.suggestEnabled, let id = atePresetId,
                  let found = MealPresetStore.shared.find(id) else { return nil }
            if let once = ateStrategyOnce { return found.applying(once) }
            return found
        }

        func reloadAtePresets() {
            atePresets = MealPresetConfig.enabled && MealPlanConfig.suggestEnabled ? MealPresetStore.shared.starred : []
            ateListVersion += 1
        }

        /// Keeps a photo with this meal. Returns the file name.
        func keepAtePhoto(_ image: UIImage, grams: Double?) {
            let name = UUID().uuidString + ".jpg"
            if let data = image.jpegData(compressionQuality: 0.6) {
                try? data.write(to: MealPresetStore.photoFolder.appendingPathComponent(name))
                atePhotoFile = name
            }
            atePhotoGrams = grams
        }
        /// What the chosen preset enters: carbs now, and the later portions.
        var atePresetSplit: MealPlanPolicy.Split? {
            atePreset.map { MealPlanPolicy.split(preset: $0, portion: atePortion ?? "usual", MealPlanConfig.current) }
        }

        var carbsRequired: Decimal?
        var useFPUconversion: Bool = false
        var dish: String = ""
        var selection: MealPresetStored?
        var summation: [String] = []
        var maxCarbs: Decimal = 0
        var maxFat: Decimal = 0
        var maxProtein: Decimal = 0

        var id_: String = ""
        var summary: String = ""

        var externalInsulin: Bool = false
        var showInfo: Bool = false

        // SmartSense
        var smartSenseEnabled: Bool = false
        var smartSenseResult: SmartSenseResult?
        var smartSenseOverride: Double = 0.0
        var detectedMeals: [DetectedMeal] = []
        var selectedMealID: UUID?

        /// When the user picks a SavedMeal from the picker on this screen,
        /// we remember its id so the meal-window activation after saveMeal()
        /// can seed classification + phantom-COB + extended duration from
        /// the meal's defaults. Nil for plain carb entries.
        var pendingSavedMealId: UUID?

        /// Set when saveMeal() detects a recent carb entry with identical
        /// macros — the view binds an alert to this and resumes the held
        /// continuation when the user picks. Cleared after every decision.
        var duplicateCarbAlert: DuplicateCarbAlert?
        struct DuplicateCarbAlert: Identifiable {
            let id = UUID()
            let existingCarbs: Decimal
            let existingFat: Decimal
            let existingProtein: Decimal
            let secondsAgo: Int
            let proceed: CheckedContinuation<Bool, Never>
        }
        var smartSenseMaxAdjustment: Double = 0.20
        var glucoseFromPersistence: [GlucoseStored] = []
        var determination: [OrefDetermination] = []
        var preprocessedData: [(id: UUID, forecast: Forecast, forecastValue: ForecastValue)] = []
        var predictionsForChart: Predictions?
        var simulatedDetermination: Determination?
        @MainActor var determinationObjectIDs: [NSManagedObjectID] = []

        var minForecast: [Int] = []
        var maxForecast: [Int] = []
        @MainActor var minCount: Int = 12 // count of Forecasts drawn in 5 min distances, i.e. 12 means a min of 1 hour
        var forecastDisplayType: ForecastDisplayType = .cone
        var isSmoothingEnabled: Bool = false
        var stops: [Gradient.Stop] = []

        let now = Date.now

        let viewContext = CoreDataStack.shared.persistentContainer.viewContext
        let glucoseFetchContext = CoreDataStack.shared.newTaskContext()
        let determinationFetchContext = CoreDataStack.shared.newTaskContext()
        let pumpHistoryFetchContext = CoreDataStack.shared.newTaskContext()

        var isActive: Bool = false

        var showDeterminationFailureAlert = false
        var determinationFailureMessage = ""

        // Queue for handling Core Data change notifications
        private let queue = DispatchQueue(label: "TreatmentsStateModel.queue", qos: .userInitiated)
        private var coreDataPublisher: AnyPublisher<Set<NSManagedObjectID>, Never>?
        private var subscriptions = Set<AnyCancellable>()

        typealias PumpEvent = PumpEventStored.EventType

        var bolusProgress: Decimal?
        var isBolusInProgress: Bool { bolusProgress != nil }
        var lastPumpBolus: PumpEventStored?

        func unsubscribe() {
            subscriptions.forEach { $0.cancel() }
            subscriptions.removeAll()
        }

        override func subscribe() {
            guard isActive else {
                return
            }

            debug(.bolusState, "subscribe fired")
            // A page left open while the phone was away: when Trio comes back to the front the
            // time moves up to now (unless set by hand) and the suggestion is worked out again.
            // Done here, not as a view modifier: the page's body is at the type-checker's limit.
            Foundation.NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    self.freshenDate()
                    Task { @MainActor in
                        await self.updateForecasts()
                        self.insulinCalculated = await self.calculateInsulin()
                    }
                }
                .store(in: &subscriptions)
            coreDataPublisher =
                changedObjectsOnManagedObjectContextDidSavePublisher()
                    .receive(on: queue)
                    .share()
                    .eraseToAnyPublisher()
            registerHandlers()
            registerSubscribers()
            setupBolusStateConcurrently()
            subscribeToBolusProgress()
        }

        deinit {
            debug(.bolusState, "StateModel deinit called")
        }

        private var hasCleanedUp = false

        func cleanupTreatmentState() {
            guard !hasCleanedUp else { return }
            hasCleanedUp = true

            unsubscribe()
            cronometerMealDetector?.stopObserving()
            lifetime = Lifetime()

            broadcaster?.unregister(DeterminationObserver.self, observer: self)
            broadcaster?.unregister(BolusFailureObserver.self, observer: self)

            debug(.bolusState, "StateModel cleanup() finished")
        }

        private func setupBolusStateConcurrently() {
            debug(.bolusState, "Setting up bolus state concurrently...")
            Task {
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            self.setupGlucoseArray()
                        }
                        group.addTask {
                            self.setupDeterminationsAndForecasts()
                        }
                        group.addTask {
                            await self.setupSettings()
                        }
                        group.addTask {
                            self.registerObservers()
                        }
                        group.addTask {
                            await self.setupSmartSense()
                            self.setupLastBolus()
                        }

                        // Wait for all tasks to complete
                        try await group.waitForAll()
                    }
                } catch let error as NSError {
                    debug(.default, "Failed to setup bolus state concurrently: \(error)")
                }
            }
        }

        /// Mirrors `apsManager.bolusProgress` (a `CurrentValueSubject<Decimal?, Never>`) directly into the
        /// state model so the View can read both the progress fraction (0.0–1.0) and a derived in-progress
        /// flag. Stored in `lifetime` to match the Home module's pattern (HomeStateModel.registerObservers).
        private func subscribeToBolusProgress() {
            apsManager.bolusProgress
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusProgress, on: self)
                .store(in: &lifetime)
        }

        func cancelBolus() {
            Task {
                await apsManager.cancelBolus(nil)
                try? await apsManager.determineBasalSync()
            }
        }

        // MARK: - Basal

        private enum SettingType {
            case basal
            case carbRatio
            case bgTarget
            case isf
        }

        func getAllSettingsValues() async {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await self.getCurrentSettingValue(for: .basal)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .carbRatio)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .bgTarget)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .isf)
                }
                group.addTask {
                    let getMaxBolus = await self.provider.getPumpSettings().maxBolus
                    await MainActor.run {
                        self.maxBolus = getMaxBolus
                    }
                }
                group.addTask {
                    let getPreferences = await self.provider.getPreferences()
                    await MainActor.run {
                        self.maxIOB = getPreferences.maxIOB
                        self.maxCOB = getPreferences.maxCOB
                    }
                }
            }
        }

        private func setupDeterminationsAndForecasts() {
            Task {
                async let getAllSettingsDefaults: () = getAllSettingsValues()
                async let setupDeterminations: () = setupDeterminationsArray()

                await getAllSettingsDefaults
                await setupDeterminations

                // Determination has updated, so we can use this to draw the initial Forecast Chart
                let forecastData = await mapForecastsForChart()
                await updateForecasts(with: forecastData)
            }
        }

        private func registerObservers() {
            broadcaster.register(DeterminationObserver.self, observer: self)
            broadcaster.register(BolusFailureObserver.self, observer: self)
        }

        @MainActor private func setupSettings() async {
            units = settingsManager.settings.units
            fraction = settings.settings.overrideFactor
            fattyMeals = settings.settings.fattyMeals
            fattyMealFactor = settings.settings.fattyMealFactor
            sweetMeals = settings.settings.sweetMeals
            sweetMealFactor = settings.settings.sweetMealFactor
            toughMeals = settings.settings.toughMeals
            displayPresets = settings.settings.displayPresets
            confirmBolus = settings.settings.confirmBolus
            forecastDisplayType = settings.settings.forecastDisplayType
            lowGlucose = settingsManager.settings.low
            highGlucose = settingsManager.settings.high
            maxCarbs = settings.settings.maxCarbs
            maxFat = settings.settings.maxFat
            maxProtein = settings.settings.maxProtein
            useFPUconversion = settingsManager.settings.useFPUconversion
            isSmoothingEnabled = settingsManager.settings.smoothGlucose
            glucoseColorScheme = settingsManager.settings.glucoseColorScheme

            // SmartSense
            smartSenseEnabled = settings.settings.smartSenseSettings.enabled
            smartSenseMaxAdjustment = settings.settings.smartSenseSettings.maxAdjustment
        }

        private func setupSmartSense() async {
            let ssSettings = settings.settings.smartSenseSettings
            guard ssSettings.enabled else { return }

            // Start Cronometer meal detection only if nutrition reading is enabled
            if settings.settings.readNutritionFromHealth {
                cronometerMealDetector.startObserving()

                // Subscribe to meal updates
                cronometerMealDetector.mealsPublisher
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] meals in
                        self?.detectedMeals = meals
                    }
                    .store(in: &subscriptions)
            }

            // Compute initial SmartSense result
            let autosensRatio = await provider.getAutosensRatio()
            let result = await smartSenseManager.computeSensitivity(autosensRatio: autosensRatio)
            await MainActor.run {
                smartSenseResult = result
                smartSenseOverride = result.blendedSuggestion
            }
        }

        private func getCurrentSettingValue(for type: SettingType) async {
            let now = Date()
            let calendar = Calendar.current
            let entries: [(start: String, value: Decimal)]

            switch type {
            case .basal:
                let basalEntries = await provider.getBasalProfile()
                entries = basalEntries.map { ($0.start, $0.rate) }
            case .carbRatio:
                let carbRatios = await provider.getCarbRatios()
                entries = carbRatios.schedule.map { ($0.start, $0.ratio) }
            case .bgTarget:
                let bgTargets = await provider.getBGTargets()
                entries = bgTargets.targets.map { ($0.start, $0.low) }
            case .isf:
                let isfValues = await provider.getISFValues()
                entries = isfValues.sensitivities.map { ($0.start, $0.sensitivity) }
            }

            for (index, entry) in entries.enumerated() {
                guard let entryTime = TherapySettingsUtil.parseTime(entry.start) else {
                    debug(.default, "Invalid entry start time: \(entry.start)")
                    continue
                }

                let entryComponents = calendar.dateComponents([.hour, .minute, .second], from: entryTime)
                let entryStartTime = calendar.date(
                    bySettingHour: entryComponents.hour!,
                    minute: entryComponents.minute!,
                    second: entryComponents.second ?? 0, // Set seconds to 0 if not provided
                    of: now
                )!

                let entryEndTime: Date
                if index < entries.count - 1 {
                    if let nextEntryTime = TherapySettingsUtil.parseTime(entries[index + 1].start) {
                        let nextEntryComponents = calendar.dateComponents([.hour, .minute, .second], from: nextEntryTime)
                        entryEndTime = calendar.date(
                            bySettingHour: nextEntryComponents.hour!,
                            minute: nextEntryComponents.minute!,
                            second: nextEntryComponents.second ?? 0,
                            of: now
                        )!
                    } else {
                        entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
                    }
                } else {
                    entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
                }

                if now >= entryStartTime, now < entryEndTime {
                    await MainActor.run {
                        switch type {
                        case .basal:
                            currentBasal = entry.value
                        case .carbRatio:
                            currentCarbRatio = entry.value
                        case .bgTarget:
                            currentBGTarget = entry.value
                        case .isf:
                            currentISF = entry.value
                        }
                    }
                    return
                }
            }
        }

        // MARK: - Tough Meal Auto-Detection and Gating

        /// Check if fat+protein content should auto-suggest tough meal
        @MainActor func evaluateToughMealAutoSuggestion() {
            guard toughMeals, !useToughMeal else { return }

            let fatPlusProtein = fat + protein
            // Auto-suggest when fat+protein > 40g AND carbs > 30g
            if fatPlusProtein > 40, carbs > 30 {
                toughMealAutoSuggested = true
            } else {
                toughMealAutoSuggested = false
            }
        }

        /// Check if current BG or IOB should show a warning when tough meal is toggled on
        @MainActor func evaluateToughMealGates() {
            toughMealHighBGWarning = useToughMeal && currentBG > 180
            toughMealHighIOBWarning = useToughMeal && iob > 1.5
        }

        // MARK: Slow meals (stage 3)

        /// With "Enter later portions as carbs" on and the meal labelled slow (a size chosen too),
        /// only part of the typed carbs counts now; the rest is entered later by the meal plan.
        /// Nil when that does not apply, and everything counts now as before.
        var slowMealSplit: MealPlanPolicy.Split? {
            // A preset has its own later carbs; the carbs field then holds only what counts now.
            guard atePresetId == nil else { return nil }
            // Unified meal plan: the carbs field always holds what is entered now; later carbs are the plan's.
            guard !PlanConfig.enabled else { return nil }
            guard MealPlanConfig.autoEnabled, ateSize != nil, ateSpeed == "slow", carbs > 0 else { return nil }
            let split = MealPlanPolicy.split(
                counted: Double(truncating: min(carbs, maxCarbs) as NSNumber), speed: "slow", MealPlanConfig.current
            )
            return split.later.isEmpty ? nil : split
        }

        /// The carbs the calculator doses for and the carb entry holds.
        var carbsCountedNow: Decimal {
            slowMealSplit.map { Decimal($0.now) } ?? carbs
        }

        // MARK: CALCULATIONS FOR THE BOLUS CALCULATOR

        /// Calculate insulin recommendation
        func calculateInsulin() async -> Decimal {
            // Safely get minPredBG on main thread
            let localMinPredBG = await MainActor.run {
                minPredBG
            }

            // Use the cob value of the simulation if we have a simulated determination
            var simulatedCOB: Int16?
            if let simulatedCobValue = simulatedDetermination?.cob {
                // Convert Decimal to Int16 and cap at maxCOB
                let cobInt16 = Int16(truncating: NSDecimalNumber(decimal: simulatedCobValue))
                let maxCobInt16 = Int16(truncating: NSDecimalNumber(decimal: maxCOB))
                simulatedCOB = min(maxCobInt16, cobInt16)
            }

            // Check if this is a backdated entry by comparing with the default date using a tolerance
            let isBackdated = abs(date.timeIntervalSince(defaultDate)) > 1.0

            let result = await bolusCalculationManager.handleBolusCalculation(
                carbs: carbsCountedNow,
                useFattyMealCorrection: useFattyMealCorrectionFactor,
                useSuperBolus: useSuperBolus,
                lastLoopDate: apsManager.lastLoopDate,
                minPredBG: localMinPredBG,
                simulatedCOB: simulatedCOB,
                isBackdated: isBackdated
            )

            // Update state properties with calculation results on main thread
            await MainActor.run {
                targetDifference = result.targetDifference
                targetDifferenceInsulin = result.targetDifferenceInsulin
                wholeCob = result.wholeCob
                wholeCobInsulin = result.wholeCobInsulin
                iobInsulinReduction = result.iobInsulinReduction
                superBolusInsulin = result.superBolusInsulin
                wholeCalc = result.wholeCalc
                factoredInsulin = result.factoredInsulin
                fifteenMinInsulin = result.fifteenMinutesInsulin
            }

            // Unified meal plan: insulin still waiting for an earlier meal is not offered a second time.
            let waiting = Decimal(PlanStore.shared.waitingUnits)
            let recommended = apsManager.roundBolus(amount: max(0, result.insulinCalculated - waiting))

            // Low guard, rule 1: earlier carbs that are not showing up count for less. Left alone
            // for a backdated entry, where the carbs on board are worked out afresh.
            let seen: (cob: Double, fall30: Double?, ratio: Double, fraction: Double) = await MainActor.run {
                var fall: Double?
                if let newest = glucoseFromPersistence.first, let at = newest.date, Date().timeIntervalSince(at) < 12 * 60,
                   let earlier = glucoseFromPersistence.first(where: { ($0.date ?? at) <= at.addingTimeInterval(-25 * 60) }),
                   let was = earlier.date, at.timeIntervalSince(was) <= 42 * 60
                {
                    fall = Double(newest.glucose) - Double(earlier.glucose)
                }
                return (
                    Double(cob), fall, Double(truncating: carbRatio as NSNumber), Double(truncating: fraction as NSNumber)
                )
            }
            let stale = isBackdated ? nil : LowGuard.stale(
                cob: seen.cob, newCarbs: Double(truncating: carbsCountedNow as NSNumber), fall30: seen.fall30,
                carbRatio: seen.ratio, fraction: seen.fraction
            )
            await MainActor.run {
                lowGuardStale = recommended > 0 ? stale : nil
                lowGuardBefore = recommended
                // Unified meal plan: give or wait is worked out with every recalculation (any page).
                if PlanConfig.enabled { planEvaluateWait() }
            }
            if let stale, recommended > 0, !LowGuardConfig.recordOnly {
                let reduced = max(0, result.factoredInsulin - Decimal(stale.units))
                return apsManager.roundBolus(amount: max(0, min(result.insulinCalculated, reduced) - waiting))
            }
            return recommended
        }

        /// When insulin already waits for another meal, the recommendation is less by that much:
        /// say so, naming the meal (2026-12-14: a 0.35 U offer for 45 g, with 3.65 U waiting for a
        /// meal deleted in History, looked like a wrong sum).
        var waitingElsewhereNote: String? {
            guard PlanConfig.enabled, carbsCountedNow > 0 else { return nil }
            let running = PlanStore.shared.snapshot.plans.filter { $0.finishedAt == nil && $0.waitingUnits >= 0.05 }
            guard !running.isEmpty else { return nil }
            let waiting = running.reduce(0) { $0 + $1.waitingUnits }
            let f = DateFormatter(); f.timeStyle = .short
            let names = running.map { "\($0.name) (\(f.string(from: $0.mealAt)))" }.joined(separator: ", ")
            let w = String(format: "%.2f", waiting)
            let sums = apsManager.roundBolus(amount: max(0, factoredInsulin))
            return "The sums come to \(sums) U; \(w) U already waits for \(names), so this meal adds \(insulinCalculated) U. If that meal is a mistake, cancel it on the Home screen first."
        }

        /// Why the recommendation is zero although the sums come to a dose: the calculator's own
        /// stops (glucose or the lowest forecast under 54, or no loop for 15 minutes). Words only.
        var noDoseReason: String? {
            guard insulinCalculated == 0, carbsCountedNow > 0, wholeCalc > 0 else { return nil }
            if forecastHeld {
                let show: (Decimal) -> String = { self.units == .mgdL ? "\(Int(truncating: $0 as NSNumber))" : $0.formattedAsMmolL }
                let seen = minPredBG >= Treatments.StateModel.minPredBGNotKnown
                    ? "oref reported no forecast (a calibration, a noisy or stale sensor, or an old temp basal)"
                    : "the forecast without this bolus dips to \(show(minPredBG))"
                return "Nothing now: \(seen) before this food arrives. The \(amount) U the sums come to waits for the rise below, and never goes while that forecast is under \(Int(PlanConfig.settings.forecastStop))."
            }
            let would = apsManager.roundBolus(amount: factoredInsulin)
            let sums = would > 0 ? " The sums alone come to \(would) U." : ""
            if Date().timeIntervalSince(apsManager.lastLoopDate) > 15 * 60 {
                return "No bolus recommended: the loop has not run for 15 minutes." + sums
            }
            let show: (Decimal) -> String = { self.units == .mgdL ? "\(Int(truncating: $0 as NSNumber))" : $0.formattedAsMmolL }
            if currentBG < 54 {
                return "No bolus recommended: glucose is under \(show(54))." + sums
            }
            if minPredBG < 54 {
                return "No bolus recommended: the forecast without this bolus dips to \(show(minPredBG)) before this food arrives (the stop is under \(show(54))). Log the carbs and look again in 10 to 15 minutes." + sums
            }
            return nil
        }

        /// The sums, when the calculator gives 0 only because the lowest forecast is under 54 (glucose
        /// itself 54 or more, the loop run in the last 15 minutes). Nil otherwise.
        var forecastHoldUnits: Decimal? {
            guard PlanConfig.enabled, planOn, PlanConfig.settings.forecastHoldOn, !externalInsulin else { return nil }
            guard insulinCalculated == 0, carbsCountedNow > 0, wholeCalc > 0 else { return nil }
            guard Date().timeIntervalSince(apsManager.lastLoopDate) <= 15 * 60, currentBG >= 54, minPredBG < 54 else { return nil }
            let waiting = Decimal(PlanStore.shared.waitingUnits)
            let units = apsManager.roundBolus(amount: min(max(0, factoredInsulin - waiting), maxBolus))
            return units > 0 ? units : nil
        }

        /// Offers the sums as a bolus that waits for the rise when only the forecast stops it; the
        /// switch is locked on while it does. Undone when the forecast no longer stops it.
        @MainActor func planForecastHold() {
            if let units = forecastHoldUnits {
                if amount == 0 || amount == ateFilledBolus || forecastHeld {
                    amount = units
                    ateFilledBolus = units
                }
                forecastHeld = true
                planWait = true
                planWaitWhy = "the forecast dips under \(Int(PlanConfig.settings.forecastStop))"
            } else if forecastHeld {
                forecastHeld = false
                if amount == ateFilledBolus {
                    amount = insulinCalculated
                    ateFilledBolus = amount
                }
                let frozen = planWaitFrozen
                planWaitFrozen = false
                planWaitTouched = false
                planEvaluateWait()
                planWaitFrozen = frozen
            }
        }

        /// Carbs a size stands for (Settings > Meal Sizes and Slow Meals).
        func ateSizeCarbs(_ size: String) -> Decimal {
            Decimal(MealPlanPolicy.split(size: size, speed: "normal", MealPlanConfig.current).counted)
        }

        /// Called when the Ate size or speed changes: fills in the size's carbs and the
        /// recommended bolus (stage 2 on), then redoes the forecast and the recommendation.
        @MainActor func ateSelectionChanged() async {
            let fills = MealPlanConfig.suggestEnabled
            if let split = atePresetSplit {
                // A preset and a size are one or the other.
                if ateSize != nil { ateSize = nil; ateSpeed = nil }
                let key = "meal:" + (atePresetId ?? "")
                if carbs == 0 || carbs == ateFilledCarbs || (ateFilledCarbs != nil && ateFilledFor != key) {
                    carbs = min(Decimal(split.now), maxCarbs)
                    ateFilledCarbs = carbs
                    ateFilledFor = key
                }
            } else if fills, !PlanConfig.enabled, let size = ateSize {
                let key = "size:" + size
                if carbs == 0 || carbs == ateFilledCarbs || (ateFilledCarbs != nil && ateFilledFor != key) {
                    carbs = min(ateSizeCarbs(size), maxCarbs)
                    ateFilledCarbs = carbs
                    ateFilledFor = key
                }
            } else if !PlanConfig.enabled, let filled = ateFilledCarbs {
                // size cleared: take back what it filled in, unless the carbs were changed since
                if carbs == filled { carbs = 0 }
                ateFilledCarbs = nil
                ateFilledFor = nil
            }
            // Staged hold: the switch comes on by itself when glucose is under the line, for a slow
            // meal that is not rising, or when falling with insulin on board. He can flip it on the dose step.
            // Unified meal plan: the plan's numbers come from the meal picked; the bolus waits by its own rule.
            if PlanConfig.enabled {
                planFill()
                planEvaluateWait()
            }
            if HeldBolusConfig.enabled, !PlanConfig.enabled {
                let slow = (atePreset?.speedTag ?? ateSpeed) == "slow"
                let why = HeldBolusConfig.armReason(
                    bg: Double(truncating: currentBG as NSNumber), change15: Double(truncating: deltaBG as NSNumber),
                    iob: Double(truncating: iob as NSNumber), slow: slow
                )
                holdWhy = why ?? ""
                holdOffDay = HeldBolusConfig.offDay()
                holdBolus = (why != nil && !holdOffDay) || atePreset?.hold == true
                holdBecauseFalling = lowGuardFalling != nil && why?.contains("falling") == true
                holdPercent = 100
                holdStaged = true
            }
            await updateForecasts()
            insulinCalculated = await calculateInsulin()
            if PlanConfig.enabled ? (planActive && carbs > 0) : (fills && (ateSize != nil || atePresetId != nil) && ateFilledCarbs != nil) {
                if amount == 0 || amount == ateFilledBolus {
                    amount = insulinCalculated
                    ateFilledBolus = amount
                }
            } else if let filled = ateFilledBolus {
                if amount == filled { amount = 0 }
                ateFilledBolus = nil
            }
            planForecastHold()
        }

        /// Moves the carbs of the size or saved meal picked, for this entry only. What was filled
        /// in stays on record (so the entry shows as changed), and the suggested bolus follows
        /// unless the bolus was changed by hand.
        @MainActor func ateNudgeCarbs(by delta: Decimal) async {
            let next = min(max(carbs + delta, 0), maxCarbs)
            guard next != carbs else { return }
            let followsSuggestion = amount == 0 || amount == ateFilledBolus
            carbs = next
            await updateForecasts()
            insulinCalculated = await calculateInsulin()
            if followsSuggestion, ateFilledBolus != nil {
                amount = insulinCalculated
                ateFilledBolus = amount
            }
        }

        /// For the record: a meal entered on the phone from an Ate size, with what was filled in
        /// and what was actually entered and given.
        private func logAteMealConfirmed(size: String, planId: String, split: MealPlanPolicy.Split?, sizeCarbs filled: Decimal? = nil) {
            guard MealPlanConfig.suggestEnabled else { return }
            let sizeCarbs = Double(truncating: (filled ?? ateSizeCarbs(size)) as NSNumber)
            let entered = Double(truncating: carbs as NSNumber)
            let recommended = Double(truncating: insulinCalculated as NSNumber)
            let given = Double(truncating: amount as NSNumber)
            let later = split?.later.reduce(0.0) { $0 + $1.grams } ?? 0
            algorithmTelemetryManager.logEvent(AlgorithmTelemetryEvent(
                kind: .mealPlanConfirmed,
                timestamp: Date(),
                windowId: nil,
                payload: [
                    "planId": .string(planId),
                    "size": .string(size),
                    "speed": .string(ateSpeed ?? "normal"),
                    "carbs": .double(filled != nil ? entered : (split?.now ?? entered)),
                    "units": .double(given),
                    "offeredUnits": .double(recommended),
                    "bolus": .bool(given > 0),
                    "laterLive": .bool(split != nil),
                    "carbsLater": .double(later),
                    "source": .string("phone"),
                    "sizeCarbs": .double(sizeCarbs),
                    "enteredCarbs": .double(entered),
                    "carbsChanged": .bool(abs(entered - sizeCarbs) >= 0.5),
                    "bolusChanged": .bool(abs(given - recommended) >= 0.025),
                    "external": .bool(externalInsulin)
                ]
            ))
        }

        /// Saves the new meal being set up without logging it: no carbs, no insulin, no use.
        /// Returns its name, or nil when there is nothing to save yet (no name or no carbs).
        func saveNewMealForLater() -> String? {
            let name = ateNewName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard atePresetId == nil, !name.isEmpty, carbs > 0 else { return nil }
            var meal = MealPreset()
            meal.name = String(name.prefix(MealPreset.nameLimit))
            meal.starred = false
            meal.portions = 0
            meal.size = ateSize
            meal.speed = ateSpeed ?? "normal"
            let split = slowMealSplit
            meal.carbsNow = Int((split?.now ?? Double(truncating: carbs as NSNumber)).rounded())
            if let later = split?.later, let first = later.first {
                meal.portions = later.count
                meal.portionGrams = Int(first.grams.rounded())
                meal.laterStart = first.minutes
                meal.portionMinutes = later.count > 1 ? later[1].minutes - first.minutes : 45
                meal.capLater = max(60, meal.portions * meal.portionGrams)
            }
            meal.uses = 0
            MealPresetStore.shared.save(meal)
            // "saved": made ahead of time, not eaten. Nothing downstream counts it as a meal.
            FoodLog.changed("added", meal: meal, source: "saved")
            return meal.name
        }

        /// A new meal's dosing can be changed before it is dosed (2026-12-13): the meal is saved
        /// under its name with what the size and speed worked out, and from there it is a saved
        /// meal like any other, with its strategy page (carbs now, later entries at any speed,
        /// hold, long meal). Returns the saved meal's id, or nil when it has no name or no carbs yet.
        /// Nothing is logged or dosed here.
        func saveNewMealToEditDosing() -> String? {
            guard let name = saveNewMealForLater() else { return nil }
            return MealPresetStore.shared.presets.last(where: { $0.name == name && $0.uses == 0 })?.id
                ?? MealPresetStore.shared.presets.last(where: { $0.name == name })?.id
        }

        /// A new meal that was given a name (or a photo) is saved to the list, with this meal as
        /// its first use. Its dosing is what was entered: the carbs counted now, and the later
        /// portions of a slow meal.
        private func saveNewMealIfNamed() {
            let name = ateNewName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard atePresetId == nil, !name.isEmpty, carbs > 0 else { return }
            var meal = MealPreset()
            meal.name = String(name.prefix(MealPreset.nameLimit))
            meal.starred = false
            meal.portions = 0
            meal.size = ateSize
            meal.speed = ateSpeed ?? "normal"
            let split = slowMealSplit
            meal.carbsNow = Int((split?.now ?? Double(truncating: carbs as NSNumber)).rounded())
            // Unified meal plan: the meal is saved with the split and schedule it was logged with.
            let planned = PlanConfig.enabled ? planLater : []
            if PlanConfig.enabled { meal.longMeal = planLong ? true : nil; meal.speed = planned.isEmpty ? "normal" : "slow" }
            if let later = PlanConfig.enabled ? (planned.isEmpty ? nil : planned) : split?.later, let first = later.first {
                meal.portions = later.count
                meal.portionGrams = Int(first.grams.rounded())
                meal.laterStart = first.minutes
                meal.portionMinutes = later.count > 1 ? later[1].minutes - first.minutes : 45
                meal.capLater = max(60, meal.portions * meal.portionGrams)
            }
            if PlanConfig.enabled, planActive, !planned.isEmpty { meal.typedTotal = Int(planEnteredGrams.rounded()) }
            meal.uses = 1
            meal.useLog = [MealUse(
                date: date, strategy: "A", carbsNow: Double(meal.carbsNow),
                carbsLater: Double(meal.portions * meal.portionGrams),
                units: Double(truncating: amount as NSNumber), source: "phone",
                photo: atePhotoFile, photoGrams: atePhotoGrams, enteredGrams: planEnteredGrams, ratio: RatioAt.value(date)
            )]
            MealPresetStore.shared.save(meal)
            // History shows the meal by its name, not by the size it was entered with ("S fast"
            // for a new meal called Blackberries, 2026-12-10). Queued behind the label's own
            // creation, which is also handed to the main queue.
            let eatenAt = date
            let mealName = meal.name
            DispatchQueue.main.async {
                if let label = WatchLabelStore.shared.label(forCarbsAt: eatenAt) {
                    WatchLabelStore.shared.change(label, date: label.date, text: String(mealName.prefix(40)))
                }
            }
            // Always recorded at the time it was eaten, like the carbs and the label, never at the
            // time it was typed in: a meal logged afterwards belongs to when it was eaten.
            algorithmTelemetryManager.logEvent(AlgorithmTelemetryEvent(
                kind: .foodChanged, timestamp: date, windowId: nil,
                payload: [
                    "action": .string("added"), "meal": .string(meal.name), "source": .string("phone"),
                    "ateAt": .double(date.timeIntervalSince1970),
                    // The saved meals with this one in them, as every other meal change sends:
                    // without it the new meal was not on Z-Score's "My meals" until some later change.
                    "mealId": .string(meal.id), "strategy": .string("A"), "list": .string(FoodLog.listJSON())
                ]
            ))
        }

        // MARK: - Button tasks

        func invokeTreatmentsTask() {
            Task {
                debug(.bolusState, "invokeTreatmentsTask fired")
                await MainActor.run {
                    self.addButtonPressed = true
                    self.freshenDate()
                }

                // "Ate" label: recorded at the entry's time, whatever else is entered. A size is
                // needed; the speed is "normal" unless one was chosen.
                if let preset = atePreset, let split = atePresetSplit {
                    // A meal preset: the label carries the preset, and the plan with its later
                    // portions is made from the preset's profile (real with stage 3 on).
                    let planId = UUID().uuidString
                    let portion = atePortion ?? "usual"
                    garminManager.logPresetLabel(
                        preset: preset, portion: portion, date: date, source: "phone", id: "", planId: planId
                    )
                    // Unified meal plan: its own list holds the later carbs (made below); the older plan stays out of it.
                    let live = !PlanConfig.enabled && MealPlanConfig.autoEnabled && !split.later.isEmpty
                    if live { MealPlanShadow.shared.markLive(planId) }
                    if carbs > 0 {
                        // The typed total is kept on the meal when its saved portions are only a rounding away.
                        if PlanConfig.enabled, planActive, portion == "usual", ateStrategyOnce == nil,
                           var kept = MealPresetStore.shared.find(preset.id), kept.portions > 0,
                           abs(planEnteredGrams - Double(kept.carbsNow + kept.portions * kept.portionGrams)) < Double(kept.portions),
                           kept.typedTotal != Int(planEnteredGrams.rounded())
                        {
                            kept.typedTotal = Int(planEnteredGrams.rounded())
                            MealPresetStore.shared.save(kept)
                        }
                        MealPresetStore.shared.noteUse(preset.id, use: MealUse(
                            date: date, strategy: preset.currentLetter, portion: portion,
                            carbsNow: Double(truncating: carbs as NSNumber),
                            carbsLater: PlanConfig.enabled ? planLater.reduce(0.0) { $0 + $1.grams } : split.later.reduce(0.0) { $0 + $1.grams },
                            units: Double(truncating: amount as NSNumber), source: "phone",
                            photo: atePhotoFile, photoGrams: atePhotoGrams,
                            enteredGrams: planEnteredGrams, ratio: RatioAt.value(date)
                        ))
                    }
                    logAteMealConfirmed(
                        size: preset.name + (portion == "usual" ? "" : " (\(portion))"), planId: planId,
                        split: live ? split : nil, sizeCarbs: Decimal(split.now)
                    )
                } else if let size = ateSize ?? (PlanConfig.enabled && planActive && carbs > 0 ? planSizeTag(Double(truncating: planTotal as NSNumber)) : nil) {
                    // Unified meal plan: a new meal typed in grams keeps a size word for the record only.
                    // A slow meal with stage 3 on: the plan is made from the typed carbs and its
                    // later portions are real (the carbs entry below holds only the share counted now).
                    let split = slowMealSplit
                    let planId = UUID().uuidString
                    garminManager.logMealLabel(
                        size: size, speed: ateSpeed ?? (PlanConfig.enabled && !planLater.isEmpty ? "slow" : "normal"), date: date, source: "phone", id: "",
                        planId: planId, carbs: split != nil ? Double(truncating: carbs as NSNumber) : nil
                    )
                    if split != nil { MealPlanShadow.shared.markLive(planId) }
                    logAteMealConfirmed(size: size, planId: planId, split: split)
                }
                saveNewMealIfNamed()
                if let photoGrams = atePhotoGrams, carbs > 0 {
                    let total = PlanConfig.enabled
                        ? Double(truncating: carbs as NSNumber) + planLater.reduce(0.0) { $0 + $1.grams }
                        : Double(truncating: carbs as NSNumber) + (atePresetSplit?.later.reduce(0.0) { $0 + $1.grams } ?? 0)
                    let mealName = atePreset?.name ?? (ateNewName.isEmpty ? "New meal" : ateNewName)
                    var log = MealPresetStore.shared.photoLog
                    log.append(MealPhotoRecord(
                        date: date, meal: mealName, photoGrams: photoGrams, enteredGrams: total, photo: atePhotoFile
                    ))
                    MealPresetStore.shared.photoLog = log
                    algorithmTelemetryManager.logEvent(AlgorithmTelemetryEvent(
                        kind: .foodChanged, timestamp: date, windowId: nil,
                        payload: [
                            "action": .string("photo"), "meal": .string(mealName),
                            "photoGrams": .double(photoGrams), "enteredGrams": .double(total)
                        ]
                    ))
                }

                // Activate tough meal mode if toggled on
                if useToughMeal, !PlanConfig.enabled {
                    settings.settings.toughMealActivationDate = Date()
                    settings.settings.toughMealStartingBG = currentBG
                    settings.settings.toughMealIOBAtDose = iob
                    let fatPlusProtein = fat + protein
                    settings.settings.toughMealFatPlusProtein = fatPlusProtein
                    settings.settings.toughMealAutoDetected = toughMealAutoSuggested

                    debug(
                        .bolusState,
                        "Tough Meal mode activated. BG=\(currentBG), IOB=\(iob), Fat+Protein=\(fatPlusProtein), autoSuggested=\(toughMealAutoSuggested), gate=\(Self.toughMealGateReason(currentBG: currentBG, iob: iob))"
                    )
                }

                let isInsulinGiven = amount > 0
                let isCarbsPresent = carbs > 0
                let isFatPresent = fat > 0
                let isProteinPresent = protein > 0

                // A bolus to be held is approved and put on hold BEFORE the carbs are saved. While it
                // is held the loop gives no automatic boluses (OpenAPS.swift), and the hold has to
                // exist before the loop first sees the carbs. (2026-12-06: the hold was made 45 s
                // after the carbs, and the loop gave 3.3 U for them in the next 25 minutes.)
                var heldHere = false

                // Low guards: what rules 1 and 2 did, or would have done, to this bolus.
                if isInsulinGiven, isCarbsPresent, !externalInsulin {
                    let live = !LowGuardConfig.recordOnly
                    let common: [String: AlgorithmTelemetryJSONValue] = [
                        "bg": .double(Double(truncating: currentBG as NSNumber)),
                        "iob": .double(Double(truncating: iob as NSNumber)),
                        "cob": .double(Double(cob)),
                        "carbs": .double(Double(truncating: carbs as NSNumber)),
                        "bolus": .double(Double(truncating: amount as NSNumber))
                    ]
                    if let stale = lowGuardStale {
                        var more = common
                        more["staleCarbs"] = .double(stale.staleCarbs)
                        more["fall30"] = .double(stale.fall30)
                        more["countedPercent"] = .double(Double(stale.countedPercent))
                        more["unitsOff"] = .double(stale.units)
                        more["recommendedBefore"] = .double(Double(truncating: lowGuardBefore as NSNumber))
                        more["recommended"] = .double(Double(truncating: insulinCalculated as NSNumber))
                        LowGuard.log(rule: "staleCarbs", live: live, more)
                    }
                    if let falling = lowGuardFalling {
                        var more = common
                        more["fall15"] = .double(falling.fall15)
                        let holding = holdBolus && canHoldBolus
                        // What he left the switch on: part, all, or off (he flipped it, the held
                        // meal bolus is off, or the rules are record-only).
                        more["choice"] = .string(!holding ? "off" : (lowGuardSplit != nil ? "part" : "all"))
                        more["switchedOnByRule"] = .bool(holdBecauseFalling)
                        more["heldPercent"] = .double(holding ? Double(holdPercent) : 0)
                        if let split = lowGuardSplit {
                            more["now"] = .double(Double(truncating: split.now as NSNumber))
                            more["held"] = .double(Double(truncating: split.held as NSNumber))
                        }
                        LowGuard.log(rule: "falling", live: holding, more)
                    }
                }

                // Unified meal plan: the plan is made BEFORE the carbs are saved. A bolus that waits is
                // approved here, once, and automatic boluses are off from this moment (PlanStore.add),
                // so the loop cannot dose for these carbs before the list is first stepped.
                // It applies to the meal flow and to "Just carbs" with a bolus (which has no later carbs).
                if PlanConfig.enabled, isCarbsPresent || !planLater.isEmpty {
                    // The pod is busy with another bolus (usually an automatic one): this bolus is approved
                    // here and goes when the pod is free, re-checked against what is called for by then.
                    let podBusy = isInsulinGiven && !planWait && !externalInsulin && isBolusInProgress
                    let waits = isInsulinGiven && (planWait || podBusy) && !externalInsulin
                    if waits {
                        do {
                            guard try await unlockmanager.unlock() else { return hideModal() }
                        } catch {
                            await MainActor.run {
                                self.showDeterminationFailureAlert = true
                                self.determinationFailureMessage = parseAuthenticationError(from: error)
                            }
                            return
                        }
                        heldHere = true
                    }
                    let planSettings = PlanConfig.settings
                    // The entry's own time. (A local named `date` is declared further down in this task, so the
                    // model's property is named explicitly here.)
                    let mealAt = self.date
                    let later = planLater
                    if waits || !later.isEmpty {
                        let mealName = planActive ? (atePreset?.name ?? (ateNewName.isEmpty ? "Meal" : ateNewName)) : "Carbs"
                        let units = isInsulinGiven && !externalInsulin ? Double(truncating: min(amount, maxBolus) as NSNumber) : 0
                        let loggedAt = Date()
                        var plan = PlanEngine.makePlan(
                            id: UUID().uuidString, name: mealName, loggedAt: loggedAt, mealAt: mealAt,
                            typedCarbs: Double(truncating: (planActive ? planTotal : carbs) as NSNumber), nowCarbs: Double(truncating: carbs as NSNumber),
                            long: planActive && planLong, startBG: currentBG > 0 ? Double(truncating: currentBG as NSNumber) : nil,
                            bolusUnits: units, waits: waits,
                            waitWhy: podBusy ? "the pod was busy" : (planWaitWhy.isEmpty ? "switched on by hand" : planWaitWhy),
                            waitedForFall: !podBusy && planWaitWhy.contains("falling"),
                            portions: later.map { PlanPortion(grams: $0.grams, due: mealAt.addingTimeInterval(Double($0.minutes) * 60)) },
                            gapMinutes: Double(planGap), switches: { () -> PlanSwitches in
                                // A fast meal gets no "after" carbs: they are not food (Dec 14 oatmeal).
                                var sw = PlanConfig.switches(at: loggedAt)
                                if planActive, planFast != nil { sw.after = false }
                                return sw
                            }(), planSettings
                        )
                        if podBusy { plan.podBusy = true }
                        PlanStore.shared.add(plan, planSettings)
                        planMadeId = plan.id
                        if podBusy { PlanStore.shared.podBusyWatcher?() }
                        algorithmTelemetryManager.logEvent(AlgorithmTelemetryEvent(
                            kind: .plan, timestamp: loggedAt, windowId: nil,
                            payload: [
                                "action": .string("logged"), "plan": .string(plan.id), "meal": .string(mealName),
                                "typedCarbs": .double(plan.typedCarbs), "nowCarbs": .double(plan.nowCarbs),
                                "laterCarbs": .double(plan.laterPlanned), "portions": .double(Double(plan.portions.count)),
                                "long": .bool(plan.long), "bolus": .double(units), "waits": .bool(waits),
                                "why": .string(waits ? plan.waitWhy : ""), "touched": .bool(planWaitTouched), "podBusy": .bool(podBusy),
                                "bg": .double(Double(truncating: currentBG as NSNumber)),
                                "ateAt": .double(mealAt.timeIntervalSince1970), "arm": .string(plan.switches.arm), "source": .string("phone")
                            ]
                        ))
                    }
                }

                // The hold switch is on for part of the bolus (low guard, rule 2, or his own choice):
                // part is given now and part is held until glucose is rising, by the same machinery
                // as a held meal bolus (so no automatic boluses while it waits). Approved once, here.
                if isInsulinGiven, let split = lowGuardSplit {
                    do {
                        guard try await unlockmanager.unlock() else { return hideModal() }
                    } catch {
                        await MainActor.run {
                            self.showDeterminationFailureAlert = true
                            self.determinationFailureMessage = parseAuthenticationError(from: error)
                        }
                        return
                    }
                    let mealName = atePreset?.name ?? (ateNewName.isEmpty ? (ateSize ?? "meal") : ateNewName)
                    for event in HeldBolusStore.shared.hold(
                        units: Double(truncating: split.held as NSNumber),
                        startBG: Double(truncating: currentBG as NSNumber), meal: mealName
                    ) {
                        algorithmTelemetryManager.logEvent(event)
                    }
                    await MainActor.run { self.amount = split.now }
                    if split.now > 0 { skipUnlockOnce = true } else { heldHere = true }
                } else
                if isInsulinGiven, holdBolus, canHoldBolus {
                    do {
                        guard try await unlockmanager.unlock() else { return hideModal() }
                    } catch {
                        await MainActor.run {
                            self.showDeterminationFailureAlert = true
                            self.determinationFailureMessage = parseAuthenticationError(from: error)
                        }
                        return
                    }
                    let units = Double(truncating: min(amount, maxBolus) as NSNumber)
                    let mealName = atePreset?.name ?? (ateNewName.isEmpty ? (ateSize ?? "meal") : ateNewName)
                    let slowMeal = (atePreset?.speedTag ?? ateSpeed) == "slow"
                    for event in HeldBolusStore.shared.hold(
                        units: units, startBG: Double(truncating: currentBG as NSNumber), meal: mealName,
                        staged: holdStaged, slow: slowMeal,
                        why: holdWhy.isEmpty ? (atePreset?.hold == true ? "the meal's strategy holds" : "switched on by hand") : holdWhy
                    ) {
                        algorithmTelemetryManager.logEvent(event)
                    }
                    heldHere = true
                } else if isInsulinGiven, isCarbsPresent, canHoldBolus, !holdWhy.isEmpty {
                    // A reason to hold applied and it was not held: an "off" day of the comparison,
                    // or he switched it off. Kept for the record, so both kinds of day can be compared.
                    let mealName = atePreset?.name ?? (ateNewName.isEmpty ? (ateSize ?? "meal") : ateNewName)
                    algorithmTelemetryManager.logEvent(HeldBolusStore.shared.notHeld(
                        units: Double(truncating: min(amount, maxBolus) as NSNumber),
                        startBG: Double(truncating: currentBG as NSNumber), meal: mealName, why: holdWhy,
                        because: holdOffDay ? "even date (comparison)" : "switched off for this meal"
                    ))
                }

                if isCarbsPresent || isFatPresent || isProteinPresent {
                    let saved = await saveMeal()
                    // The carbs were not stored (declined as a duplicate, or an error): the plan made a
                    // moment ago has nothing behind it, so it is ended and nothing of it is given or entered.
                    if !saved, isCarbsPresent, let made = planMadeId {
                        PlanStore.shared.mutate { PlanEngine.cancel(&$0, plan: made, at: Date()) }
                        planMadeId = nil
                        hideModal()
                        return
                    }
                }
                planMadeId = nil

                // Determine meal source and mark detected meal if applicable
                var detectedMeal: DetectedMeal?
                if let mealID = selectedMealID,
                   let meal = detectedMeals.first(where: { $0.id == mealID })
                {
                    cronometerMealDetector.markAsDosed(mealID)
                    detectedMeal = meal
                    await MainActor.run { selectedMealID = nil }
                }

                // Save a snapshot for ALL dosed meals (detected or manual)
                if isInsulinGiven, isCarbsPresent || isFatPresent || isProteinPresent {
                    exportMealDecision(
                        detectedMeal: detectedMeal,
                        insulinDelivered: Double(truncating: amount as NSDecimalNumber)
                    )
                }

                if heldHere {
                    // Approved above and waiting: nothing is given now.
                    hideModal()
                    return
                } else if amount > 0 {
                    await handleInsulin(isExternal: externalInsulin)
                } else {
                    hideModal()
                    return
                }

                // If glucose data is stale end the custom loading animation by hiding the modal
                // Get date on Main thread
                let date = await MainActor.run {
                    glucoseFromPersistence.first?.date
                }

                guard glucoseStorage.isGlucoseDataFresh(date) else {
                    await MainActor.run {
                        isAwaitingDeterminationResult = false
                        showDeterminationFailureAlert = true
                        determinationFailureMessage = "Glucose data is stale"
                    }
                    return hideModal()
                }
            }
        }

        // MARK: - Insulin

        private func handleInsulin(isExternal: Bool) async {
            debug(.bolusState, "handleInsulin fired")

            if !isExternal {
                await addPumpInsulin()
            } else {
                await addExternalInsulin()
            }
        }

        /// Returns a user-facing localized error message for a given authentication error.
        ///
        /// This function inspects the provided `Error` to determine whether it is an `LAError`,
        /// and maps its error code to a human-readable, localized string describing the reason
        /// for the failure. If the error is not an `LAError`, a generic fallback message is returned.
        ///
        /// - Parameter error: The `Error` returned from an authentication attempt (e.g., via `LAContext.evaluatePolicy`).
        /// - Returns: A localized `String` describing the cause of the authentication failure.
        private func parseAuthenticationError(from error: Error) -> String {
            guard let laError = error as? LAError else {
                return String(
                    localized: "An unknown authentication error occurred. Please try again."
                )
            }

            switch laError.code {
            case .authenticationFailed:
                return String(
                    localized: "Authentication failed. Please try again."
                )

            case .userCancel:
                return String(
                    localized: "Authentication was canceled by you."
                )

            case .userFallback:
                return String(
                    localized: "You tapped the fallback option, but no fallback method is configured."
                )

            case .systemCancel:
                return String(
                    localized: "Authentication was canceled by the system. Try again."
                )

            case .appCancel:
                return String(
                    localized: "Authentication was canceled by the app."
                )

            case .invalidContext:
                return String(
                    localized: "Authentication context is invalid. Please try again."
                )

            case .notInteractive:
                return String(
                    localized: "Authentication UI cannot be displayed. Try restarting the app."
                )

            case .passcodeNotSet:
                return String(
                    localized: "Authentication requires a device passcode. Please set one in iOS Settings > Face ID & Passcode."
                )

            case .biometryNotAvailable:
                return String(
                    localized: "Biometric authentication is not available on this device."
                )

            case .biometryNotEnrolled:
                return String(
                    localized: "No biometric identities are enrolled. Please set up Face ID or Touch ID."
                )

            case .biometryLockout,
                 .touchIDLockout:
                return String(
                    localized: "Biometric authentication is locked due to multiple failed attempts. Please unlock your device using your passcode."
                )

            case .biometryDisconnected,
                 .biometryNotPaired:
                return String(
                    localized: "Biometric accessory is missing or not connected. Please reconnect it and try again."
                )

            default:
                return String(
                    localized: "An unknown biometric authentication error occurred. Please try again."
                )
            }
        }

        func addPumpInsulin() async {
            guard amount > 0 else {
                showModal(for: nil)
                return
            }

            let maxAmount = Double(min(amount, maxBolus))

            do {
                // Already approved a moment ago when part of this bolus was put on hold (low guard, rule 2).
                let approved = skipUnlockOnce
                skipUnlockOnce = false
                let authenticated = approved ? true : try await unlockmanager.unlock()
                if authenticated {
                    // show loading animation
                    await MainActor.run {
                        self.isAwaitingDeterminationResult = true
                    }
                    await apsManager.enactBolus(amount: maxAmount, isSMB: false, callback: nil)
                }
            } catch {
                debug(.bolusState, "Authentication error for pump bolus: \(error)")

                await MainActor.run {
                    self.isAwaitingDeterminationResult = false
                    self.showDeterminationFailureAlert = true
                    self.determinationFailureMessage = parseAuthenticationError(from: error)
                }
            }
        }

        // MARK: - EXTERNAL INSULIN

        func addExternalInsulin() async {
            guard amount > 0 else {
                showModal(for: nil)
                return
            }

            await MainActor.run {
                self.amount = min(self.amount, self.maxBolus * 3)
            }

            do {
                let authenticated = try await unlockmanager.unlock()
                if authenticated {
                    // show loading animation
                    await MainActor.run {
                        self.isAwaitingDeterminationResult = true
                    }
                    // store external dose to pump history
                    await pumpHistoryStorage.storeExternalInsulinEvent(amount: amount, timestamp: date)
                    // perform determine basal sync
                    try await apsManager.determineBasalSync()
                }
            } catch {
                debug(.bolusState, "authentication error for external insulin: \(error)")
                await MainActor.run {
                    self.isAwaitingDeterminationResult = false
                    self.showDeterminationFailureAlert = true
                    self.determinationFailureMessage = parseAuthenticationError(from: error)
                }
            }
        }

        // MARK: - Carbs

        /// True when the carbs were stored.
        @discardableResult func saveMeal() async -> Bool {
            do {
                guard carbs > 0 || fat > 0 || protein > 0 else { return false }

                // Duplicate guard — when the user taps Save then Bolus, the
                // bolus path also calls saveMeal() (line ~534 above). Same
                // when they enter a meal from both the Saved Meals "Start"
                // button AND the Treatments picker. Result: same carbs
                // stored twice within seconds, doubling effective COB.
                // Surface a confirmation dialog when this pattern is
                // detected so the user can choose intentionally.
                if let dup = await findDuplicateRecentCarbEntry(
                    carbs: carbs, fat: fat, protein: protein, within: 5 * 60
                ) {
                    let proceed = await confirmDuplicateSave(existing: dup)
                    if !proceed {
                        debug(.default, "[saveMeal] Duplicate carb entry cancelled by user")
                        return false
                    }
                }

                await MainActor.run {
                    self.carbs = min(self.carbs, self.maxCarbs)
                    self.fat = min(self.fat, self.maxFat)
                    self.protein = min(self.protein, self.maxProtein)
                    self.id_ = UUID().uuidString
                }

                let carbsToStore = [CarbsEntry(
                    id: id_,
                    createdAt: now,
                    actualDate: date,
                    carbs: carbsCountedNow,
                    fat: fat,
                    protein: protein,
                    note: note,
                    enteredBy: CarbsEntry.local,
                    isFPU: false,
                    fpuID: fat > 0 || protein > 0 ? UUID().uuidString : nil
                )]
                try await carbsStorage.storeCarbs(carbsToStore, areFetchedFromRemote: false)

                // If the user picked a saved meal in the picker, activate
                // eating-mode for that meal AFTER the carbs are stored so the
                // window's first loop pass sees the COB. Pass the user's
                // ACTUAL entered macros so the SavedMealInstance row reflects
                // what was really eaten this time, not the meal's defaults.
                if let savedMealId = pendingSavedMealId, #available(iOS 16.0, *) {
                    let req = AnnounceMealIntentRequest()
                    _ = try? await req.announce(
                        estimatedCarbs: carbs,
                        savedMealId: savedMealId,
                        actualFat: fat > 0 ? fat : nil,
                        actualProtein: protein > 0 ? protein : nil
                    )
                    await MainActor.run { self.pendingSavedMealId = nil }
                }

                // only perform determine basal sync if the user doesn't use the pump bolus, otherwise the enact bolus func in the APSManger does a sync
                if amount <= 0 {
                    await MainActor.run {
                        self.isAwaitingDeterminationResult = true
                    }
                    try await apsManager.determineBasalSync()
                }
                return true
            } catch {
                debug(.default, "\(DebuggingIdentifiers.failed) Failed to save carbs: \(error)")
                return false
            }
        }

        // MARK: - Presets

        func selectDetectedMeal(_ meal: DetectedMeal) {
            carbs = Decimal(meal.carbs)
            fat = Decimal(meal.fat)
            protein = Decimal(meal.protein)
            date = meal.detectedAt
            dateTouched = true
            selectedMealID = meal.id
        }

        /// Looks for a recent local carb entry whose macros match the values
        /// the user is about to save. Used to detect the Save-then-Bolus
        /// double-tap pattern (and the "Start from Saved Meals + Treatments"
        /// double-entry pattern) before they silently double the COB.
        func findDuplicateRecentCarbEntry(
            carbs: Decimal,
            fat: Decimal,
            protein: Decimal,
            within seconds: TimeInterval
        ) async -> CarbEntryStored? {
            // Use a fresh task context, not viewContext. The carb entry we
            // want to detect was likely just written by another code path
            // (e.g. AnnounceMealIntentRequest.startMealAndLogCarbs via the
            // SavedMeals Start button) using the storage's private context.
            // viewContext doesn't always pick up those changes synchronously,
            // so a viewContext query can miss recently-saved rows — exactly
            // what we saw on dinner 2026-06-27 (two 65g entries 39s apart,
            // no alert). A task context always reads fresh from the
            // persistent store coordinator.
            let ctx = CoreDataStack.shared.newTaskContext()
            let cutoff = Date().addingTimeInterval(-seconds)
            return await ctx.perform {
                let req = CarbEntryStored.fetchRequest()
                req.predicate = NSPredicate(
                    format: "date >= %@ AND isFPU == NO AND carbs == %f AND fat == %f AND protein == %f",
                    cutoff as NSDate,
                    NSDecimalNumber(decimal: carbs).doubleValue,
                    NSDecimalNumber(decimal: fat).doubleValue,
                    NSDecimalNumber(decimal: protein).doubleValue
                )
                req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
                req.fetchLimit = 1
                return (try? ctx.fetch(req))?.first
            }
        }

        /// Shows the duplicate-carb confirmation alert and suspends until the
        /// user decides. Returns true when the user wants to add the
        /// duplicate anyway, false when they want to cancel the new save.
        func confirmDuplicateSave(existing: CarbEntryStored) async -> Bool {
            let existingCarbs = Decimal(existing.carbs)
            let existingFat = Decimal(existing.fat)
            let existingProtein = Decimal(existing.protein)
            let secondsAgo = Int(Date().timeIntervalSince(existing.date ?? Date()))
            return await withCheckedContinuation { cont in
                Task { @MainActor in
                    self.duplicateCarbAlert = DuplicateCarbAlert(
                        existingCarbs: existingCarbs,
                        existingFat: existingFat,
                        existingProtein: existingProtein,
                        secondsAgo: secondsAgo,
                        proceed: cont
                    )
                }
            }
        }

        /// Picker handoff from the new Saved Meals sheet. Pre-fills macros from
        /// the meal's defaults (only when defined) and remembers the meal id so
        /// saveMeal() can seed the eating-mode window for this meal at submit.
        func selectSavedMeal(_ meal: SavedMeal) {
            if let c = meal.defaultCarbs { carbs = c as Decimal }
            if let f = meal.defaultFat { fat = f as Decimal }
            if let p = meal.defaultProtein { protein = p as Decimal }
            pendingSavedMealId = meal.id
        }

        private func exportMealDecision(detectedMeal: DetectedMeal?, insulinDelivered: Double) {
            let latestDirection = glucoseFromPersistence.first?.direction
            let mealSource: MealEntrySource = detectedMeal != nil ? .smartSense : .manual

            let selectedMealEntries: [MealDecisionExport.MealExportEntry]
            if let meal = detectedMeal {
                selectedMealEntries = [
                    MealDecisionExport.MealExportEntry(
                        label: meal.label,
                        carbs: meal.carbs,
                        fat: meal.fat,
                        protein: meal.protein,
                        source: meal.source,
                        detectedAt: meal.detectedAt
                    )
                ]
            } else {
                selectedMealEntries = []
            }

            let snapshot = MealDecisionSnapshot(
                id: UUID(),
                doseTimestamp: Date(),
                mealSource: mealSource,
                selectedMeals: selectedMealEntries,
                totalCarbs: Double(truncating: carbs as NSDecimalNumber),
                totalFat: Double(truncating: fat as NSDecimalNumber),
                totalProtein: Double(truncating: protein as NSDecimalNumber),
                currentBG: Double(truncating: currentBG as NSDecimalNumber),
                deltaBG: Double(truncating: deltaBG as NSDecimalNumber),
                bgDirection: latestDirection,
                iob: Double(truncating: iob as NSDecimalNumber),
                cob: Int(cob),
                eventualBG: Double(truncating: evBG as NSDecimalNumber),
                minPredBG: Double(truncating: minPredBG as NSDecimalNumber),
                sensitivityRatio: smartSenseResult?.finalRatio ?? 1.0,
                isf: Double(truncating: isf as NSDecimalNumber),
                carbRatio: Double(truncating: carbRatio as NSDecimalNumber),
                target: Double(truncating: target as NSDecimalNumber),
                basalRate: Double(truncating: basal as NSDecimalNumber),
                maxBolus: Double(truncating: maxBolus as NSDecimalNumber),
                maxIOB: Double(truncating: maxIOB as NSDecimalNumber),
                targetDifference: Double(truncating: targetDifference as NSDecimalNumber),
                targetDifferenceInsulin: Double(truncating: targetDifferenceInsulin as NSDecimalNumber),
                carbInsulin: Double(truncating: wholeCobInsulin as NSDecimalNumber),
                iobReduction: Double(truncating: iobInsulinReduction as NSDecimalNumber),
                trendInsulin: Double(truncating: fifteenMinInsulin as NSDecimalNumber),
                wholeCalc: Double(truncating: wholeCalc as NSDecimalNumber),
                factoredInsulin: Double(truncating: factoredInsulin as NSDecimalNumber),
                recommended: Double(truncating: insulinCalculated as NSDecimalNumber),
                fattyMealEnabled: useFattyMealCorrectionFactor,
                superBolusEnabled: useSuperBolus,
                toughMealEnabled: useToughMeal,
                toughMealAutoDetected: toughMealAutoSuggested,
                toughMealGateReason: Treatments.StateModel.toughMealGateReason(currentBG: currentBG, iob: iob),
                fatPlusProteinGrams: Double(truncating: (fat + protein) as NSDecimalNumber),
                fraction: Double(truncating: fraction as NSDecimalNumber),
                userConfirmedDose: insulinDelivered,
                isExternalInsulin: externalInsulin,
                note: note.isEmpty ? nil : note,
                smartSenseResult: smartSenseResult,
                smartSenseOverride: smartSenseOverride,
                signalSmoothedBG: signalPipeline.latestOutput?.smoothedBG,
                signalVelocity: signalPipeline.latestOutput?.velocity,
                signalAcceleration: signalPipeline.latestOutput?.acceleration,
                signalJerk: signalPipeline.latestOutput?.jerk,
                signalResidual: signalPipeline.latestOutput?.residual,
                signalMealDetection: signalPipeline.latestOutput?.mealDetectionConfidence.rawValue,
                bayesianCOBAtDose: nil,
                fatProteinTailCOBAtDose: nil,
                absorptionPhaseAtDose: nil,
                effectiveCarbsAtDose: nil,
                dailyISFModifierAtDose: nil,
                dailyCRModifierAtDose: nil,
                stateVectorExplanation: nil,
                exerciseISFModifierAtDose: nil,
                exerciseCRModifierAtDose: nil,
                exerciseWindowActiveAtDose: nil,
                glycogenStateAtDose: nil,
                learnedCarbSpeedAtDose: nil,
                learnedProteinSensAtDose: nil,
                learnedFatDelayAtDose: nil,
                calibrationPercentAtDose: nil
            )

            MealDecisionExporter.saveSnapshot(snapshot)
        }

        func deletePreset() {
            if selection != nil {
                viewContext.delete(selection!)

                do {
                    guard viewContext.hasChanges else { return }
                    try viewContext.save()
                } catch {
                    print(error.localizedDescription)
                }
                carbs = 0
                fat = 0
                protein = 0
            }
            selection = nil
        }

        func removePresetFromNewMeal() {
            let a = summation.firstIndex(where: { $0 == selection?.dish! })
            if a != nil, summation[a ?? 0] != "" {
                summation.remove(at: a!)
            }
        }

        func addPresetToNewMeal() {
            if let selection = selection, let dish = selection.dish {
                summation.append(dish)
            }
        }

        func addNewPresetToWaitersNotepad(_ dish: String) {
            summation.append(dish)
        }

        func addToSummation() {
            summation.append(selection?.dish ?? "")
        }

        /// Compute tough-meal gate reason from live BG/IOB. Used at snapshot-write time so each
        /// MealDecisionLog row reflects current conditions instead of a stale value persisted by
        /// the most recent tough-meal activation.
        static func toughMealGateReason(currentBG: Decimal, iob: Decimal) -> String {
            var reason = ""
            if currentBG > 180 {
                reason = "high_starting_bg_\(currentBG)"
            }
            if iob > 1.5 {
                reason += reason.isEmpty ? "" : ","
                reason += "high_iob_\(iob)"
            }
            return reason
        }
    }
}

extension Treatments.StateModel: DeterminationObserver, BolusFailureObserver {
    func determinationDidUpdate(_: Determination) {
        guard isActive else {
            debug(.bolusState, "skipping determinationDidUpdate; view not active")
            return
        }

        DispatchQueue.main.async {
            debug(.bolusState, "determinationDidUpdate fired")
            self.isAwaitingDeterminationResult = false
            if self.addButtonPressed {
                self.hideModal()
            }
        }
    }

    func bolusDidFail() {
        DispatchQueue.main.async {
            debug(.bolusState, "bolusDidFail fired")
            self.isAwaitingDeterminationResult = false
            if self.addButtonPressed {
                self.hideModal()
            }
        }
    }
}

extension Treatments.StateModel {
    private func registerHandlers() {
        coreDataPublisher?.filteredByEntityName("OrefDetermination").sink { [weak self] _ in
            guard let self = self else { return }
            Task {
                await self.setupDeterminationsArray()
                let forecastData = await self.mapForecastsForChart()
                await self.updateForecasts(with: forecastData)
            }
        }.store(in: &subscriptions)

        // Due to the Batch insert this only is used for observing Deletion of Glucose entries
        coreDataPublisher?.filteredByEntityName("GlucoseStored").sink { [weak self] _ in
            guard let self = self else { return }
            self.setupGlucoseArray()
        }.store(in: &subscriptions)

        // Refresh `lastPumpBolus` whenever a new pump event lands (mirrors HomeStateModel)
        coreDataPublisher?.filteredByEntityName("PumpEventStored").sink { [weak self] _ in
            self?.setupLastBolus()
        }.store(in: &subscriptions)
    }

    private func registerSubscribers() {
        glucoseStorage.updatePublisher
            .receive(on: DispatchQueue.global(qos: .background))
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.setupGlucoseArray()
            }
            .store(in: &subscriptions)
    }
}

// MARK: - Setup Glucose and Determinations

extension Treatments.StateModel {
    // Glucose
    private func setupGlucoseArray() {
        Task {
            do {
                let ids = try await self.fetchGlucose()
                let glucoseObjects: [GlucoseStored] = try await CoreDataStack.shared
                    .getNSManagedObject(with: ids, context: viewContext)
                await updateGlucoseArray(with: glucoseObjects)
            } catch {
                debug(
                    .default,
                    "\(DebuggingIdentifiers.failed) Error setting up glucose array: \(error)"
                )
            }
        }
    }

    private func fetchGlucose() async throws -> [NSManagedObjectID] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: glucoseFetchContext,
            predicate: NSPredicate.glucose,
            key: "date",
            ascending: false
        )

        return try await glucoseFetchContext.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedResults.map(\.objectID)
        }
    }

    @MainActor private func updateGlucoseArray(with objects: [GlucoseStored]) {
        // Store all objects for the forecast graph
        glucoseFromPersistence = objects

        // Always use the most recent reading for current glucose
        let lastGlucose = objects.first?.glucose ?? 0

        // Filter for readings less than 20 minutes old
        let twentyMinutesAgo = Date().addingTimeInterval(-20 * 60)
        let recentObjects = objects.filter {
            guard let date = $0.date else { return false }
            return date > twentyMinutesAgo
        }

        // Calculate delta using newest and oldest readings within 20-minute window
        let delta: Decimal
        if let newestInWindow = recentObjects.first?.glucose, let oldestInWindow = recentObjects.last?.glucose {
            // Newest is at index 0, oldest is at the last index
            delta = Decimal(newestInWindow) - Decimal(oldestInWindow)
        } else {
            // Not enough data points in the window
            delta = 0
        }

        currentBG = Decimal(lastGlucose)
        deltaBG = delta
    }

    // Determinations
    private func setupDeterminationsArray() async {
        do {
            let fetchedObjectIDs = try await determinationStorage.fetchLastDeterminationObjectID(
                predicate: NSPredicate.predicateFor30MinAgoForDetermination
            )

            await MainActor.run {
                determinationObjectIDs = fetchedObjectIDs
            }

            let determinationObjects: [OrefDetermination] = try await CoreDataStack.shared
                .getNSManagedObject(with: determinationObjectIDs, context: viewContext)

            updateDeterminationsArray(with: determinationObjects)
        } catch let error as CoreDataError {
            debug(.default, "Core Data error: \(error)")
        } catch {
            debug(.default, "Unexpected error: \(error)")
        }
    }

    private func mapForecastsForChart() async -> Determination? {
        do {
            let determinationObjects: [OrefDetermination] = try await CoreDataStack.shared
                .getNSManagedObject(with: determinationObjectIDs, context: determinationFetchContext)

            let determination = await determinationFetchContext.perform {
                let determinationObject = determinationObjects.first

                let forecastsSet = determinationObject?.forecasts ?? []
                let predictions = Predictions(
                    iob: forecastsSet.extractValues(for: "iob"),
                    zt: forecastsSet.extractValues(for: "zt"),
                    cob: forecastsSet.extractValues(for: "cob"),
                    uam: forecastsSet.extractValues(for: "uam")
                )

                return Determination(
                    id: UUID(),
                    reason: "",
                    units: 0,
                    insulinReq: 0,
                    sensitivityRatio: 0,
                    rate: 0,
                    duration: 0,
                    iob: 0,
                    cob: 0,
                    predictions: predictions.isEmpty ? nil : predictions,
                    carbsReq: 0,
                    temp: nil,
                    reservoir: 0,
                    insulinForManualBolus: 0,
                    manualBolusErrorString: 0,
                    carbRatio: 0,
                    received: false
                )
            }

            guard !determinationObjects.isEmpty else {
                return nil
            }

            return determination
        } catch {
            debug(
                .default,
                "\(DebuggingIdentifiers.failed) Error mapping forecasts for chart: \(error)"
            )
            return nil
        }
    }

    private func updateDeterminationsArray(with objects: [OrefDetermination]) {
        Task { @MainActor in
            guard let mostRecentDetermination = objects.first else { return }
            determination = objects

            // setup vars for bolus calculation
            insulinRequired = (mostRecentDetermination.insulinReq ?? 0) as Decimal
            evBG = (mostRecentDetermination.eventualBG ?? 0) as Decimal
            minPredBG = (mostRecentDetermination.minPredBGFromReason ?? Treatments.StateModel.minPredBGNotKnown) as Decimal
            lastLoopDate = apsManager.lastLoopDate as Date?
            insulin = (mostRecentDetermination.insulinForManualBolus ?? 0) as Decimal
            target = (mostRecentDetermination.currentTarget ?? currentBGTarget as NSDecimalNumber) as Decimal
            isf = (mostRecentDetermination.insulinSensitivity ?? currentISF as NSDecimalNumber) as Decimal
            cob = mostRecentDetermination.cob as Int16
            iob = (mostRecentDetermination.iob ?? 0) as Decimal
            basal = (mostRecentDetermination.tempBasal ?? 0) as Decimal
            carbRatio = (mostRecentDetermination.carbRatio ?? currentCarbRatio as NSDecimalNumber) as Decimal
            insulinCalculated = await calculateInsulin()
            planForecastHold()
        }
    }
}

extension Treatments.StateModel {
    @MainActor func updateForecasts(with forecastData: Determination? = nil) async {
        guard isActive else {
            return
                debug(.bolusState, "updateForecasts not fired")
        }

        debug(.bolusState, "updateForecasts fired")
        if let forecastData = forecastData {
            simulatedDetermination = forecastData
            debugPrint("\(DebuggingIdentifiers.failed) minPredBG: \(minPredBG)")
        } else {
            simulatedDetermination = await Task { [self] in
                debug(.bolusState, "calling simulateDetermineBasal to get forecast data")
                return await apsManager.simulateDetermineBasal(
                    simulatedCarbsAmount: carbsCountedNow,
                    simulatedBolusAmount: amount,
                    simulatedCarbsDate: date
                )
            }.value

            // The safety numbers come from a run WITHOUT the bolus being proposed, which is what
            // stock Trio effectively does (there the box is still 0 when the recommendation is
            // computed). Feeding the proposed dose into its own "under 54" check makes the check
            // self-fulfilling: the dose is refused for being a dose. Run this AFTER the chart's run
            // and never beside it, because determineBasal writes shared state.
            let safetyDetermination: Determination?
            if amount > 0 {
                safetyDetermination = await Task { [self] in
                    await apsManager.simulateDetermineBasal(
                        simulatedCarbsAmount: carbsCountedNow,
                        simulatedBolusAmount: 0,
                        simulatedCarbsDate: date
                    )
                }.value
            } else {
                safetyDetermination = simulatedDetermination
            }
            if let safe = safetyDetermination {
                evBG = Decimal(safe.eventualBG ?? 0)
                minPredBG = safe.minPredBGFromReason ?? Treatments.StateModel.minPredBGNotKnown
                debugPrint("\(DebuggingIdentifiers.inProgress) minPredBG (no bolus): \(minPredBG)")
            }
        }

        predictionsForChart = simulatedDetermination?.predictions

        let nonEmptyArrays = [
            predictionsForChart?.iob,
            predictionsForChart?.zt,
            predictionsForChart?.cob,
            predictionsForChart?.uam
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }

        guard !nonEmptyArrays.isEmpty else {
            minForecast = []
            maxForecast = []
            return
        }

        minCount = max(12, nonEmptyArrays.map(\.count).min() ?? 0)
        guard minCount > 0 else { return }

        async let minForecastResult = Task {
            await (0 ..< self.minCount).map { index in
                nonEmptyArrays.compactMap { $0.indices.contains(index) ? $0[index] : nil }.min() ?? 0
            }
        }.value

        async let maxForecastResult = Task {
            await (0 ..< self.minCount).map { index in
                nonEmptyArrays.compactMap { $0.indices.contains(index) ? $0[index] : nil }.max() ?? 0
            }
        }.value

        minForecast = await minForecastResult
        maxForecast = await maxForecastResult
    }
}

private extension Set where Element == Forecast {
    func extractValues(for type: String) -> [Int]? {
        let values = first { $0.type == type }?
            .forecastValues?
            .sorted { $0.index < $1.index }
            .compactMap { Int($0.value) }
        return values?.isEmpty ?? true ? nil : values
    }
}

private extension Predictions {
    var isEmpty: Bool {
        iob == nil && zt == nil && cob == nil && uam == nil
    }
}

// MARK: - Last Pump Bolus

extension Treatments.StateModel {
    /// Mirrors `HomeStateModel.setupLastBolus` so the in-progress visualizer can show the
    /// running pump-bolus's amount as the denominator (not the user's pending entry).
    /// Filters out external boluses via `NSPredicate.lastPumpBolus`.
    func setupLastBolus() {
        Task {
            do {
                guard let id = try await fetchLastBolus() else { return }
                await updateLastBolus(with: id)
            } catch {
                debug(.default, "\(DebuggingIdentifiers.failed) Error setting up last bolus: \(error)")
            }
        }
    }

    private func fetchLastBolus() async throws -> NSManagedObjectID? {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: pumpHistoryFetchContext,
            predicate: NSPredicate.lastPumpBolus,
            key: "timestamp",
            ascending: false,
            fetchLimit: 1
        )

        return try await pumpHistoryFetchContext.perform {
            guard let fetched = results as? [PumpEventStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return fetched.map(\.objectID).first
        }
    }

    @MainActor private func updateLastBolus(with id: NSManagedObjectID) {
        do {
            lastPumpBolus = try viewContext.existingObject(with: id) as? PumpEventStored
        } catch {
            debug(.default, "\(DebuggingIdentifiers.failed) updateLastBolus: \(error)")
        }
    }
}
