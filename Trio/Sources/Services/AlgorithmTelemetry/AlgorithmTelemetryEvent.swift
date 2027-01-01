import CoreData
import Foundation

/// All telemetry payloads are sum-typed under `AlgorithmTelemetryEvent` so a single JSONL stream
/// can carry multiple event kinds. Each row in `events.jsonl` is one of these.
///
/// Per-loop-pass observations are written to a separate file (`loop.jsonl`) and use
/// `AlgorithmTelemetryLoopSample` so the row shape is consistent and easy to fold into pandas
/// /jq for analysis.
///
/// All timestamps are ISO-8601 with fractional seconds, in UTC.

enum AlgorithmTelemetryEventKind: String, Codable {
    case mealWindowActivated
    case mealWindowCancelled
    case mealWindowExpired
    case mealWindowCarbsConfirmed
    case insulinReqFloorActivated
    case smbDelivered     // any SMB the loop enacts; useful even outside meal windows
    case userBolus        // manual bolus initiated through the Trio bolus screen
    case externalBolus    // user-recorded "external" insulin administered outside Trio
    case carbEntry        // every local carb/fat/protein entry, regardless of meal window
    case carbEntryRemoved // a carb entry deleted or moved in History; stamped with the entry's own time
    case overrideStarted  // user enabled an override profile (percentage / target shift)
    case overrideCancelled
    case tempTargetStarted
    case tempTargetCancelled
    case mealWindowTuningChanged // any of the 9 PLAN.md tuning settings flipped
    case mealWindowClassifierUpgraded // 3-phase classifier upgraded current window (e.g. medium → complex)
    case mealWindowClassifierPhase // phase confirmation (phase1, phase2 — informational, not a classification change)
    case podChanged // pump rewind+prime — pod swap on Omnipod, cartridge change on traditional pumps
    case overrideStartedDuringMealWindow // override started AFTER a meal window opened — separate from overrideStarted so the warning path can be analyzed
    case mealWindowAutoExtended // classifier upgraded to Complex; window duration was bumped to keep aggression alive for the late-rise phase
    case liveCarbsEstimateTriggered // mid-meal BG trajectory implies entered carbs were too low; suggestion shown
    case liveCarbsEstimateAccepted // user accepted the suggestion and added carbs
    case liveCarbsEstimateDismissed // user dismissed the suggestion
    case liveCarbsEstimateSuppressed // 3-loop threshold met BUT a guard suppressed firing (e.g. fat-protein early-window guard)
    case mealCarbsVerified // user attested ground-truth carbs for a closed instance — drives inverse calibrator
    case mealCarbsVerifiedCleared // user cleared a previously verified amount
    case mealWindowClosedByExitRule // behavior-based exit detector fired (peakDropConfirmed / loopIdleAtBaseline / maxDurationCap)
    case mealWindowAutoPhantomCOBInjected // real-time phantom-COB injector added grams this loop
    case mealWindowAutoPhantomCOBToggled // user enabled or disabled the injector (paired with the ALL-CAPS confirmation)
    case rescueCarbsLogged // user logged rescue carbs via Treatments → Rescue; carbs are excluded from oref's meal.json
    case watchAteLabel // "Ate" tapped on the Trio Log watch app: size + speed label only, no carbs entered, nothing dosed
    case watchNotEatLabel // "Didn't eat" tapped on the Trio Log watch app: label only
    case glucoseAlertSent // a high or low glucose alert was posted; payload has type, reason and glucose
    case glucoseAlertSnoozed // alerts were snoozed (type "high" or "general"); payload has minutes and until
    case healthLog // a health log entry from the watch or a reminder ("Alcohol", "Took Atorvastatin"); a record only, nothing dosed
    case settingsChanged // a dosing-relevant setting changed; payload lists each as "name: old -> new"
    case pumpTempBasal // a temp basal as the pump reports it: at start (rate, minutes, finished false) and at its end (also deliveredUnits, finished true)
    case pumpSuspended // insulin delivery suspended
    case pumpResumed // insulin delivery resumed
    case watchOverrideRequest // an override was started or cancelled from the Trio Log watch app; payload has action and name
    case mealPlanShadow // record only: what an Ate label would have counted as carbs, now and later; nothing entered, nothing dosed
    case mealPortionShadow // a later portion of a slow meal released, held or dropped; payload `live` says whether carbs were really entered
    case mealPlanConfirmed // an Ate label was confirmed from the watch: carbs entered, and a bolus if `bolus` is true
    case mealPlanCancelled // pending later portions were cancelled by hand
    case plan // unified meal plan (2026-12-13): payload `action` is logged, bolusReleased, bolusFailed, carbsEntered, notice, pauseStart, pauseEnd, ended, giveNow, cancelled
    case heldBolus // a meal bolus held until glucose rises: payload `action` is held, waiting, released, dropped or cancelled
    case watchAteLabelRemoved // an Ate label was replaced before anything was entered for it ("Change the meal"); payload planId
    case watchAteLabelMoved // a meal label given a new time in History
    case watchBolusCheck // "Bolus check" from the watch: what was recommended (or why not), and whether it was given
    case lowGuard // a low guard acted or would have (2026-12-10); payload rule (staleCarbs, falling, writeOff), live (false: recorded only), and the numbers it used
    case rescueHold // the rescue hold changed state; payload state (holding, meal, high, none), live (false: recorded only)
    case overrideAutoEnded // an override with no end time was ended at night by the rule in Alerts > Overrides
    case foodChanged // a saved meal or one of its dosing strategies was added, changed, made the default or deleted; payload action, meal, strategy, changes, and `list` (every saved meal as JSON)
}

struct AlgorithmTelemetryEvent: Codable {
    let kind: AlgorithmTelemetryEventKind
    let timestamp: Date
    /// Stable UUID per meal-window so all events for one window can be joined together.
    let windowId: String?
    /// Free-form payload — fields vary by event kind.
    let payload: [String: AlgorithmTelemetryJSONValue]
}

/// Per-loop-pass observation. One row per `determineBasal` cycle. Currently we only
/// write these while a meal-window is active (to keep volume manageable); a future
/// upgrade could log continuously.
struct AlgorithmTelemetryLoopSample: Codable {
    let timestamp: Date
    let windowId: String?
    let minutesSinceWindowOpen: Double?

    // BG signal
    let bg: Double?
    let smoothedBG: Double?
    let velocity: Double?
    let acceleration: Double?
    let jerk: Double?
    let delta5m: Double?
    let shortAvgDelta: Double?
    let longAvgDelta: Double?
    let mealDetection: String?

    // Loop math
    let iob: Double?
    let cob: Double?
    let bayesianCOB: Double?
    let eventualBG: Double?
    let minPredBG: Double?
    let insulinReq: Double?
    let smbDelivered: Double?
    let tempBasalRate: Double?
    let sensitivityRatio: Double?

    // Meal-window state
    let mealWindowActive: Bool
    let mealWindowMinutesRemaining: Double?
    let mealWindowCarbsConfirmed: Bool
    let mealWindowEstimatedCarbs: Double?
    let floorActivated: Bool
    let floorPriorInsulinReq: Double?
    let floorMagnitude: Double?
    let floorVelocityFactor: Double?

    // Eating-mode tuning — what was actually applied this pass (mirrors the
    // JS-side rT.mealWindowApplied). All nil when window inactive. See PLAN.md.
    let effectiveSmbDeliveryRatio: Double?
    let effectiveMaxSMBBasalMinutes: Double?
    let effectiveMaxUAMSMBBasalMinutes: Double?
    let effectiveToughMealCapPercent: Double?
    let floorBehavior: String?
    let forcedUAM: Bool?
    let phantomCOBGrams: Double?
    let relaxedRisingGuard: Bool?
    /// v2 spec — multiplier oref used for COB consumption this loop. 1.0 if
    /// disabled / inactive; <1.0 means COB drain was slowed. Lets analysis
    /// verify the setting actually fired.
    let effectiveCOBDecayMultiplier: Double?
    /// Diagnostic — proves whether the rT.mealWindowApplied object decoded
    /// successfully out of the oref JSON. If false on a meal-window pass,
    /// the JS isn't emitting it (or Swift can't decode it). If true but the
    /// effective* fields above are still nil, the inner fields are absent.
    let mealWindowAppliedDecoded: Bool?
    let mealWindowFloorDecoded: Bool?
    /// Diagnostic — raw `mealWindowApplied` substring from the oref JSON
    /// (independent of Swift decoding). Null when JS didn't emit it.
    let mealWindowAppliedRaw: String?
    let mealWindowFloorRaw: String?
    /// Diagnostic — inline decode result on the raw snippet itself. Tells us
    /// whether decoding the EXACT bytes JS emitted, with the EXACT same
    /// decoder, produces a value when called independently of Determination.
    /// If this is true while mealWindowAppliedDecoded is false, the issue
    /// is in Determination's outer decode, not the inner type.
    let mealWindowAppliedRawDecodes: Bool?
    let mealWindowFloorRawDecodes: Bool?
    let mealWindowAppliedDecodeError: String?
    /// Diagnostic — schema marker so we can prove which build produced this row.
    let buildSchema: Int?

    /// Real-time phantom-COB auto-injector telemetry. v3. Three fields,
    /// populated EVERY loop pass while a meal window is active —
    /// regardless of whether the user has actually enabled the injector.
    /// This is the "shadow mode" data: lets us measure for two weeks
    /// what the injector WOULD have done with the toggle off, then
    /// flip the toggle on with eyes open. All nil outside meal windows.
    ///
    /// - `autoPhantomShadowGramsThisLoop`: what the math would inject
    ///   this loop pass after all gates and caps. 0 when a gate blocked
    ///   firing (rising / classifier / cap) but the math still ran.
    /// - `autoPhantomShadowCumulativeGrams`: running shadow total since
    ///   window open. Compares directly against the true logged carb
    ///   total at window close.
    /// - `autoPhantomGateStatus`: which gate was the binding constraint
    ///   this loop — "wouldFire" / "notRising" / "classifierBelowMedium"
    ///   / "perWindowCap" / "perLoopCap" / "noResidual" / "noContext"
    ///   / "disabled". Lets analysis count how often each gate fires
    ///   and tune thresholds.
    let autoPhantomShadowGramsThisLoop: Double?
    let autoPhantomShadowCumulativeGrams: Double?
    let autoPhantomGateStatus: String?

    /// Live classifier state at this loop pass — string form of MealClassification.
    /// Nil when window inactive or classifier disabled. Set even when no upgrade
    /// has occurred (carries the current value of mealCurrentClassification).
    let classification: String?
    /// Phase confirmations so far this window — useful for retrospective rule tuning.
    let classifierPhase1Confirmed: Bool?
    let classifierPhase2Confirmed: Bool?
    /// Minutes since window activation when the classifier last upgraded (if ever).
    let classifierUpgradedAtMinutes: Double?

    // Context — effective values (already include override math). Pair with
    // the override/temp-target fields below to distinguish "loop math used X
    // because profile is configured this way" from "X because override is active".
    let target: Double?
    let isf: Double?
    let carbRatio: Double?
    let maxIOB: Double?

    // Active override / temp target at this loop pass. Null when none active.
    let overrideActive: Bool
    let overrideName: String?
    let overridePercentage: Double?
    let overrideTargetMgdL: Double?
    let overrideMinutesRemaining: Double?
    let tempTargetActive: Bool
    let tempTargetName: String?
    let tempTargetTargetMgdL: Double?
    let tempTargetMinutesRemaining: Double?

    // Full oref reason string — invaluable for debugging
    let reason: String?

    // The pod's reservoir as it last reported it: units when 50 U or less, otherwise only the
    // "over 50" flag. Filled in by itself when a sample is made; nil for other pumps.
    var podReservoirUnits: Double? = PodAlertInfo.reservoirUnits
    var podReservoirOver50: Bool? = PodAlertInfo.reservoirOver50 ? true : nil

    // Whether Closed Loop was on when this sample was made. With it off nothing is enacted:
    // `smbDelivered` is then nil and what the loop worked out is in `smbSuggested`, and
    // `tempBasalRate` is a suggestion too (2026-12-13: an open-loop night read as dosing).
    var closedLoop: Bool? = nil
    var smbSuggested: Double? = nil
}

/// Per-meal-window outcome rollup. Written at +6h after the window closed so we
/// capture the full post-prandial trajectory.
struct AlgorithmTelemetryWindowSummary: Codable {
    let windowId: String
    let activatedAt: Date
    let closedAt: Date
    let closeReason: String // "expired", "userCancelled", "liveActivityCancelled", "urlCancelled"

    let estimatedCarbsHint: Double?
    let realCarbsLogged: Double?
    let realFatLogged: Double?
    let realProteinLogged: Double?
    let carbsConfirmed: Bool

    let bgAtActivation: Double?
    let iobAtActivation: Double?
    let cobAtActivation: Double?
    let velocityAtActivation: Double?
    let accelerationAtActivation: Double?
    let mealDetectionAtActivation: String?

    // Outcomes computed from BG samples in the [activatedAt, closedAt + 6h] window
    let peakBG: Double?
    let peakBGMinutesAfterActivation: Double?
    let nadirBG: Double?
    let nadirBGMinutesAfterActivation: Double?
    let bgAt2hr: Double?
    let bgAt4hr: Double?
    let bgAt6hr: Double?
    let minutesAbove180: Double?
    let minutesAbove250: Double?
    let minutesBelow70: Double?

    // Insulin delivered between activatedAt and closedAt + 6h
    let totalSMBInsulin: Double?
    let totalScheduledBasalInsulin: Double?
    let totalManualBolusInsulin: Double?
    let floorActivationCount: Int

    // Snapshot of relevant settings at activation time
    let target: Double?
    let isf: Double?
    let carbRatio: Double?
    let maxIOB: Double?
    let smbDeliveryRatio: Double?
    let maxSMBBasalMinutes: Double?
    let maxUAMSMBBasalMinutes: Double?
}

/// Daily snapshot of the algorithm's full configuration. One file per day, replaced
/// on each push so we always see today's current state. The hourly schedules
/// (basal/ISF/CR) make Claude-o-Tune-style analysis possible — without them we can't
/// tell which hour's profile entry was active at a given moment.
struct AlgorithmTelemetrySettingsSnapshot: Codable {
    let timestamp: Date
    let mealWindowDurationMinutes: Double
    let mealWindowExtendedDurationMinutes: Double

    // Flat preference knobs
    let maxIOB: Double?
    let smbDeliveryRatio: Double?
    let maxSMBBasalMinutes: Double?
    let maxUAMSMBBasalMinutes: Double?
    let smbInterval: Double?
    let enableUAM: Bool?
    let enableSMBAlways: Bool?
    let enableSMBWithCOB: Bool?
    let enableSMBAfterCarbs: Bool?
    let enableSMBWithTemptarget: Bool?
    let enableSMBHighBG: Bool?
    let enableSMBHighBGTarget: Double?
    let toughMealEnabled: Bool?

    // Hourly schedules — what the algorithm uses at each hour of day. Required for
    // tuning-suggestion analysis: a basal "too high" claim only makes sense in the
    // context of which basal entry was active during the BG drift period.
    let basalSchedule: [ScheduledRate]?
    let isfSchedule: [ScheduledRate]?
    let carbRatioSchedule: [ScheduledRate]?
    let bgTargetSchedule: [ScheduledTargetRange]?

    // Currently active override / temp target (if any) — these multiplicatively modify
    // basal / ISF and shift target.
    let activeOverrideName: String?
    let activeOverridePercentage: Double?
    let activeOverrideTarget: Double?
    let activeOverrideDuration: Double?
    let activeTempTargetName: String?
    let activeTempTargetTarget: Double?
    let activeTempTargetDuration: Double?

    // Eating-mode tuning configuration (the user's current toggle/slider values).
    // Per-loop "effective" values are in AlgorithmTelemetryLoopSample.
    let mealWindowBoostSMBRatio: Bool
    let mealWindowSMBRatioValue: Double
    let mealWindowRelaxRisingGuard: Bool
    let mealWindowAdditiveFloor: Bool
    let mealWindowForceUAM: Bool
    let mealWindowPhantomCOB: Bool
    let mealWindowPhantomCOBGrams: Double
    let mealWindowSMBMinutesMultiplier: Double
    let mealWindowToughMealCapPercent: Double

    /// IANA time zone identifier of the device that produced this snapshot
    /// (e.g. "America/Chicago"). Row timestamps are UTC ISO-8601; this field
    /// lets analysis pipelines map UTC → local correctly across DST shifts.
    let deviceTimeZone: String?
}

struct ScheduledRate: Codable {
    /// Minutes-from-midnight when this entry begins.
    let startMinutes: Int
    let value: Double
}

struct ScheduledTargetRange: Codable {
    let startMinutes: Int
    let low: Double
    let high: Double
}

/// Type-erased JSON value so payload dictionaries can carry mixed types without
/// hand-writing a Codable adapter at every call site.
enum AlgorithmTelemetryJSONValue: Codable {
    case string(String)
    case double(Double)
    case bool(Bool)
    case int(Int)
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Int.self) { self = .int(v); return }
        if let v = try? c.decode(Double.self) { self = .double(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported value")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        }
    }
}

/// Convenience builders so call sites don't have to spell out the enum.
extension AlgorithmTelemetryJSONValue {
    static func from(_ value: Any?) -> AlgorithmTelemetryJSONValue {
        switch value {
        case nil: return .null
        case let v as Bool: return .bool(v)
        case let v as Int: return .int(v)
        case let v as Double: return .double(v)
        case let v as Decimal: return .double(Double(truncating: v as NSDecimalNumber))
        case let v as String: return .string(v)
        default: return .string(String(describing: value!))
        }
    }
}

/// Shared encoder/decoder so every file uses identical date formatting.
enum AlgorithmTelemetryCoding {
    static let dateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(dateFormatter.string(from: date))
        }
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = dateFormatter.date(from: s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(s)")
            }
            return date
        }
        return d
    }()
}

// MARK: - Rescue hold

/// No automatic boluses (SMBs) for a while after rescue carbs. Off unless switched on. With
/// the switch off the same rule is still worked out and recorded, so what it would have held
/// can be counted. Boluses given by hand are never affected, and basal is left alone.
enum RescueHoldConfig {
    static let enabledKey = "RescueHold.enabled"
    static let minutesKey = "RescueHold.minutes"
    static let endAboveKey = "RescueHold.endAbove"
    static let mealEndsKey = "RescueHold.mealEnds"
    static let lastStateKey = "RescueHoldState.last"
    static let minutesDefault = 90
    static let endAboveDefault = 180

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var minutes: Int {
        min(max((UserDefaults.standard.object(forKey: minutesKey) as? Int) ?? minutesDefault, 30), 180)
    }

    static var endAbove: Int {
        min(max((UserDefaults.standard.object(forKey: endAboveKey) as? Int) ?? endAboveDefault, 120), 300)
    }

    static var mealEnds: Bool { (UserDefaults.standard.object(forKey: mealEndsKey) as? Bool) ?? true }
}

struct RescueHoldResult {
    /// "holding", "meal" (a meal logged after the rescue ended it), "high" (glucose is at or
    /// above the line) or "none" (no rescue carbs within the minutes set).
    let state: String
    let rescueAt: Date?

    var holding: Bool { state == "holding" }
}

struct RescueHoldCarb {
    let date: Date
    let rescue: Bool
}

enum RescueHoldPolicy {
    private static let lock = NSLock()
    private static var queued: [AlgorithmTelemetryEvent] = []

    /// The rule itself. `carbs` are the carb entries of the last `minutes` (fat and protein
    /// equivalents left out).
    static func evaluate(
        now: Date,
        glucose: Int?,
        carbs: [RescueHoldCarb],
        minutes: Int,
        endAbove: Int,
        mealEnds: Bool
    ) -> RescueHoldResult {
        let start = now.addingTimeInterval(-Double(minutes) * 60)
        let rescues = carbs.filter { $0.rescue && $0.date > start && $0.date <= now }
        guard let rescueAt = rescues.map(\.date).max() else { return RescueHoldResult(state: "none", rescueAt: nil) }
        if mealEnds, carbs.contains(where: { !$0.rescue && $0.date > rescueAt && $0.date <= now }) {
            return RescueHoldResult(state: "meal", rescueAt: rescueAt)
        }
        if let glucose, glucose >= endAbove {
            return RescueHoldResult(state: "high", rescueAt: rescueAt)
        }
        return RescueHoldResult(state: "holding", rescueAt: rescueAt)
    }

    /// Works the rule out from the carb entries on `context` (call inside `context.perform`),
    /// and notes a change of state for the record.
    static func current(context: NSManagedObjectContext, glucose: Int?, now: Date = Date()) -> RescueHoldResult {
        let minutes = RescueHoldConfig.minutes
        let request = CarbEntryStored.fetchRequest()
        request.predicate = NSPredicate(
            format: "date >= %@ AND isFPU == NO",
            now.addingTimeInterval(-Double(minutes) * 60) as NSDate
        )
        let rows = (try? context.fetch(request)) ?? []
        let carbs = rows.compactMap { row -> RescueHoldCarb? in
            guard let date = row.date, row.carbs > 0 else { return nil }
            return RescueHoldCarb(date: date, rescue: row.isRescueCarbs)
        }
        let result = evaluate(
            now: now,
            glucose: glucose,
            carbs: carbs,
            minutes: minutes,
            endAbove: RescueHoldConfig.endAbove,
            mealEnds: RescueHoldConfig.mealEnds
        )
        note(result, glucose: glucose, minutes: minutes, now: now)
        return result
    }

    private static func note(_ result: RescueHoldResult, glucose: Int?, minutes: Int, now: Date) {
        let live = RescueHoldConfig.enabled
        let stamp = result.rescueAt.map { Int($0.timeIntervalSince1970) } ?? 0
        let key = "\(result.state)|\(stamp)|\(live)"
        lock.lock()
        defer { lock.unlock() }
        let defaults = UserDefaults.standard
        let last = defaults.string(forKey: RescueHoldConfig.lastStateKey) ?? "none|0|\(live)"
        guard key != last else { return }
        defaults.set(key, forKey: RescueHoldConfig.lastStateKey)
        // Nothing to say when there was no hold before and there is none now.
        if result.state == "none", last.hasPrefix("none") { return }
        var payload: [String: AlgorithmTelemetryJSONValue] = [
            "state": .string(result.state),
            "live": .bool(live),
            "minutes": .int(minutes),
            "endAbove": .int(RescueHoldConfig.endAbove)
        ]
        if let glucose { payload["bg"] = .int(glucose) }
        if let rescueAt = result.rescueAt {
            payload["rescueAt"] = .double(rescueAt.timeIntervalSince1970)
            payload["until"] = .double(rescueAt.addingTimeInterval(Double(minutes) * 60).timeIntervalSince1970)
        }
        queued.append(AlgorithmTelemetryEvent(kind: .rescueHold, timestamp: now, windowId: nil, payload: payload))
        guard live else { return }
        if result.holding, let rescueAt = result.rescueAt {
            let until = rescueAt.addingTimeInterval(Double(minutes) * 60)
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            AlertStatusStore.shared.noteActivity("Rescue hold: no automatic boluses until \(formatter.string(from: until))")
        } else if last.hasPrefix("holding") {
            let why = ["meal": "a meal was logged", "high": "glucose is above \(RescueHoldConfig.endAbove)"]
            AlertStatusStore.shared.noteActivity("Rescue hold ended" + (why[result.state].map { ": " + $0 } ?? ""))
        }
    }

    /// Events noted since the last call, for the telemetry manager to write.
    static func drainEvents() -> [AlgorithmTelemetryEvent] {
        lock.lock()
        defer { lock.unlock() }
        let events = queued
        queued = []
        return events
    }
}

// MARK: - Meal plan, stage 1: record only

/// Settings for turning an "Ate" label into carbs. In stage 1 these only shape what is
/// written to the record; no carbs are entered and nothing is dosed.
enum MealPlanConfig {
    static let enabledKey = "MealPlan.recordEnabled"
    static let gramsSmallKey = "MealPlan.gramsSmall"
    static let gramsMediumKey = "MealPlan.gramsMedium"
    static let gramsLargeKey = "MealPlan.gramsLarge"
    static let slowNowPercentKey = "MealPlan.slowNowPercent"
    static let slowExtraPercentKey = "MealPlan.slowExtraPercent"
    static let portionsKey = "MealPlan.portions"
    static let portionMinutesKey = "MealPlan.portionMinutes"
    static let releaseAtKey = "MealPlan.releaseAt"
    static let heldReleaseAtKey = "MealPlan.heldReleaseAt"
    static let expiryHoursKey = "MealPlan.expiryHours"
    /// Stage 2: an Ate label from the watch enters carbs and offers the calculator's bolus to confirm.
    static let suggestEnabledKey = "MealPlan.suggestEnabled"
    /// Stage 3: later portions of a confirmed slow meal are entered as real carbs when released.
    static let autoEnabledKey = "MealPlan.autoEnabled"
    static let capPortionKey = "MealPlan.capPortionGrams"
    static let capLaterKey = "MealPlan.capLaterGrams"
    static let rescueCancelsKey = "MealPlan.rescueCancels"
    static let heldRiseKey = "MealPlan.heldRise"
    /// Early release (aggressive, off unless switched on): the next waiting portion goes before
    /// it is due when glucose is high enough and climbing fast enough.
    static let earlyEnabledKey = "MealPlan.earlyEnabled"
    static let earlyAtKey = "MealPlan.earlyAt"
    static let earlyRiseKey = "MealPlan.earlyRise"
    static let earlyAfterMealKey = "MealPlan.earlyAfterMeal"
    static let earlyGapKey = "MealPlan.earlyGap"
    /// Long meals (a preset marked "Long meal", such as a rice dish that arrives late and lasts):
    /// later portions use these lines instead of the ordinary ones. Every number is his to set.
    static let longReleaseAtKey = "MealPlan.longReleaseAt"
    static let longLateFromKey = "MealPlan.longLateFrom"
    static let longLateAtKey = "MealPlan.longLateAt"
    static let longLateRise30Key = "MealPlan.longLateRise30"
    static let longFallPauseKey = "MealPlan.longFallPause"
    static let longIOBBlockTenthsKey = "MealPlan.longIOBBlockTenths"
    static let longReleaseAtDefault = 140
    static let longLateFromDefault = 3
    static let longLateAtDefault = 160
    static let longLateRise30Default = 10
    static let longFallPauseDefault = 25
    static let longIOBBlockTenthsDefault = 0
    static let earlyAtDefault = 140
    static let earlyRiseDefault = 25
    static let earlyAfterMealDefault = 15
    static let earlyGapDefault = 20

    static let gramsSmallDefault = 20
    static let gramsMediumDefault = 45
    static let gramsLargeDefault = 75
    static let slowNowPercentDefault = 40
    static let slowExtraPercentDefault = 50
    static let portionsDefault = 3
    static let portionMinutesDefault = 45
    static let releaseAtDefault = 100
    static let heldReleaseAtDefault = 100
    static let expiryHoursDefault = 5
    static let capPortionDefault = 20
    static let capLaterDefault = 60
    static let heldRiseDefault = 5

    struct Values {
        var gramsSmall = MealPlanConfig.gramsSmallDefault
        var gramsMedium = MealPlanConfig.gramsMediumDefault
        var gramsLarge = MealPlanConfig.gramsLargeDefault
        var slowNowPercent = MealPlanConfig.slowNowPercentDefault
        var slowExtraPercent = MealPlanConfig.slowExtraPercentDefault
        var portions = MealPlanConfig.portionsDefault
        var portionMinutes = MealPlanConfig.portionMinutesDefault
        var releaseAt = MealPlanConfig.releaseAtDefault
        var heldReleaseAt = MealPlanConfig.heldReleaseAtDefault
        var expiryHours = MealPlanConfig.expiryHoursDefault
        var capPortion = MealPlanConfig.capPortionDefault
        var capLater = MealPlanConfig.capLaterDefault
        var rescueCancels = false
        var heldRise = MealPlanConfig.heldRiseDefault
        var earlyEnabled = false
        var earlyAt = MealPlanConfig.earlyAtDefault
        var earlyRise = MealPlanConfig.earlyRiseDefault
        var earlyAfterMeal = MealPlanConfig.earlyAfterMealDefault
        var earlyGap = MealPlanConfig.earlyGapDefault
        var longReleaseAt = MealPlanConfig.longReleaseAtDefault
        var longLateFrom = MealPlanConfig.longLateFromDefault
        var longLateAt = MealPlanConfig.longLateAtDefault
        var longLateRise30 = MealPlanConfig.longLateRise30Default
        var longFallPause = MealPlanConfig.longFallPauseDefault
        /// Tenths of a unit; 0 is off.
        var longIOBBlockTenths = MealPlanConfig.longIOBBlockTenthsDefault
    }

    /// Both off unless switched on by hand.
    static var suggestEnabled: Bool { UserDefaults.standard.bool(forKey: suggestEnabledKey) }
    static var autoEnabled: Bool { UserDefaults.standard.bool(forKey: autoEnabledKey) }

    /// Announce each later portion on the watch and the phone as it is entered. On unless
    /// switched off; the main screen's banner shows what is still to come either way.
    static let portionNoticeKey = "MealPlan.portionNotice"
    static var portionNotice: Bool { UserDefaults.standard.object(forKey: portionNoticeKey) as? Bool ?? true }

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var current: Values {
        let d = UserDefaults.standard
        func read(_ key: String, _ fallback: Int, _ low: Int, _ high: Int) -> Int {
            min(max(d.object(forKey: key) as? Int ?? fallback, low), high)
        }
        var v = Values()
        v.gramsSmall = read(gramsSmallKey, gramsSmallDefault, 5, 150)
        v.gramsMedium = read(gramsMediumKey, gramsMediumDefault, 5, 200)
        v.gramsLarge = read(gramsLargeKey, gramsLargeDefault, 5, 250)
        v.slowNowPercent = read(slowNowPercentKey, slowNowPercentDefault, 10, 100)
        v.slowExtraPercent = read(slowExtraPercentKey, slowExtraPercentDefault, 0, 100)
        v.portions = read(portionsKey, portionsDefault, 1, 6)
        v.portionMinutes = read(portionMinutesKey, portionMinutesDefault, 15, 90)
        v.releaseAt = read(releaseAtKey, releaseAtDefault, 80, 160)
        v.heldReleaseAt = read(heldReleaseAtKey, heldReleaseAtDefault, 80, 160)
        v.expiryHours = read(expiryHoursKey, expiryHoursDefault, 2, 8)
        v.capPortion = read(capPortionKey, capPortionDefault, 5, 60)
        v.capLater = read(capLaterKey, capLaterDefault, 5, 150)
        v.rescueCancels = d.bool(forKey: rescueCancelsKey)
        v.heldRise = read(heldRiseKey, heldRiseDefault, 1, 20)
        v.earlyEnabled = d.bool(forKey: earlyEnabledKey)
        v.earlyAt = read(earlyAtKey, earlyAtDefault, 110, 220)
        v.earlyRise = read(earlyRiseKey, earlyRiseDefault, 10, 60)
        v.earlyAfterMeal = read(earlyAfterMealKey, earlyAfterMealDefault, 5, 60)
        v.earlyGap = read(earlyGapKey, earlyGapDefault, 10, 60)
        v.longReleaseAt = read(longReleaseAtKey, longReleaseAtDefault, 100, 200)
        v.longLateFrom = read(longLateFromKey, longLateFromDefault, 2, 9)
        v.longLateAt = read(longLateAtKey, longLateAtDefault, 120, 220)
        v.longLateRise30 = read(longLateRise30Key, longLateRise30Default, 5, 40)
        v.longFallPause = read(longFallPauseKey, longFallPauseDefault, 10, 60)
        v.longIOBBlockTenths = read(longIOBBlockTenthsKey, longIOBBlockTenthsDefault, 0, 50)
        return v
    }
}

struct MealPlanPortion: Codable {
    var grams: Double
    var due: Date
    /// "pending", "held", "released" or "dropped".
    var state: String
}

struct MealPlanRecord: Codable {
    var id: String
    var meal: Date
    var size: String
    var speed: String
    var portions: [MealPlanPortion]
    /// True once the meal was confirmed with stage 3 on: released portions are entered as real carbs.
    var live: Bool? = nil
    /// From a meal preset: the preset's name and its own give-up time (hours after the meal).
    var preset: String? = nil
    var expiryHours: Int? = nil
    /// From a preset marked "Long meal": later portions use the long-meal lines.
    var long: Bool? = nil
}

// MARK: - Meal presets: a dosing profile per named meal

/// A named meal with its own dosing profile. Picked on the watch (or the phone) in place of
/// size and speed. The carbs counted now get the calculator's bolus as for any meal; the
/// later carbs are entered as carbs when released, under the same release rule as a slow meal.
struct MealPreset: Codable, Identifiable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var name: String = "New meal"
    var starred: Bool = true
    /// Carbs entered at the meal.
    var carbsNow: Int = 40
    /// Minutes after the meal before the first later portion.
    var laterStart: Int = 60
    var portions: Int = 0
    var portionGrams: Int = 15
    var portionMinutes: Int = 45
    /// Hours after the meal when a portion still held is dropped.
    var giveUpHours: Int = 5
    /// Most later carbs for this meal (the ceiling for all presets still applies).
    var capLater: Int = 60
    /// Times it was confirmed with carbs: shown beside the name, it limits nothing.
    var uses: Int = 0
    var updatedAt = Date()
    /// Dosing strategies: every set of dosing numbers this meal has had. Nil until the first
    /// change (the numbers above are then strategy A). The numbers above always mirror the default.
    var strategies: [MealStrategy]?
    var defaultLetter: String?
    /// The default strategy holds the meal bolus until glucose is rising.
    var hold: Bool?
    /// A long meal (arrives late, lasts for hours): its later portions use the long-meal lines
    /// in Meal Sizes and Slow Meals. Belongs to the meal, not to one strategy.
    var longMeal: Bool?
    /// The last times it was eaten, newest last.
    var useLog: [MealUse]?
    /// Tags: "small", "medium" or "large", and "fast", "normal" or "slow". Labels for the record
    /// and for comparing like with like; the meal is dosed by its own numbers, not by these.
    /// Nil: worked out from the numbers.
    var size: String?
    var speed: String?
    /// Unified meal plan: the carbs in all as typed. The later portions are whole grams, so
    /// carbs now plus the portions can be a few grams off (80 g typed, saved as 32 + 5 x 9 = 77);
    /// this keeps the typed number. Used only when it is within that rounding of the numbers above.
    var typedTotal: Int?

    /// Longest meal name kept (it was 24 until 2026-12-05, which cut real names short).
    static let nameLimit = 80

    /// The size tag: as set, or the size whose grams are nearest to this meal's carbs in all.
    var sizeTag: String {
        if let size, ["small", "medium", "large"].contains(size) { return size }
        let v = MealPlanConfig.current
        let total = Double(carbsTotal)
        let all: [(String, Double)] = [("small", Double(v.gramsSmall)), ("medium", Double(v.gramsMedium)), ("large", Double(v.gramsLarge))]
        return all.min { abs($0.1 - total) < abs($1.1 - total) }?.0 ?? "medium"
    }

    /// The speed tag: as set, or slow when the meal has later carbs.
    var speedTag: String {
        if let speed, ["fast", "normal", "slow"].contains(speed) { return speed }
        return portions > 0 && portionGrams > 0 ? "slow" : "normal"
    }

    var currentLetter: String { defaultLetter ?? "A" }

    /// The numbers above as a strategy.
    func asStrategy(_ letter: String) -> MealStrategy {
        var made = MealStrategy(
            letter: letter, carbsNow: carbsNow, laterStart: laterStart, portions: portions, portionGrams: portionGrams,
            portionMinutes: portionMinutes, giveUpHours: giveUpHours, capLater: capLater
        )
        made.hold = hold
        return made
    }

    /// Every strategy, deleted ones included.
    var allStrategies: [MealStrategy] { strategies ?? [asStrategy("A")] }
    /// The ones that can be chosen.
    var liveStrategies: [MealStrategy] { allStrategies.filter { !$0.deleted } }

    func strategy(_ letter: String) -> MealStrategy? { allStrategies.first { $0.letter == letter } }

    /// This meal dosed with another of its strategies ("use once").
    func applying(_ letter: String) -> MealPreset {
        guard let found = strategy(letter), !found.deleted else { return self }
        var copy = self
        copy.defaultLetter = letter
        copy.take(found)
        return copy
    }

    private mutating func take(_ found: MealStrategy) {
        carbsNow = found.carbsNow
        laterStart = found.laterStart
        portions = found.portions
        portionGrams = found.portionGrams
        portionMinutes = found.portionMinutes
        giveUpHours = found.giveUpHours
        capLater = found.capLater
        hold = found.hold
    }

    /// Saves edited dosing numbers as a new strategy; the old one is kept. Returns the new
    /// letter, or nil when nothing changed.
    mutating func addStrategy(edited: MealPreset, source: String, makeDefault: Bool) -> String? {
        var list = allStrategies
        let base = strategy(currentLetter) ?? asStrategy(currentLetter)
        var next = edited.asStrategy("")
        let changes = base.differences(to: next)
        guard !changes.isEmpty else { return nil }
        // A strategy no meal was dosed with yet has no results to keep: it is changed in place.
        if usesOf(base.letter).isEmpty, uses == 0 || strategies != nil {
            if let i = list.firstIndex(where: { $0.letter == base.letter }) {
                next.letter = base.letter
                next.source = source
                next.from = list[i].from
                next.changes = list[i].changes
                next.createdAt = list[i].createdAt
                list[i] = next
                if strategies != nil { strategies = list }
                if base.letter == currentLetter { take(next) }
                updatedAt = Date()
                return base.letter
            }
        }
        // Letters are not reused: the next one after every letter ever given.
        let count = list.count
        next.letter = count < 26 ? String(Character(UnicodeScalar(UInt8(65 + count)))) : "S\(count + 1)"
        next.source = source
        next.from = base.letter
        next.changes = changes
        next.createdAt = Date()
        list.append(next)
        strategies = list
        if defaultLetter == nil { defaultLetter = base.letter }
        if makeDefault { makeDefaultStrategy(next.letter) }
        updatedAt = Date()
        return next.letter
    }

    mutating func makeDefaultStrategy(_ letter: String) {
        guard let found = strategy(letter), !found.deleted else { return }
        if strategies == nil { strategies = allStrategies }
        defaultLetter = letter
        take(found)
        updatedAt = Date()
    }

    /// Any strategy but the default can be deleted; meals it dosed keep its letter.
    mutating func deleteStrategy(_ letter: String) {
        guard letter != currentLetter else { return }
        var list = allStrategies
        guard let i = list.firstIndex(where: { $0.letter == letter }) else { return }
        list[i].deleted = true
        strategies = list
        if defaultLetter == nil { defaultLetter = "A" }
        updatedAt = Date()
    }

    func usesOf(_ letter: String) -> [MealUse] { (useLog ?? []).filter { $0.strategy == letter } }

    var carbsLater: Int { portions * portionGrams }
    var carbsTotal: Int { carbsNow + carbsLater }
    /// "new", "eaten once" or "eaten 4 times".
    var usedText: String { uses == 0 ? "new" : (uses == 1 ? "eaten once" : "eaten \(uses) times") }
    /// The first eight characters of the id: what the watch sends back.
    var shortId: String { String(id.prefix(8)) }
}

/// One set of dosing numbers for a meal. Changing the dosing never overwrites one: it adds one.
// MARK: - The meal judge: proposals from the server, and what it is allowed to do

/// Settings of the meal judge (Settings > Strategy Suggestions). They travel to the server in
/// the record; the server enforces them. Every number is the owner's.
enum JudgeConfig {
    static let keys: [(key: String, name: String, fallback: Double)] = [
        ("Judge.enabled", "enabled", 1), ("Judge.useAI", "useAI", 1), ("Judge.mealsNeeded", "mealsNeeded", 1),
        ("Judge.monthlyLimitUSD", "monthlyLimitUSD", 35), ("Judge.waitHours", "waitHours", 8), ("Judge.capPercent", "capPercent", 50), ("Judge.maxLater", "maxLater", 8),
        ("Judge.startedLow", "startedLow", 80), ("Judge.startedHigh", "startedHigh", 160), ("Judge.iobBeforeTenths", "iobBeforeTenths", 10),
        ("Judge.rescueBeforeMin", "rescueBeforeMin", 90), ("Judge.workoutBeforeH", "workoutBeforeH", 3),
        ("Judge.dosedLateMin", "dosedLateMin", 30), ("Judge.otherMealH", "otherMealH", 3), ("Judge.sensorGapMin", "sensorGapMin", 30),
        ("Judge.earlyMinutes", "earlyMinutes", 90), ("Judge.confirm", "confirm", 1), ("Judge.batch", "batch", 1)
    ]

    /// Settings that are switches (sent as true or false).
    private static let switches: Set<String> = ["enabled", "useAI", "confirm", "batch"]

    static var enabled: Bool { (UserDefaults.standard.object(forKey: "Judge.enabled") as? Bool) ?? true }

    /// Once (owner, 2026-12-14): judge from one meal, 8 hours after it, with at least 35 USD a month.
    /// Sends the settings so the server stops using the two-meal ones it was sent before.
    static func migrateOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "Judge.migrated1") else { return }
        d.set(true, forKey: "Judge.migrated1")
        d.set(1, forKey: "Judge.mealsNeeded")
        d.set(max(35, (d.object(forKey: "Judge.monthlyLimitUSD") as? Int) ?? 0), forKey: "Judge.monthlyLimitUSD")
        d.set(8, forKey: "Judge.waitHours")
        send()
    }

    /// Sends the settings as they stand (a record the server reads the newest of).
    static func send() {
        var config: [String: Any] = [:]
        for item in keys {
            let stored = UserDefaults.standard.object(forKey: item.key)
            if switches.contains(item.name) {
                config[item.name] = (stored as? Bool) ?? (item.fallback == 1)
            } else if item.name == "iobBeforeTenths" {
                config["iobBefore"] = Double((stored as? Int) ?? Int(item.fallback)) / 10
            } else {
                config[item.name] = (stored as? Int) ?? Int(item.fallback)
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .foodChanged, timestamp: Date(), windowId: nil,
            payload: ["action": .string("judgeConfig"), "config": .string(text), "source": .string("phone")]
        ))
    }
}

/// One proposal from the judge, as the server left it in the shared record.
struct JudgeProposal: Codable, Equatable {
    struct Strategy: Codable, Equatable {
        var carbsNow: Int
        var portions: Int
        var portionGrams: Int
        var laterStart: Int
        var portionMinutes: Int
        var hold: Bool
    }

    struct Unusual: Codable, Equatable {
        var when: String
        var text: String
    }

    struct Use: Codable, Equatable {
        var t: Double
        var low: Double?
        var lowMin: Double?
        var chart: [[Double]]
    }

    var meal: String
    var at: Double
    var source: String
    var from: String
    var headline: String
    var does: String
    var unusual: [Unusual]
    var strategy: Strategy
    var warn: String?
    var uses: [Use]

    struct Expect: Codable, Equatable {
        var lowest: Double
        var peak: Double
    }

    struct Score: Codable, Equatable {
        struct Got: Codable, Equatable {
            var lowest: Double
            var peak: Double
        }

        var t: Double
        var expect: Expect
        var got: Got
        var hit: Bool
    }

    /// What the judge expects the next time the proposed strategy is used (4 hours after the meal).
    var expect: Expect?
    /// A second, separate answer proposed a change in the same direction.
    var confirmed: Bool?
    /// Settings changed since the newest meal judged, each with which way it moves insulin.
    var settings: [String]?
    /// How earlier predictions for this meal turned out.
    var scores: [Score]?

    var expectWords: String? {
        guard let expect else { return nil }
        return "Next time it should stay at or above \(Int(expect.lowest)) and peak at or under \(Int(expect.peak))."
    }

    /// The proposal's numbers, line by line against the meal's current ones.
    func changes(from current: MealPreset) -> [(label: String, text: String)] {
        var out: [(label: String, text: String)] = []
        if strategy.carbsNow != current.carbsNow { out.append(("Carbs now", "\(current.carbsNow) g \u{2192} \(strategy.carbsNow) g")) }
        let was = current.portions > 0 ? "\(current.portions) \u{00D7} \(current.portionGrams) g" : "none"
        let now = strategy.portions > 0
            ? "\(strategy.portions) \u{00D7} \(strategy.portionGrams) g, from \(MealStrategy.clock(strategy.laterStart)), every \(strategy.portionMinutes) min"
            : "none"
        if strategy.portions != current.portions || strategy.portionGrams != current.portionGrams
            || (strategy.portions > 0 && (strategy.laterStart != current.laterStart || strategy.portionMinutes != current.portionMinutes))
        {
            out.append(("Entered later", "\(was) \u{2192} \(now)"))
        }
        if strategy.hold != (current.hold ?? false) { out.append(("Hold bolus until rising", strategy.hold ? "off \u{2192} on" : "on \u{2192} off")) }
        let total = strategy.carbsNow + strategy.portions * strategy.portionGrams
        out.append(("Total carbs", total == current.carbsTotal ? "\(total) g, unchanged" : "\(current.carbsTotal) g \u{2192} \(total) g"))
        return out
    }
}

/// What became of one proposal: accepted as the default, used once, or "not now".
struct JudgeRecord: Codable, Identifiable, Equatable {
    var meal: String
    var at: Double
    var source: String
    var from: String
    /// The strategy it became, when accepted.
    var to: String?
    /// "default", "once" or "notNow".
    var choice: String
    var date: Date
    var headline: String
    var words: String

    var id: String { meal + "-" + String(at) }
    var accepted: Bool { choice != "notNow" && to != nil }
}

/// Proposals waiting in Trio. Read from the shared record with each sync; a proposal shows only
/// when its meal is picked, until it is accepted or dismissed.
final class JudgeStore {
    static let shared = JudgeStore()
    private static let rawKey = "Judge.raw"
    private static let handledKey = "Judge.handled"
    private var cache: [String: JudgeProposal]?
    private(set) var spendText = ""

    private static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    func apply(_ json: String) {
        guard json != UserDefaults.standard.string(forKey: Self.rawKey) else { return }
        UserDefaults.standard.set(json, forKey: Self.rawKey)
        cache = nil
    }

    private var proposals: [String: JudgeProposal] {
        if let cache { return cache }
        var out: [String: JudgeProposal] = [:]
        if let text = UserDefaults.standard.string(forKey: Self.rawKey), let data = text.data(using: .utf8),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        {
            if let all = root["proposals"] as? [String: Any] {
                for (name, value) in all {
                    if let one = try? JSONSerialization.data(withJSONObject: value),
                       let proposal = try? JSONDecoder().decode(JudgeProposal.self, from: one) { out[name] = proposal }
                }
            }
            let month = String(ISO8601DateFormatter().string(from: Date()).prefix(7))
            if let spend = (root["spend"] as? [String: Any])?[month] as? [String: Any] {
                let usd = (spend["usd"] as? Double) ?? 0
                let count = (spend["n"] as? Int) ?? 0
                spendText = String(format: "$%.2f \u{00B7} %d judgement%@", usd, count, count == 1 ? "" : "s")
            }
        }
        cache = out
        return out
    }

    private var handled: [String: Double] {
        (UserDefaults.standard.dictionary(forKey: Self.handledKey) as? [String: Double]) ?? [:]
    }

    /// The proposal for this meal, if one is waiting and still about its current strategy.
    func proposal(for meal: MealPreset) -> JudgeProposal? {
        guard JudgeConfig.enabled, let found = proposals[Self.key(meal.name)] else { return nil }
        guard handled[Self.key(meal.name)] != found.at, found.from == meal.currentLetter else { return nil }
        return found
    }

    private static let historyKey = "Judge.history"

    /// Every proposal acted on, oldest first (Settings > Strategy Suggestions > Proposals and results).
    var history: [JudgeRecord] {
        guard let data = UserDefaults.standard.data(forKey: Self.historyKey),
              let list = try? JSONDecoder().decode([JudgeRecord].self, from: data) else { return [] }
        return list
    }

    /// Proposals not yet accepted or dismissed.
    var waiting: [JudgeProposal] {
        proposals.filter { handled[$0.key] != $0.value.at }.map(\.value).sorted { $0.at > $1.at }
    }

    /// Meals the judge has looked at (lower-cased names), proposal or not.
    var judgedMeals: [String] {
        guard let text = UserDefaults.standard.string(forKey: Self.rawKey), let data = text.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let done = root["done"] as? [String: Any] else { return [] }
        return Array(done.keys)
    }

    /// Accepted or "Not now": it is not offered again. A later judgement is a new proposal.
    /// Accepts a proposal for its meal: adds it as a new strategy (the default or not), uploads
    /// the change and records the choice. Returns the new strategy's letter.
    @discardableResult func accept(_ proposal: JudgeProposal, meal found: MealPreset? = nil, makeDefault: Bool) -> String? {
        let wanted = Self.key(proposal.meal)
        guard var meal = found ?? MealPresetStore.shared.all.first(where: { Self.key($0.name) == wanted }) else { return nil }
        var edited = meal
        edited.carbsNow = proposal.strategy.carbsNow
        edited.portions = proposal.strategy.portions
        if proposal.strategy.portions > 0 {
            edited.portionGrams = proposal.strategy.portionGrams
            edited.laterStart = proposal.strategy.laterStart
            edited.portionMinutes = proposal.strategy.portionMinutes
            edited.capLater = max(edited.capLater, proposal.strategy.portions * proposal.strategy.portionGrams)
        }
        edited.hold = proposal.strategy.hold
        let base = meal.strategy(meal.currentLetter) ?? meal.asStrategy(meal.currentLetter)
        let changes = base.differences(to: edited.asStrategy(""))
        let source = proposal.source == "ai" ? "ai" : "rules"
        let letter = meal.addStrategy(edited: edited, source: source, makeDefault: makeDefault)
        MealPresetStore.shared.save(meal)
        FoodLog.changed("strategy", meal: meal, strategy: letter, changes: changes, source: source)
        handle(proposal, action: makeDefault ? "default" : "once", letter: letter)
        return letter
    }

    func handle(_ proposal: JudgeProposal, action: String, letter: String? = nil) {
        var all = handled
        all[Self.key(proposal.meal)] = proposal.at
        UserDefaults.standard.set(all, forKey: Self.handledKey)
        var made = MealStrategy(
            letter: letter ?? "", carbsNow: proposal.strategy.carbsNow, laterStart: proposal.strategy.laterStart,
            portions: proposal.strategy.portions, portionGrams: proposal.strategy.portionGrams,
            portionMinutes: proposal.strategy.portionMinutes, giveUpHours: 5, capLater: 0
        )
        made.hold = proposal.strategy.hold
        var past = history
        past.append(JudgeRecord(
            meal: proposal.meal, at: proposal.at, source: proposal.source, from: proposal.from, to: letter,
            choice: action, date: Date(), headline: proposal.headline, words: MealStrategiesView.words(made)
        ))
        if let data = try? JSONEncoder().encode(Array(past.suffix(200))) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
        var payload: [String: AlgorithmTelemetryJSONValue] = [
            "action": .string("judge"), "choice": .string(action), "meal": .string(proposal.meal),
            "judgedAt": .double(proposal.at / 1000), "judge": .string(proposal.source), "source": .string("phone")
        ]
        if let letter { payload["strategy"] = .string(letter) }
        TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .foodChanged, timestamp: Date(), windowId: nil, payload: payload
        ))
    }
}

struct MealStrategy: Codable, Identifiable, Equatable, Hashable {
    var letter: String
    var carbsNow: Int
    var laterStart: Int
    var portions: Int
    var portionGrams: Int
    var portionMinutes: Int
    var giveUpHours: Int
    var capLater: Int
    var createdAt = Date()
    /// "phone", "watch" or "dashboard".
    var source: String = "phone"
    /// The strategy it was changed from.
    var from: String?
    /// What changed, in words: "counted now 30 -> 35 g".
    var changes: [String] = []
    var deleted: Bool = false
    /// The meal bolus waits until glucose is rising (the Hold switch comes on by itself).
    var hold: Bool?

    var id: String { letter }

    var summary: String {
        let later = portions > 0 && portionGrams > 0
            ? "\(portions) × \(portionGrams) g from \(MealStrategy.clock(laterStart)), give up \(giveUpHours) h"
            : "nothing later"
        return "\(carbsNow) g now · " + later + (hold == true ? " · bolus held" : "")
    }

    static func clock(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : (minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60)")
    }

    func differences(to other: MealStrategy) -> [String] {
        var out: [String] = []
        if carbsNow != other.carbsNow { out.append("counted now \(carbsNow) -> \(other.carbsNow) g") }
        if laterStart != other.laterStart {
            out.append("later carbs start \(MealStrategy.clock(laterStart)) -> \(MealStrategy.clock(other.laterStart))")
        }
        if portions != other.portions { out.append("portions \(portions) -> \(other.portions)") }
        if portionGrams != other.portionGrams { out.append("each \(portionGrams) -> \(other.portionGrams) g") }
        if portionMinutes != other.portionMinutes { out.append("minutes apart \(portionMinutes) -> \(other.portionMinutes)") }
        if giveUpHours != other.giveUpHours { out.append("give up after \(giveUpHours) -> \(other.giveUpHours) h") }
        if capLater != other.capLater { out.append("most later carbs \(capLater) -> \(other.capLater) g") }
        if (hold ?? false) != (other.hold ?? false) { out.append((other.hold ?? false) ? "bolus held until rising" : "bolus no longer held") }
        return out
    }
}

/// One time a meal was eaten: how it was dosed, the photo if any, and how it went.
struct MealUse: Codable, Identifiable, Equatable, Hashable {
    var id = UUID().uuidString
    var date: Date
    var strategy: String
    var portion: String = "usual"
    var carbsNow: Double = 0
    var carbsLater: Double = 0
    var units: Double = 0
    var source: String = "phone"
    /// File name of the photo in the app's MealPhotos folder.
    var photo: String?
    /// What the photo estimated, and what was entered.
    var photoGrams: Double?
    var enteredGrams: Double?
    /// The 8 hours after, filled in once they have passed.
    var peak: Double?
    var minutesAbove180: Int?
    var lowest: Double?
    /// "Last time" (2026-12-13): when the peak and the lowest came, rescue carbs in the 8 hours,
    /// and glucose every 10 minutes from the meal (49 values, -1 where there was no reading).
    var peakMinutes: Int?
    var lowestMinutes: Int?
    var rescueGrams: Double?
    var curve: [Double]?
    /// Minutes the result covers: 480, or less when another meal came sooner (it ends there).
    var windowMinutes: Int?
    /// Fast meals (2026-12-14): glucose every 5 minutes for the first 2 hours (index 0 = at the
    /// meal, -1 = no reading or after the next meal). Filled in from 35 minutes after the meal.
    var early: [Double]?
    /// The carb ratio in effect when it was logged (grams per unit), for Last time (2026-12-14).
    var ratio: Double?

    /// The early record still has room to grow (fewer than 2 hours of it).
    func earlyDue(_ now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(date) / 60
        guard elapsed >= 35 else { return false }
        guard let early else { return true }
        return early.count < 25 && Double(early.count - 1) * 5 < min(120, elapsed) - 5
    }

    var scored: Bool { peak != nil }
    /// Scored with everything "Last time" needs.
    var fullyScored: Bool { peak != nil && curve != nil && rescueGrams != nil && windowMinutes != nil }

    var outcomeText: String {
        guard let peak, let minutesAbove180 else { return "not 8 hours ago yet" }
        let low = (lowest ?? 100) < 70 ? "low \(Int(lowest ?? 0))" : "no low"
        return "peak \(Int(peak)) · \(minutesAbove180) min above 180 · " + low
    }
}

struct MealPhotoRecord: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var date: Date
    var meal: String
    var photoGrams: Double
    var enteredGrams: Double
    var photo: String?
}

enum MealPresetConfig {
    static let enabledKey = "MealPreset.enabled"
    static let smallerKey = "MealPreset.smallerPercent"
    static let biggerKey = "MealPreset.biggerPercent"
    static let ceilingKey = "MealPreset.ceilingLater"
    static let listKey = "MealPreset.list"
    static let smallerDefault = 75
    static let biggerDefault = 125
    static let ceilingDefault = 120
    static let maxStarred = 15
    static let portionsAllowed = ["smaller", "usual", "bigger"]

    private static func int(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        min(max((UserDefaults.standard.object(forKey: key) as? Int) ?? fallback, range.lowerBound), range.upperBound)
    }

    /// "Use presets for dosing". Off: presets are not offered on the watch or the phone.
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var smallerPercent: Int { int(smallerKey, smallerDefault, 40 ... 95) }
    static var biggerPercent: Int { int(biggerKey, biggerDefault, 105 ... 200) }
    static var ceilingLater: Int { int(ceilingKey, ceilingDefault, 0 ... 200) }

    static func factor(_ portion: String) -> Double {
        switch portion {
        case "smaller": return Double(smallerPercent) / 100
        case "bigger": return Double(biggerPercent) / 100
        default: return 1
        }
    }
}

final class MealPresetStore {
    static let shared = MealPresetStore()
    private let lock = NSLock()

    /// The draft from the pad Thai dinner of 2026-12-03 (docs/SPEC_meal_presets_2026-12-04.md).
    static let seed = [MealPreset(
        name: "Pad Thai", starred: true, carbsNow: 30, laterStart: 150, portions: 5, portionGrams: 15,
        portionMinutes: 45, giveUpHours: 8, capLater: 90
    )]

    var presets: [MealPreset] {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = UserDefaults.standard.data(forKey: MealPresetConfig.listKey) else { return MealPresetStore.seed }
            return (try? JSONDecoder().decode([MealPreset].self, from: data)) ?? []
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: MealPresetConfig.listKey)
            }
        }
    }

    /// Starred presets, most used first, at most the number the watch takes.
    var starred: [MealPreset] {
        Array(presets.filter(\.starred).sorted { ($0.uses, $1.name) > ($1.uses, $0.name) }.prefix(MealPresetConfig.maxStarred))
    }

    /// By full id or by the short id the watch sends.
    func find(_ id: String) -> MealPreset? {
        guard !id.isEmpty else { return nil }
        return presets.first { $0.id == id || $0.shortId == id }
    }

    func noteUse(_ id: String, use: MealUse? = nil) {
        var list = presets
        guard let i = list.firstIndex(where: { $0.id == id || $0.shortId == id }) else { return }
        if let use {
            var log = list[i].useLog ?? []
            // The same meal logged again within 45 minutes (a corrected entry) is one use, not
            // two: the later entry replaces the earlier one. (2026-12-04: one dinner counted twice.)
            if let last = log.last, abs(use.date.timeIntervalSince(last.date)) <= 45 * 60 {
                log[log.count - 1] = use
            } else {
                log.append(use)
                list[i].uses += 1
            }
            list[i].useLog = Array(log.suffix(MealPresetStore.keptUses))
        } else {
            list[i].uses += 1
        }
        presets = list
    }

    static let keptUses = 40

    /// Everything saved, starred first, then by name.
    var all: [MealPreset] {
        presets.sorted { ($0.starred ? 0 : 1, $0.name.lowercased()) < ($1.starred ? 0 : 1, $1.name.lowercased()) }
    }

    /// Adds or replaces one meal.
    func save(_ preset: MealPreset) {
        var list = presets
        if let i = list.firstIndex(where: { $0.id == preset.id }) { list[i] = preset } else { list.append(preset) }
        presets = list
    }

    func remove(_ id: String) {
        presets = presets.filter { $0.id != id }
    }

    /// Meals named on Z-Score that this phone does not have (a JSON list of name, carbs, size,
    /// speed). Each name is added once, unstarred, with the carbs he logged for it as "now" and
    /// nothing later; a name he later deletes here does not come back. Carbs are held to 5...150.
    /// Returns the meals added, for the record.
    func importNamed(_ json: String) -> [MealPreset] {
        guard let data = json.data(using: .utf8),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [] }
        var seen = Set(UserDefaults.standard.stringArray(forKey: "MealPreset.importedNames") ?? [])
        var list = presets
        var added: [MealPreset] = []
        for item in items.prefix(200) {
            guard let raw = item["name"] as? String else { continue }
            let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(MealPreset.nameLimit))
            let key = name.lowercased()
            guard !name.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            // A name that was cut at 24 letters before the limit was raised gets its full name back.
            if name.count > 24,
               let cut = list.firstIndex(where: { $0.name.count == 24 && key.hasPrefix($0.name.lowercased()) })
            {
                list[cut].name = name
                list[cut].updatedAt = Date()
                added.append(list[cut])
                continue
            }
            guard !list.contains(where: { $0.name.lowercased() == key }) else { continue }
            var meal = MealPreset()
            meal.name = name
            meal.starred = false
            meal.portions = 0
            let carbs = (item["carbs"] as? NSNumber)?.intValue ?? 0
            meal.carbsNow = min(max(carbs, 5), 150)
            if let size = item["size"] as? String, ["small", "medium", "large"].contains(size) { meal.size = size }
            if let speed = item["speed"] as? String, ["fast", "normal", "slow"].contains(speed) { meal.speed = speed }
            list.append(meal)
            added.append(meal)
        }
        UserDefaults.standard.set(Array(seen), forKey: "MealPreset.importedNames")
        if !added.isEmpty { presets = list }
        return added
    }

    struct AppliedEdit {
        let action: String
        let meal: MealPreset
        let strategy: String?
        let changes: [String]
    }

    /// Changes made on Z-Score (a JSON list), each applied once. Numbers are held to this
    /// phone's own ranges whatever was sent; the ceiling on later carbs and the per-portion
    /// limit still apply when the meal is dosed. Returns what was done, for the record.
    func apply(dashboardEdits json: String) -> [AppliedEdit] {
        guard let data = json.data(using: .utf8),
              let edits = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [] }
        var done = UserDefaults.standard.stringArray(forKey: "MealPreset.appliedEdits") ?? []
        var out: [AppliedEdit] = []
        for edit in edits {
            guard let id = edit["id"] as? String, !done.contains(id), let kind = edit["kind"] as? String else { continue }
            done.append(id)
            let mealId = (edit["mealId"] as? String) ?? ""
            let tag: (String, [String]) -> String? = { key, allowed in
                guard let value = edit[key] as? String, allowed.contains(value) else { return nil }
                return value
            }
            switch kind {
            case "meal":
                guard let sent = edit["meal"] as? [String: Any],
                      let rawName = sent["name"] as? String
                else { continue }
                let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(MealPreset.nameLimit))
                guard !name.isEmpty else { continue }
                let existing = find(mealId)
                var draft = existing ?? MealPreset()
                let number: (String, Int, ClosedRange<Int>) -> Int = { key, fallback, range in
                    let value = (sent[key] as? NSNumber)?.intValue ?? fallback
                    return min(max(value, range.lowerBound), range.upperBound)
                }
                draft.carbsNow = number("carbsNow", draft.carbsNow, 0 ... 150)
                draft.portions = number("portions", existing == nil ? 0 : draft.portions, 0 ... 8)
                draft.portionGrams = number("portionGrams", draft.portionGrams, 5 ... 30)
                draft.laterStart = number("laterStart", draft.laterStart, 15 ... 360)
                draft.portionMinutes = number("portionMinutes", draft.portionMinutes, 15 ... 90)
                draft.giveUpHours = number("giveUpHours", draft.giveUpHours, 3 ... 12)
                draft.capLater = number("capLater", draft.capLater, 0 ... max(MealPresetConfig.ceilingLater, 10))
                let sentSize = (sent["size"] as? String).flatMap { ["small", "medium", "large"].contains($0) ? $0 : nil }
                let sentSpeed = (sent["speed"] as? String).flatMap { ["fast", "normal", "slow"].contains($0) ? $0 : nil }
                if var meal = existing {
                    let base = meal.strategy(meal.currentLetter) ?? meal.asStrategy(meal.currentLetter)
                    let changes = base.differences(to: draft.asStrategy(""))
                    let letter = meal.addStrategy(
                        edited: draft, source: "dashboard", makeDefault: (edit["makeDefault"] as? Bool) ?? true
                    )
                    if let sentSize { meal.size = sentSize }
                    if let sentSpeed { meal.speed = sentSpeed }
                    save(meal)
                    out.append(AppliedEdit(action: letter == nil ? "renamed" : "strategy", meal: meal, strategy: letter, changes: changes))
                } else {
                    draft.id = UUID().uuidString
                    draft.name = name
                    draft.starred = (sent["starred"] as? Bool) ?? false
                    draft.size = sentSize
                    draft.speed = sentSpeed
                    draft.uses = 0
                    draft.updatedAt = Date()
                    save(draft)
                    out.append(AppliedEdit(action: "added", meal: draft, strategy: "A", changes: []))
                }
            case "label":
                guard var meal = find(mealId) else { continue }
                if let name = edit["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty {
                    meal.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(MealPreset.nameLimit))
                }
                if let starred = edit["starred"] as? Bool { meal.starred = starred }
                if let size = tag("size", ["small", "medium", "large"]) { meal.size = size }
                if let speed = tag("speed", ["fast", "normal", "slow"]) { meal.speed = speed }
                save(meal)
                out.append(AppliedEdit(action: "renamed", meal: meal, strategy: nil, changes: []))
            case "default":
                guard var meal = find(mealId), let letter = edit["letter"] as? String else { continue }
                meal.makeDefaultStrategy(letter)
                save(meal)
                out.append(AppliedEdit(action: "default", meal: meal, strategy: letter, changes: []))
            case "deleteStrategy":
                guard var meal = find(mealId), let letter = edit["letter"] as? String else { continue }
                meal.deleteStrategy(letter)
                save(meal)
                out.append(AppliedEdit(action: "strategyDeleted", meal: meal, strategy: letter, changes: []))
            default:
                continue
            }
        }
        UserDefaults.standard.set(Array(done.suffix(200)), forKey: "MealPreset.appliedEdits")
        return out
    }

    /// Fills in how each meal went from glucose readings (date, mg/dL), oldest first.
    /// Returns true when anything was filled in.
    @discardableResult func score(
        glucose: [(date: Date, value: Double)],
        rescues: [(date: Date, grams: Double)] = [],
        meals: [Date] = [],
        now: Date = Date(),
        only mealId: String? = nil
    ) -> Bool {
        var list = presets
        var changed = false
        for i in list.indices {
            if let mealId, list[i].id != mealId { continue }
            guard var log = list[i].useLog else { continue }
            for j in log.indices where log[j].earlyDue(now) {
                let start = log[j].date
                let nextMeal = meals.filter { $0 > start.addingTimeInterval(15 * 60) }.min()
                let elapsed = min(120, now.timeIntervalSince(start) / 60)
                let marks = Int(elapsed / 5)
                let values = (0 ... marks).map { k -> Double in
                    let at = start.addingTimeInterval(Double(k) * 300)
                    if let nextMeal, at > nextMeal { return -1 }
                    guard let near = glucose.min(by: { abs($0.date.timeIntervalSince(at)) < abs($1.date.timeIntervalSince(at)) }),
                          abs(near.date.timeIntervalSince(at)) <= 180 else { return -1 }
                    return near.value
                }
                guard values != (log[j].early ?? []) else { continue }
                log[j].early = values
                changed = true
            }
            for j in log.indices where !log[j].fullyScored {
                let start = log[j].date
                guard start.addingTimeInterval(8 * 3600) <= now else { continue }
                // The result ends at the next meal (a later snack or its rescue says nothing about this one).
                let nextMeal = meals.filter { $0 > start.addingTimeInterval(15 * 60) }.min()
                let end = min(start.addingTimeInterval(8 * 3600), nextMeal ?? .distantFuture)
                let span = end.timeIntervalSince(start) / 60
                let window = glucose.filter { $0.date >= start && $0.date <= end }
                guard span >= 120, Double(window.count) >= span / 5 * 0.7 else { continue }
                log[j].windowMinutes = Int(span)
                let top = window.max { $0.value < $1.value }!
                let bottom = window.min { $0.value < $1.value }!
                log[j].peak = top.value
                log[j].peakMinutes = Int(top.date.timeIntervalSince(start) / 60)
                log[j].minutesAbove180 = window.filter { $0.value > 180 }.count * 5
                log[j].lowest = bottom.value
                log[j].lowestMinutes = Int(bottom.date.timeIntervalSince(start) / 60)
                log[j].rescueGrams = rescues.filter { $0.date > start && $0.date <= end }.reduce(0) { $0 + $1.grams }
                log[j].curve = (0 ... 48).map { k -> Double in
                    let at = start.addingTimeInterval(Double(k) * 600)
                    guard at <= end else { return -1 }
                    guard let near = window.min(by: { abs($0.date.timeIntervalSince(at)) < abs($1.date.timeIntervalSince(at)) }),
                          abs(near.date.timeIntervalSince(at)) <= 450 else { return -1 }
                    return near.value
                }
                changed = true
            }
            list[i].useLog = log
        }
        if changed { presets = list }
        return changed
    }

    /// Every meal with a photo estimate: what the photo said and what was entered.
    var photoLog: [MealPhotoRecord] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "MealPreset.photoLog") else { return [] }
            return (try? JSONDecoder().decode([MealPhotoRecord].self, from: data)) ?? []
        }
        set {
            if let data = try? JSONEncoder().encode(Array(newValue.suffix(200))) {
                UserDefaults.standard.set(data, forKey: "MealPreset.photoLog")
            }
        }
    }

    static var photoFolder: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("MealPhotos", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// The rules, with no state and no side effects, so they can be read and tested alone.
enum MealPlanPolicy {
    struct Split {
        /// Carbs the size stands for.
        var counted: Double
        /// Carbs counted at once.
        var now: Double
        /// Carbs for later, each with the minutes after the meal it is due. Empty unless slow.
        var later: [(grams: Double, minutes: Int)]
    }

    enum Step: Equatable {
        case wait
        case release
        case hold(String)
        case drop
    }

    static func split(size: String, speed: String, _ v: MealPlanConfig.Values) -> Split {
        let counted: Double
        switch size {
        case "small": counted = Double(v.gramsSmall)
        case "large": counted = Double(v.gramsLarge)
        default: counted = Double(v.gramsMedium)
        }
        return split(counted: counted, speed: speed, v)
    }

    /// The same split for a known amount of carbs (typed on the phone) instead of a size.
    static func split(counted: Double, speed: String, _ v: MealPlanConfig.Values) -> Split {
        guard speed == "slow", v.slowNowPercent < 100 else {
            return Split(counted: counted, now: counted, later: [])
        }
        let now = (counted * Double(v.slowNowPercent) / 100).rounded()
        // The extra scales the later portions only (0% as counted, 100% doubles them), so it
        // cannot deepen an early dip.
        // Two caps on what can arrive later: per meal and per portion.
        let rest = min((counted - now) * (1 + Double(v.slowExtraPercent) / 100), Double(v.capLater))
        guard rest >= 1 else { return Split(counted: counted, now: counted, later: []) }
        let each = min((rest / Double(v.portions) * 10).rounded() / 10, Double(v.capPortion))
        let later = (1 ... v.portions).map { (grams: each, minutes: $0 * v.portionMinutes) }
        return Split(counted: counted, now: now, later: later)
    }

    /// The split for a meal preset. `portion` is "smaller", "usual" or "bigger" and scales every
    /// carb number. Later carbs are held under two limits, the preset's own and the ceiling for
    /// all presets; and each portion under the portion cap.
    static func split(preset: MealPreset, portion: String, _ v: MealPlanConfig.Values) -> Split {
        let f = MealPresetConfig.factor(portion)
        let now = (Double(preset.carbsNow) * f).rounded()
        var later: [(grams: Double, minutes: Int)] = []
        if preset.portions > 0, preset.portionGrams > 0 {
            let cap = Double(min(preset.capLater, MealPresetConfig.ceilingLater))
            let wanted = (Double(preset.portionGrams) * f * 10).rounded() / 10
            let each = min(wanted, Double(v.capPortion), (cap / Double(preset.portions) * 10).rounded(.down) / 10)
            if each >= 1 {
                later = (0 ..< preset.portions).map { (grams: each, minutes: preset.laterStart + $0 * preset.portionMinutes) }
            }
        }
        return Split(counted: now + later.reduce(0) { $0 + $1.grams }, now: now, later: later)
    }

    /// What to do with one portion this loop.
    /// - Parameters:
    ///   - delta: change in glucose over the last five minutes.
    ///   - change15: change in glucose over the last fifteen minutes; nil when there is no reading from then.
    ///   - lowOrRescue: glucose is under 70 now, or rescue carbs were logged since the meal.
    static func step(
        state: String,
        due: Date,
        meal: Date,
        now: Date,
        bg: Double,
        delta: Double,
        change15: Double?,
        lowOrRescue: Bool,
        _ v: MealPlanConfig.Values,
        long: Bool = false,
        number: Int = 1,
        change30: Double? = nil,
        excessIOB: Double? = nil
    ) -> Step {
        guard state == "pending" || state == "held" else { return .wait }
        if now.timeIntervalSince(meal) >= Double(v.expiryHours) * 3600 { return .drop }
        if long {
            return longStep(
                state: state, due: due, now: now, bg: bg, delta: delta, change15: change15, lowOrRescue: lowOrRescue, v,
                number: number, change30: change30, excessIOB: excessIOB
            )
        }
        if state == "held" {
            // Held, not dropped: goes as soon as glucose is back up and has risen 5 or more over fifteen minutes.
            if now >= due, bg >= Double(v.heldReleaseAt), bg >= 70, let change15, change15 >= Double(v.heldRise) { return .release }
            return .wait
        }
        if bg < 70 { return .hold("glucose under 70") }
        if lowOrRescue { return .hold("rescue carbs logged") }
        if now < due { return .wait }
        if bg < Double(v.releaseAt) { return .hold("glucose under \(v.releaseAt)") }
        // Falling is judged over fifteen minutes, so one noisy reading does not hold a portion.
        // With no reading from fifteen minutes ago, the last five minutes decide.
        if (change15 ?? delta) < 0 { return .hold("glucose falling") }
        return .release
    }

    /// A long meal's portion (2026-12-12). Nothing is dropped before the give-up time: a portion
    /// that cannot go waits ("held") and goes when the same line is met again, so a low or rescue
    /// carbs early in the meal do not lose the insulin the late food needs.
    /// - The first portions go at `longReleaseAt` or more while glucose is not lower than 15 minutes ago.
    /// - From portion `longLateFrom` on: `longLateAt` or more and not lower than 15 minutes ago,
    ///   or `longReleaseAt` or more and up `longLateRise30` over 30 minutes.
    /// - Never under 70, never while glucose has fallen `longFallPause` or more in 15 minutes,
    ///   and (only when switched on) not while insulin on board is over what glucose needs by the block.
    /// Rescue carbs do not block on their own: glucose has to be back over the line, which a
    /// rescue's own rebound (median peak 126) does not reach.
    static func longStep(
        state: String,
        due: Date,
        now: Date,
        bg: Double,
        delta: Double,
        change15: Double?,
        lowOrRescue _: Bool,
        _ v: MealPlanConfig.Values,
        number: Int,
        change30: Double?,
        excessIOB: Double?
    ) -> Step {
        func blocked(_ why: String) -> Step { state == "held" ? .wait : .hold(why) }
        if now < due { return .wait }
        if bg < 70 { return blocked("glucose under 70") }
        let trend = change15 ?? delta
        if trend <= -Double(v.longFallPause) { return blocked("glucose falling \(v.longFallPause) or more in 15 min") }
        if number >= v.longLateFrom {
            let high = bg >= Double(v.longLateAt) && trend >= 0
            let climbing = bg >= Double(v.longReleaseAt) && (change30 ?? -1) >= Double(v.longLateRise30)
            if !high, !climbing {
                return blocked("not \(v.longLateAt) and steady, nor \(v.longReleaseAt) and up \(v.longLateRise30) in 30 min")
            }
        } else {
            if bg < Double(v.longReleaseAt) { return blocked("glucose under \(v.longReleaseAt)") }
            if trend < 0 { return blocked("glucose lower than 15 min ago") }
        }
        if v.longIOBBlockTenths > 0, let excessIOB, excessIOB >= Double(v.longIOBBlockTenths) / 10 {
            return blocked("insulin on board \(String(format: "%.1f", excessIOB)) U over what glucose needs")
        }
        return .release
    }

    /// Early release: may the next waiting portion go now, before it is due?
    /// Only when switched on, never after rescue carbs or under the line, and only with a
    /// reading from fifteen minutes ago to judge the climb by.
    /// - Parameter lastRelease: when a portion of any meal was last released.
    static func early(
        meal: Date,
        now: Date,
        bg: Double,
        change15: Double?,
        lowOrRescue: Bool,
        lastRelease: Date?,
        _ v: MealPlanConfig.Values
    ) -> Bool {
        guard v.earlyEnabled, !lowOrRescue, let change15 else { return false }
        guard bg >= Double(v.earlyAt), change15 >= Double(v.earlyRise) else { return false }
        guard now.timeIntervalSince(meal) >= Double(v.earlyAfterMeal) * 60 else { return false }
        if let lastRelease, now.timeIntervalSince(lastRelease) < Double(v.earlyGap) * 60 { return false }
        return true
    }
}

/// Keeps the plan for each labelled meal and applies the release rule every loop.
/// By default it only keeps the record (stage 1): no carbs entered, nothing dosed.
/// A plan marked live (stage 3: the meal was confirmed on the watch with "Enter later portions"
/// switched on) has its released portions handed to `releaseHandler`, which enters them as
/// real carbs. This class never doses; Trio's loop doses for carbs as it always does.
final class MealPlanShadow {
    static let shared = MealPlanShadow()

    private static let storeKey = "MealPlan.shadowState"
    private let lock = NSLock()
    private var plans: [MealPlanRecord] = []
    private var recent: [(at: Date, bg: Double)] = []
    private var lastRescue: Date?
    private var lastLiveRelease: Date?
    /// When a portion of any plan was last released, live or recorded only (spaces early releases).
    private var lastAnyRelease: Date?
    /// Enters one released portion as carbs. Arguments: plan id, portion number, portions in the
    /// plan, grams, grams still pending after this one.
    var releaseHandler: ((String, Int, Int, Double, Double) -> Void)?
    private var last: (bg: Double?, iob: Double?, cob: Double?, carbRatio: Double?, isf: Double?, target: Double?)
        = (nil, nil, nil, nil, nil, nil)

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storeKey),
           let saved = try? JSONDecoder().decode([MealPlanRecord].self, from: data)
        {
            plans = saved
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(plans) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        }
    }

    private func number(_ value: AlgorithmTelemetryJSONValue?) -> Double? {
        switch value {
        case let .double(v): return v
        case let .int(v): return Double(v)
        default: return nil
        }
    }

    private func optional(_ value: Double?) -> AlgorithmTelemetryJSONValue {
        if let value { return .double(value) }
        return .null
    }

    /// Called for every telemetry event. Returns the events to add to the record.
    func note(event: AlgorithmTelemetryEvent) -> [AlgorithmTelemetryEvent] {
        guard MealPlanConfig.enabled else { return [] }
        lock.lock()
        defer { lock.unlock() }
        switch event.kind {
        case .rescueCarbsLogged:
            lastRescue = event.timestamp
            return []
        case .watchAteLabel:
            guard case let .string(size)? = event.payload["size"],
                  case let .string(speed)? = event.payload["speed"]
            else { return [] }
            let v = MealPlanConfig.current
            // Carbs typed on the phone take the place of the size's grams.
            var split = MealPlanPolicy.split(size: size, speed: speed, v)
            var typed = false
            if let grams = number(event.payload["carbs"]), grams > 0 {
                split = MealPlanPolicy.split(counted: grams, speed: speed, v)
                typed = true
            }
            // A meal preset brings its own split and give-up time.
            var preset: MealPreset?
            if case let .string(presetId)? = event.payload["presetId"], let found = MealPresetStore.shared.find(presetId) {
                var portion = "usual"
                if case let .string(given)? = event.payload["portion"] { portion = given }
                // "Use once": the label names the strategy when it is not the default.
                var dosed = found
                if case let .string(letter)? = event.payload["strategy"] { dosed = found.applying(letter) }
                split = MealPlanPolicy.split(preset: dosed, portion: portion, v)
                preset = dosed
                typed = false
            }
            var id = UUID().uuidString
            if case let .string(given)? = event.payload["planId"], !given.isEmpty { id = given }
            let portions = split.later.map {
                MealPlanPortion(grams: $0.grams, due: event.timestamp.addingTimeInterval(Double($0.minutes) * 60), state: "pending")
            }
            if !portions.isEmpty {
                plans.append(MealPlanRecord(
                    id: id, meal: event.timestamp, size: size, speed: speed, portions: portions,
                    preset: preset?.name, expiryHours: preset?.giveUpHours,
                    long: preset?.longMeal == true ? true : nil
                ))
                save()
            }
            var payload: [String: AlgorithmTelemetryJSONValue] = [
                "planId": .string(id),
                "recordOnly": .bool(true),
                "size": .string(size),
                "speed": .string(speed),
                "carbsTyped": .bool(typed),
                "carbsCounted": .double(split.counted),
                "carbsNow": .double(split.now),
                "carbsLater": .double(split.later.reduce(0) { $0 + $1.grams }),
                "portions": .int(split.later.count),
                "portionMinutes": .int(v.portionMinutes),
                "slowNowPercent": .int(v.slowNowPercent),
                "slowExtraPercent": .int(v.slowExtraPercent),
                "releaseAt": .int(v.releaseAt),
                "heldReleaseAt": .int(v.heldReleaseAt),
                "expiryHours": .int(preset?.giveUpHours ?? v.expiryHours),
                "preset": preset.map { AlgorithmTelemetryJSONValue.string($0.name) } ?? .null,
                "presetUses": .int(preset?.uses ?? 0),
                "bg": optional(number(event.payload["bgAtLog"]) ?? last.bg),
                "iob": optional(last.iob),
                "cob": optional(last.cob),
                "carbRatio": optional(last.carbRatio),
                "isf": optional(last.isf),
                "target": optional(last.target)
            ]
            // Carbs counted now over the carb ratio: the carb part only. The bolus calculator's
            // full suggestion (correction, insulin on board, his bolus percentage) is not rebuilt here.
            if let ratio = last.carbRatio, ratio > 0 {
                payload["carbUnitsNow"] = .double((split.now / ratio * 100).rounded() / 100)
            }
            return [AlgorithmTelemetryEvent(kind: .mealPlanShadow, timestamp: event.timestamp, windowId: nil, payload: payload)]
        default:
            return []
        }
    }

    /// Called once per loop. Returns the events to add to the record.
    func note(sample: AlgorithmTelemetryLoopSample) -> [AlgorithmTelemetryEvent] {
        guard MealPlanConfig.enabled else { return [] }
        lock.lock()
        defer { lock.unlock() }
        last = (sample.bg, sample.iob, sample.cob, sample.carbRatio, sample.isf, sample.target)
        guard let bg = sample.bg else { return [] }
        let now = sample.timestamp
        let delta = sample.delta5m ?? 0
        // Change over fifteen minutes: against the reading closest to fifteen minutes ago (12 to 18).
        let before = recent
            .filter { abs(now.timeIntervalSince($0.at) - 900) <= 180 }
            .min { abs(now.timeIntervalSince($0.at) - 900) < abs(now.timeIntervalSince($1.at) - 900) }
        let change15: Double? = before.map { bg - $0.bg }
        // Change over thirty minutes (27 to 33 ago), for a long meal's later portions.
        let before30 = recent
            .filter { abs(now.timeIntervalSince($0.at) - 1800) <= 180 }
            .min { abs(now.timeIntervalSince($0.at) - 1800) < abs(now.timeIntervalSince($1.at) - 1800) }
        let change30: Double? = before30.map { bg - $0.bg }
        recent.append((at: now, bg: bg))
        recent.removeAll { now.timeIntervalSince($0.at) > 36 * 60 }
        guard !plans.isEmpty else { return [] }
        // Insulin on board over what this glucose needs to come back to target (never less than none needed).
        var excessIOB: Double?
        if let iob = sample.iob, let isf = sample.isf, isf > 0, let target = sample.target {
            excessIOB = iob - max(0, (bg - target) / isf)
        }

        let v = MealPlanConfig.current
        let auto = MealPlanConfig.autoEnabled
        var out: [AlgorithmTelemetryEvent] = []
        var enter: [() -> Void] = []
        let general = v
        for p in plans.indices {
            let meal = plans[p].meal
            let rescued = lastRescue.map { $0 > meal } ?? false
            // A preset's meal keeps its own give-up time.
            var v = general
            if let hours = plans[p].expiryHours { v.expiryHours = min(max(hours, 2), 12) }
            let long = plans[p].long == true
            for i in plans[p].portions.indices {
                let portion = plans[p].portions[i]
                let step = MealPlanPolicy.step(
                    state: portion.state, due: portion.due, meal: meal, now: now, bg: bg, delta: delta,
                    change15: change15, lowOrRescue: rescued, v,
                    long: long, number: i + 1, change30: change30, excessIOB: excessIOB
                )
                var action: String
                var reason = ""
                var early = false
                switch step {
                case .wait: action = ""
                case .release: action = "released"
                case .drop: action = "dropped"
                case let .hold(why): action = "held"; reason = why
                }
                // Early release: the first portion still waiting for its time may go now when
                // glucose is high and climbing fast. One per loop, spaced by the gap set.
                if action.isEmpty, portion.state == "pending", now < portion.due,
                   plans[p].portions.firstIndex(where: { $0.state == "pending" }) == i,
                   MealPlanPolicy.early(
                       meal: meal, now: now, bg: bg, change15: change15, lowOrRescue: rescued,
                       lastRelease: lastAnyRelease, v
                   )
                {
                    action = "released"
                    reason = "early: glucose \(Int(bg)), up \(Int(change15 ?? 0)) in 15 min"
                    early = true
                }
                // Optional: rescue carbs cancel what is still to come instead of holding it.
                if v.rescueCancels, rescued, !long, action != "dropped" {
                    action = "dropped"
                    reason = "rescue carbs logged"
                }
                if action.isEmpty { continue }
                let live = auto && plans[p].live == true
                if live, action == "released" {
                    // Real carbs: only on a fresh reading, outside a meal window, and never two
                    // portions within 30 minutes (no burst after the phone was off).
                    let fresh = Date().timeIntervalSince(now) <= 10 * 60
                    // An early release has its own, shorter gap; the others keep 30 minutes.
                    let gap = early ? Double(v.earlyGap) * 60 : 30 * 60
                    let spaced = lastLiveRelease.map { now.timeIntervalSince($0) >= gap } ?? true
                    guard fresh, spaced, !sample.mealWindowActive else { continue }
                    lastLiveRelease = now
                    let planId = plans[p].id
                    let count = plans[p].portions.count
                    let pendingAfter = plans[p].portions.enumerated()
                        .filter { $0.offset != i && ($0.element.state == "pending" || $0.element.state == "held") }
                        .reduce(0.0) { $0 + $1.element.grams }
                    let handler = releaseHandler
                    enter.append { handler?(planId, i + 1, count, portion.grams, pendingAfter) }
                }
                let wasHeld = portion.state == "held"
                plans[p].portions[i].state = action
                if action == "released" { lastAnyRelease = now }
                out.append(AlgorithmTelemetryEvent(kind: .mealPortionShadow, timestamp: now, windowId: nil, payload: [
                    "planId": .string(plans[p].id),
                    "recordOnly": .bool(!(live && action == "released")),
                    "live": .bool(live),
                    "size": .string(plans[p].size),
                    "speed": .string(plans[p].speed),
                    "portion": .int(i + 1),
                    "grams": .double(portion.grams),
                    "action": .string(action),
                    "reason": .string(reason),
                    "early": .bool(early),
                    "wasHeld": .bool(wasHeld),
                    "bg": .double(bg),
                    "delta5m": optional(sample.delta5m),
                    "change15m": optional(change15),
                    "iob": optional(sample.iob),
                    "cob": optional(sample.cob),
                    "minutesAfterMeal": .double((now.timeIntervalSince(meal) / 60).rounded()),
                    "minutesAfterDue": .double((now.timeIntervalSince(portion.due) / 60).rounded())
                ]))
            }
        }
        plans.removeAll { plan in plan.portions.allSatisfy { $0.state == "released" || $0.state == "dropped" } }
        if !out.isEmpty { save() }
        lock.unlock()
        for run in enter { run() }
        lock.lock()
        return out
    }

    /// The label behind this plan was taken back before anything was entered for it.
    func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        plans.removeAll { $0.id == id && $0.live != true }
        save()
    }

    /// Stage 3: the meal behind this plan was confirmed, so its released portions are real carbs.
    func markLive(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let p = plans.firstIndex(where: { $0.id == id }) else { return }
        plans[p].live = true
        save()
    }

    /// Portions still to come: how many, their grams, and how many of them would be entered for real.
    func pending() -> (portions: Int, grams: Double, live: Int) {
        lock.lock()
        defer { lock.unlock() }
        let auto = MealPlanConfig.autoEnabled
        var count = 0
        var grams = 0.0
        var live = 0
        for plan in plans {
            for portion in plan.portions where portion.state == "pending" || portion.state == "held" {
                count += 1
                grams += portion.grams
                if auto, plan.live == true { live += 1 }
            }
        }
        return (count, grams, live)
    }

    /// Cancels everything still to come. Returns the event to add to the record, if anything was pending.
    func cancelPending(source: String) -> AlgorithmTelemetryEvent? {
        lock.lock()
        defer { lock.unlock() }
        var count = 0
        var grams = 0.0
        for p in plans.indices {
            for i in plans[p].portions.indices
                where plans[p].portions[i].state == "pending" || plans[p].portions[i].state == "held"
            {
                count += 1
                grams += plans[p].portions[i].grams
                plans[p].portions[i].state = "dropped"
            }
        }
        plans.removeAll()
        save()
        guard count > 0 else { return nil }
        return AlgorithmTelemetryEvent(kind: .mealPlanCancelled, timestamp: Date(), windowId: nil, payload: [
            "portions": .int(count),
            "grams": .double(grams),
            "source": .string(source)
        ])
    }
}


// MARK: - Held meal bolus

/// A meal bolus he approved that waits for glucose to rise before it is given, so the insulin
/// does not get ahead of a slow meal (2026-12-05: 3.5 U at 97 and flat, 48 mg/dL 77 minutes later).
/// Off unless switched on by hand. Never more than he approved; less when less is needed.
// MARK: - Low guards (2026-12-10)

/// Three rules against the lows that follow a bolus, from the night of 2026-12-10: a 3.9 U cake
/// bolus was recommended at 97 and falling 14 per 5 minutes, with 2.4 U on board and 35 g of
/// pasta counted as still to come that the glucose trace said was not arriving.
///
///  1. Stale carbs at bolus time: carbs on board from earlier meals count for less in the
///     recommendation when glucose has been falling through them.
///  2. Falling into a meal: the dose step's "Hold bolus until rising" switch comes on by
///     itself, for part of the bolus; he can flip it off or to all of it there (the held meal
///     bolus does the waiting and the giving).
///  3. Old carbs written off: after a reading under the line, or rescue carbs, carb entries
///     older than a few hours stop counting for the loop. They stay in History.
///
/// Each has its own switch and its own numbers, all his to set. "Record only" leaves every
/// dose as it was and writes down what each rule would have done. Replayed against his own
/// record before being built (OpenDose docs/results/low_rules_replay_2026-12-10.md): an
/// estimate, not a trial. All three only ever reduce or delay insulin.
enum LowGuardConfig {
    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        (UserDefaults.standard.object(forKey: key) as? Bool) ?? fallback
    }

    private static func number(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        min(max((UserDefaults.standard.object(forKey: key) as? Int) ?? fallback, range.lowerBound), range.upperBound)
    }

    static let recordOnlyKey = "LowGuard.recordOnly"
    static var recordOnly: Bool { flag(recordOnlyKey, false) }

    // Rule 1
    static let staleKey = "LowGuard.stale"
    static var stale: Bool { flag(staleKey, true) }
    static let staleMinCarbsKey = "LowGuard.staleMinCarbs"
    static let staleMinCarbsDefault = 10
    static var staleMinCarbs: Int { number(staleMinCarbsKey, staleMinCarbsDefault, 5 ... 40) }
    static let staleFall30Key = "LowGuard.staleFall30"
    static let staleFall30Default = 10
    static var staleFall30: Int { number(staleFall30Key, staleFall30Default, 5 ... 40) }
    /// How much of the earlier carbs still counts. The replay at 0% made two highs out of three
    /// firings (204 and 194); at 50% the same lows were avoided with peaks of 180, 181 and 128.
    static let staleCountedKey = "LowGuard.staleCountedPercent"
    static let staleCountedDefault = 50
    static var staleCounted: Int { number(staleCountedKey, staleCountedDefault, 0 ... 100) }

    // Rule 2
    static let fallingKey = "LowGuard.falling"
    static var falling: Bool { flag(fallingKey, true) }
    static let fallingFall15Key = "LowGuard.fallingFall15"
    static let fallingFall15Default = 15
    static var fallingFall15: Int { number(fallingFall15Key, fallingFall15Default, 5 ... 40) }
    static let fallingIOBTenthsKey = "LowGuard.fallingIOBTenths"
    static let fallingIOBTenthsDefault = 10
    static var fallingIOBTenths: Int { number(fallingIOBTenthsKey, fallingIOBTenthsDefault, 0 ... 50) }
    static let fallingHeldKey = "LowGuard.fallingHeldPercent"
    static let fallingHeldDefault = 50
    static var fallingHeld: Int { number(fallingHeldKey, fallingHeldDefault, 25 ... 75) }

    // Rule 3
    static let writeOffKey = "LowGuard.writeOff"
    static var writeOff: Bool { flag(writeOffKey, true) }
    static let writeOffHoursKey = "LowGuard.writeOffHours"
    static let writeOffHoursDefault = 3
    static var writeOffHours: Int { number(writeOffHoursKey, writeOffHoursDefault, 2 ... 5) }
    static let writeOffBelowKey = "LowGuard.writeOffBelow"
    static let writeOffBelowDefault = 70
    static var writeOffBelow: Int { number(writeOffBelowKey, writeOffBelowDefault, 60 ... 90) }
}

enum LowGuard {
    /// Rule 1 fired: the earlier carbs, the fall, and the insulin the recommendation leaves out.
    struct Stale: Equatable {
        var staleCarbs: Double
        var fall30: Double
        var countedPercent: Int
        var units: Double
    }

    /// Rule 2 fired: the fall, the insulin on board, and the share of the bolus to hold.
    struct Falling: Equatable {
        var fall15: Double
        var iob: Double
        var heldPercent: Int
    }

    /// Rule 1. `cob` is what was on board before this entry; `fall30` the change in glucose over
    /// the last half hour (nil when not known: the rule then stays out of it).
    static func stale(cob: Double, newCarbs: Double, fall30: Double?, carbRatio: Double, fraction: Double) -> Stale? {
        guard LowGuardConfig.stale, newCarbs > 0, carbRatio > 0, let fall30,
              cob >= Double(LowGuardConfig.staleMinCarbs), fall30 <= -Double(LowGuardConfig.staleFall30) else { return nil }
        let counted = LowGuardConfig.staleCounted
        let units = cob * (1 - Double(counted) / 100) / carbRatio * (fraction > 0 ? fraction : 1)
        guard units > 0 else { return nil }
        return Stale(staleCarbs: cob, fall30: fall30, countedPercent: counted, units: units)
    }

    /// Rule 2. `fall15` is the change in glucose over about the last 15 minutes.
    static func falling(fall15: Double, iob: Double) -> Falling? {
        guard LowGuardConfig.falling, fall15 <= -Double(LowGuardConfig.fallingFall15),
              iob >= Double(LowGuardConfig.fallingIOBTenths) / 10 else { return nil }
        return Falling(fall15: fall15, iob: iob, heldPercent: LowGuardConfig.fallingHeld)
    }

    /// One line in the record for a rule that acted, or would have.
    static func log(rule: String, live: Bool, _ more: [String: AlgorithmTelemetryJSONValue], at: Date = Date()) {
        var payload: [String: AlgorithmTelemetryJSONValue] = ["rule": .string(rule), "live": .bool(live)]
        for (k, v) in more { payload[k] = v }
        TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(
            AlgorithmTelemetryEvent(kind: .lowGuard, timestamp: at, windowId: nil, payload: payload)
        )
    }

    private static let cutoffKey = "LowGuard.writeOffCutoff"
    private static let lock = NSLock()
    private static var queued: [AlgorithmTelemetryEvent] = []

    /// Events noted while the loop's carbs were being put together, for the telemetry manager to write.
    static func drainEvents() -> [AlgorithmTelemetryEvent] {
        lock.lock()
        defer { lock.unlock() }
        let events = queued
        queued = []
        return events
    }

    /// Rule 3. Call inside `context.perform`, each time the loop's carbs are put together.
    /// A fresh reading under the line, or rescue carbs in the last 20 minutes, moves the
    /// cut-off to "now minus the hours set"; it only ever moves forward. Returns the cut-off
    /// when the rule is on and not record-only: carb entries at or before it are left out of
    /// what the loop is given.
    static func writeOffCutoff(context: NSManagedObjectContext, now: Date = Date()) -> Date? {
        guard LowGuardConfig.writeOff else { return nil }
        let live = !LowGuardConfig.recordOnly
        let stored = UserDefaults.standard.object(forKey: cutoffKey) as? Date

        var reason: String?
        var glucoseNow: Double?
        let glucoseRequest = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
        glucoseRequest.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        glucoseRequest.fetchLimit = 1
        if let latest = (try? context.fetch(glucoseRequest))?.first, let date = latest.date,
           now.timeIntervalSince(date) < 12 * 60
        {
            glucoseNow = Double(latest.glucose)
            if Int(latest.glucose) < LowGuardConfig.writeOffBelow { reason = "glucose under the line" }
        }
        if reason == nil {
            let rescueRequest = NSFetchRequest<CarbEntryStored>(entityName: "CarbEntryStored")
            rescueRequest.predicate = NSPredicate(
                format: "date >= %@ AND date <= %@ AND isRescueCarbs == YES",
                now.addingTimeInterval(-20 * 60) as NSDate, now as NSDate
            )
            rescueRequest.fetchLimit = 1
            if let rows = try? context.fetch(rescueRequest), !rows.isEmpty { reason = "rescue carbs" }
        }

        var cutoff = stored
        // Unified meal plan: while a plan still has later carbs to come, or a Long meal is running,
        // its older carbs are not written off after a low (nothing is forgotten). An earlier cut-off stays.
        if PlanConfig.enabled, PlanEngine.sparesWriteOff(PlanStore.shared.snapshot, at: now) { reason = nil }
        if let reason {
            let wanted = now.addingTimeInterval(-Double(LowGuardConfig.writeOffHours) * 3600)
            if stored == nil || wanted > stored! {
                // What this step writes off: meal carbs of the last 6 hours, newly behind the cut-off.
                let from = max(stored ?? .distantPast, now.addingTimeInterval(-6 * 3600))
                let carbRequest = NSFetchRequest<CarbEntryStored>(entityName: "CarbEntryStored")
                carbRequest.predicate = NSPredicate(
                    format: "date > %@ AND date <= %@ AND isFPU == NO AND isRescueCarbs == NO",
                    from as NSDate, wanted as NSDate
                )
                let rows = (try? context.fetch(carbRequest)) ?? []
                let grams = rows.reduce(0.0) { $0 + Double($1.carbs) }
                if grams > 0 {
                    var more: [String: AlgorithmTelemetryJSONValue] = [
                        "reason": .string(reason), "gramsWrittenOff": .double(grams), "entries": .double(Double(rows.count)),
                        "hours": .double(Double(LowGuardConfig.writeOffHours))
                    ]
                    if let glucoseNow { more["bg"] = .double(glucoseNow) }
                    more["rule"] = .string("writeOff")
                    more["live"] = .bool(live)
                    lock.lock()
                    queued.append(AlgorithmTelemetryEvent(kind: .lowGuard, timestamp: now, windowId: nil, payload: more))
                    lock.unlock()
                }
                cutoff = wanted
                UserDefaults.standard.set(wanted, forKey: cutoffKey)
            }
        }
        return live ? cutoff : nil
    }
}

/// Staged meal bolus hold (2026-12-12; it replaces the single-release held meal bolus).
/// A meal bolus he approves is not given at once. It waits in two parts:
/// - the first part goes when glucose is rising (fast: at or over a floor and up N in 15 minutes
///   with the last reading up; or slowly: well over where it started and not lower than 15 minutes ago);
/// - the second part goes only if the meal then climbs to its own line within a set time.
///   If the food never shows up that strongly, it is never given.
/// Nothing is dropped after a low or rescue carbs: what is held pauses and goes once glucose is
/// back over the resume line. Only the expiry (and Cancel) ends it.
/// Every number is a setting. The keys are new ("StagedHold."), so nothing carries over from the old hold.
enum HeldBolusConfig {
    private static var d: UserDefaults { UserDefaults.standard }
    private static func flag(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }
    private static func number(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Double {
        let stored = d.object(forKey: key) as? Int ?? fallback
        return Double(min(max(stored, range.lowerBound), range.upperBound))
    }

    static let enabledKey = "StagedHold.enabled"
    /// On unless switched off.
    static var enabled: Bool { flag(enabledKey, true) }

    // When the switch comes on by itself on the bolus screen.
    static let armUnderKey = "StagedHold.armUnder"
    static var armUnder: Bool { flag(armUnderKey, true) }
    static let armUnderBGKey = "StagedHold.armUnderBG"
    static let armUnderBGDefault = 120
    static var armUnderBG: Double { number(armUnderBGKey, armUnderBGDefault, 80 ... 200) }
    /// A meal tagged slow while glucose is not rising (what the old hold did).
    static let preselectKey = "StagedHold.armSlow"
    static var preselect: Bool { flag(preselectKey, true) }
    /// Low guard rule 2 (falling with insulin on board) also puts the switch on; its numbers are in Low Guards.
    static let armFallingKey = "StagedHold.armFalling"
    static var armFalling: Bool { flag(armFallingKey, true) }
    /// A meal bolus confirmed on the watch is held by the same rule (the watch has no switch for it).
    static let onWatchKey = "StagedHold.onWatch"
    static var onWatch: Bool { flag(onWatchKey, true) }
    /// Say on the watch and the phone when a held part is given. Off unless switched on: he
    /// approved the dose already (2026-12-12). A part that could NOT be given is always said.
    static let noticeKey = "StagedHold.notice"
    static var notice: Bool { flag(noticeKey, false) }
    /// The eight-week comparison: the switch comes on by itself on odd dates only.
    static let testAlternateKey = "StagedHold.testAlternate"
    static var testAlternate: Bool { flag(testAlternateKey, false) }

    // First part.
    static let firstPercentKey = "StagedHold.firstPercent"
    static let firstPercentDefault = 50
    static var firstPercent: Double { number(firstPercentKey, firstPercentDefault, 25 ... 75) }
    static let floorKey = "StagedHold.firstFloor"
    static let floorDefault = 120
    static var floor: Double { number(floorKey, floorDefault, 90 ... 180) }
    /// Rising: up at least this much over fifteen minutes, with the last reading up too.
    /// (2026-12-12, owner: "10 points in 15 minutes either direction is noise.")
    static let rise15Key = "StagedHold.rise15"
    static let rise15Default = 25
    static var rise15: Double { number(rise15Key, rise15Default, 3 ... 40) }
    /// The slow way in: a meal that climbs without ever rising that fast.
    static let slowRouteKey = "StagedHold.slowRoute"
    static var slowRoute: Bool { flag(slowRouteKey, true) }
    static let slowOverKey = "StagedHold.slowOver"
    static let slowOverDefault = 30
    static var slowOver: Double { number(slowOverKey, slowOverDefault, 10 ... 60) }
    static let slowFloorKey = "StagedHold.slowFloor"
    static let slowFloorDefault = 130
    static var slowFloor: Double { number(slowFloorKey, slowFloorDefault, 100 ... 180) }

    /// Automatic boluses are off only while the first part waits, and come back at this glucose anyway.
    static let smbResumeAtKey = "StagedHold.smbResumeAt"
    static let smbResumeAtDefault = 150
    static var smbResumeAt: Double { number(smbResumeAtKey, smbResumeAtDefault, 120 ... 250) }

    // Second part.
    /// "both": over the start by `secondOver` and at least `secondFloor`; "over" or "level": that one alone.
    static let secondModeKey = "StagedHold.secondMode"
    static var secondMode: String {
        let stored = d.string(forKey: secondModeKey) ?? "both"
        return ["both", "over", "level"].contains(stored) ? stored : "both"
    }
    static let secondOverKey = "StagedHold.secondOver"
    static let secondOverDefault = 30
    static var secondOver: Double { number(secondOverKey, secondOverDefault, 10 ... 80) }
    static let secondFloorKey = "StagedHold.secondFloor"
    static let secondFloorDefault = 140
    static var secondFloor: Double { number(secondFloorKey, secondFloorDefault, 110 ... 200) }
    /// Minutes that must pass after the first part. 0: it may go on the same reading.
    static let secondGapKey = "StagedHold.secondGap"
    static let secondGapDefault = 0
    static var secondGap: Double { number(secondGapKey, secondGapDefault, 0 ... 30) }
    /// Minutes after the bolus was approved in which the second part can still be earned.
    /// After a low or rescue carbs this limit does not apply (nothing is dropped): the expiry does.
    static let secondWindowKey = "StagedHold.secondWindow"
    static let secondWindowDefault = 90
    static var secondWindow: Double { number(secondWindowKey, secondWindowDefault, 30 ... 180) }

    // After a reading under 70 or rescue carbs.
    static let pauseMinutesKey = "StagedHold.pauseMinutes"
    static let pauseMinutesDefault = 30
    static var pauseMinutes: Double { number(pauseMinutesKey, pauseMinutesDefault, 0 ... 90) }
    static let resumeAtKey = "StagedHold.resumeAt"
    static let resumeAtDefault = 140
    static var resumeAt: Double { number(resumeAtKey, resumeAtDefault, 100 ... 200) }

    /// What is still held is dropped when it has not been given by then.
    static let expiryMinutesKey = "StagedHold.expiryMinutes"
    static let expiryMinutesDefault = 120
    static var expiryMinutes: Double { number(expiryMinutesKey, expiryMinutesDefault, 30 ... 240) }
    static let expirySlowMinutesKey = "StagedHold.expirySlowMinutes"
    static let expirySlowMinutesDefault = 180
    static var expirySlowMinutes: Double { number(expirySlowMinutesKey, expirySlowMinutesDefault, 60 ... 360) }
    /// Smaller amounts are not worth a bolus: it keeps waiting.
    static let leastUnits = 0.1

    /// The first part's floor. (The old hold's line also depended on where glucose started; this one does not.)
    static func line(startBG _: Double) -> Double { floor }

    /// Glucose the second part needs.
    static func secondLine(startBG: Double) -> Double {
        switch secondMode {
        case "over": return startBG + secondOver
        case "level": return secondFloor
        default: return max(startBG + secondOver, secondFloor)
        }
    }

    /// The comparison is running and today is an "off" day.
    static func offDay(_ date: Date = Date()) -> Bool {
        testAlternate && Calendar.current.component(.day, from: date) % 2 == 0
    }

    /// Why the switch comes on by itself for this meal, or nil. `change15` is the change in glucose
    /// over about the last fifteen minutes. Does not look at the odd and even dates.
    static func armReason(bg: Double, change15: Double, iob: Double, slow: Bool) -> String? {
        guard enabled, bg > 0 else { return nil }
        if armUnder, bg < armUnderBG { return "glucose is under \(Int(armUnderBG))" }
        if preselect, slow, change15 <= 0 { return "it is a slow meal and glucose is not rising" }
        if armFalling, !LowGuardConfig.recordOnly, let falling = LowGuard.falling(fall15: change15, iob: iob) {
            return "glucose is falling \(Int(-falling.fall15)) in 15 min with \(String(format: "%.1f", falling.iob)) U on board"
        }
        return nil
    }

    /// The rule in a sentence, for the bolus screen and the banner.
    static func rule(startBG: Double, staged: Bool) -> String {
        let first = "glucose is \(Int(floor)) or more and has risen \(Int(rise15)) in 15 minutes"
            + (slowRoute ? ", or is \(Int(max(startBG + slowOver, slowFloor))) or more and not falling" : "")
        guard staged else { return "All of it is given when \(first)." }
        return "The first \(Int(firstPercent))% is given when \(first). The rest only if glucose reaches \(Int(secondLine(startBG: startBG))) and is still rising within \(Int(secondWindow)) minutes."
    }
}

final class HeldBolusStore {
    static let shared = HeldBolusStore()

    struct Held: Codable, Equatable {
        var id: String
        var at: Date
        var startBG: Double
        var meal: String
        /// Units of the first part still to give (0 once it has gone or been passed over).
        var first: Double
        /// Units of the second part still to give.
        var second: Double
        var firstGivenAt: Date?
        /// Set by a reading under 70 or rescue carbs: nothing goes before then.
        var pausedUntil: Date?
        /// A low or rescue carbs came after it was held: glucose must be back over the resume line.
        var afterLow: Bool
        /// A slow meal: the longer expiry applies.
        var slow: Bool
        /// Why the switch was on.
        var why: String
        /// Which part a release is giving: "first", "second" or "all". Empty while waiting.
        var part: String = ""

        /// Everything still held.
        var units: Double { ((first + second) * 100).rounded() / 100 }

        /// What it is waiting for, for the banner on the main screen.
        var bannerText: String {
            let floor = Int(HeldBolusConfig.floor)
            let secondLine = Int(HeldBolusConfig.secondLine(startBG: startBG))
            if let until = pausedUntil, Date() < until {
                return "Paused after a low or rescue carbs. Nothing is dropped: it goes on once glucose is back over \(Int(HeldBolusConfig.resumeAt)) and rising."
            }
            if first > 0, second > 0 {
                return "First \(String(format: "%.2f", first)) U when glucose is rising at \(floor) or more; the rest only at \(secondLine). No automatic boluses until the first part goes."
            }
            if first > 0 {
                return "Given when glucose is rising at \(floor) or more. No automatic boluses until then."
            }
            return "Second part: only if glucose reaches \(secondLine) and is rising. Automatic boluses are back on."
        }
    }

    private static let storeKey = "StagedHold.current"
    private let lock = NSLock()
    private var recent: [(at: Date, bg: Double)] = []
    private var lastWaitReason = ""
    private var lastIOB: Double?

    /// The newest reading the loop reported, with its change over fifteen minutes and the insulin
    /// on board then. For the watch, which has no bolus screen to read these from.
    func latest() -> (bg: Double, change15: Double?, iob: Double?, at: Date)? {
        lock.lock()
        defer { lock.unlock() }
        guard let last = recent.last else { return nil }
        let before = recent
            .filter { abs(last.at.timeIntervalSince($0.at) - 900) <= 180 }
            .min { abs(last.at.timeIntervalSince($0.at) - 900) < abs(last.at.timeIntervalSince($1.at) - 900) }
        return (last.bg, before.map { last.bg - $0.bg }, lastIOB, last.at)
    }

    /// Gives the bolus: (what is held, units to give now). Set by the Garmin manager, which has the pump.
    var releaseHandler: ((Held, Double) -> Void)?
    /// True while a low alert is running. Unknown counts as running: nothing is given.
    var lowAlertProvider: (() -> Bool)?

    private(set) var current: Held?
    /// No automatic boluses: the first part is still waiting and glucose is under the line that
    /// brings them back. Read by the loop.
    private(set) var holdsAutomaticBoluses = false

    private init() {
        // What the old single-release hold left behind is not carried over.
        UserDefaults.standard.removeObject(forKey: "HeldBolus.current")
        if let data = UserDefaults.standard.data(forKey: Self.storeKey) {
            current = try? JSONDecoder().decode(Held.self, from: data)
        }
        holdsAutomaticBoluses = current.map { $0.first > 0 } ?? false
    }

    private func save() {
        if let current, let data = try? JSONEncoder().encode(current) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.storeKey)
        }
        if current == nil || (current?.first ?? 0) <= 0 { holdsAutomaticBoluses = false }
    }

    private func event(_ action: String, _ held: Held, at: Date, _ more: [String: AlgorithmTelemetryJSONValue] = [:])
        -> AlgorithmTelemetryEvent
    {
        var payload: [String: AlgorithmTelemetryJSONValue] = [
            "id": .string(held.id),
            "action": .string(action),
            "units": .double(held.units),
            "first": .double(held.first),
            "second": .double(held.second),
            "startBG": .double(held.startBG),
            "line": .double(HeldBolusConfig.line(startBG: held.startBG)),
            "secondLine": .double(HeldBolusConfig.secondLine(startBG: held.startBG)),
            "meal": .string(held.meal),
            "why": .string(held.why),
            "staged": .bool(true),
            "minutesHeld": .double((at.timeIntervalSince(held.at) / 60).rounded())
        ]
        for (k, v) in more { payload[k] = v }
        return AlgorithmTelemetryEvent(kind: .heldBolus, timestamp: at, windowId: nil, payload: payload)
    }

    /// Holds a bolus he has just approved. One at a time: a new one replaces what was held.
    /// `staged` false holds it as one part (all given on the first part's rule).
    func hold(units: Double, startBG: Double, meal: String, staged: Bool = true, slow: Bool = false, why: String = "")
        -> [AlgorithmTelemetryEvent]
    {
        lock.lock()
        defer { lock.unlock() }
        var out: [AlgorithmTelemetryEvent] = []
        let now = Date()
        if let old = current { out.append(event("dropped", old, at: now, ["reason": .string("replaced by a new one")])) }
        var first = units
        var second = 0.0
        if staged {
            first = (units * HeldBolusConfig.firstPercent / 100 * 20).rounded() / 20
            second = ((units - first) * 20).rounded() / 20
            // Too small to split: one part.
            if first < HeldBolusConfig.leastUnits || second < HeldBolusConfig.leastUnits {
                first = units
                second = 0
            }
        }
        let held = Held(
            id: UUID().uuidString, at: now, startBG: startBG, meal: meal, first: first, second: second,
            firstGivenAt: nil, pausedUntil: nil, afterLow: false, slow: slow, why: why
        )
        current = held
        holdsAutomaticBoluses = true
        lastWaitReason = ""
        save()
        out.append(event("held", held, at: now, ["parts": .double(second > 0 ? 2 : 1)]))
        return out
    }

    /// For the record on a meal bolus that was not held although a reason to hold it applied:
    /// an "off" day of the comparison, or he switched it off for this meal.
    func notHeld(units: Double, startBG: Double, meal: String, why: String, because: String) -> AlgorithmTelemetryEvent {
        AlgorithmTelemetryEvent(kind: .heldBolus, timestamp: Date(), windowId: nil, payload: [
            "action": .string("notHeld"), "units": .double(units), "startBG": .double(startBG), "meal": .string(meal),
            "why": .string(why), "reason": .string(because), "staged": .bool(true)
        ])
    }

    /// Cancelled by hand. Nothing more is given.
    func cancel(source: String) -> AlgorithmTelemetryEvent? {
        lock.lock()
        defer { lock.unlock() }
        guard let held = current else { return nil }
        current = nil
        save()
        return event("cancelled", held, at: Date(), ["source": .string(source)])
    }

    /// Rescue carbs pause the wait; they do not end it. The food he bolused for is often still
    /// to come after the low (2026-12-12, owner: "So many times I go low before the rest absorbs").
    func note(event incoming: AlgorithmTelemetryEvent) -> [AlgorithmTelemetryEvent] {
        guard incoming.kind == .rescueCarbsLogged else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard var held = current, incoming.timestamp >= held.at else { return [] }
        let until = incoming.timestamp.addingTimeInterval(HeldBolusConfig.pauseMinutes * 60)
        held.pausedUntil = max(held.pausedUntil ?? until, until)
        held.afterLow = true
        current = held
        lastWaitReason = ""
        save()
        return [event("paused", held, at: incoming.timestamp, [
            "reason": .string("rescue carbs logged"), "minutes": .double(HeldBolusConfig.pauseMinutes)
        ])]
    }

    /// Why the first part is still waiting, or nil when it may be given. Pure, so it can be replayed.
    static func waitReason(
        startBG: Double, bg: Double, delta: Double, change15: Double?, lowAlert: Bool, afterLow: Bool = false
    ) -> String? {
        if lowAlert { return "low alert" }
        if afterLow, bg < HeldBolusConfig.resumeAt { return "glucose under \(Int(HeldBolusConfig.resumeAt)) after a low or rescue carbs" }
        guard let change15 else { return "no reading from 15 minutes ago" }
        if bg >= HeldBolusConfig.floor, delta > 0, change15 >= HeldBolusConfig.rise15 { return nil }
        if HeldBolusConfig.slowRoute, bg >= max(startBG + HeldBolusConfig.slowOver, HeldBolusConfig.slowFloor), change15 >= 0 {
            return nil
        }
        if bg < HeldBolusConfig.floor { return "glucose under \(Int(HeldBolusConfig.floor))" }
        return "not rising \(Int(HeldBolusConfig.rise15)) in 15 min"
    }

    /// Why the second part is still waiting, or nil when it may be given.
    static func secondWaitReason(
        startBG: Double, bg: Double, delta: Double, minutesSinceFirst: Double, lowAlert: Bool, afterLow: Bool
    ) -> String? {
        if lowAlert { return "low alert" }
        if afterLow, bg < HeldBolusConfig.resumeAt { return "glucose under \(Int(HeldBolusConfig.resumeAt)) after a low or rescue carbs" }
        if minutesSinceFirst < HeldBolusConfig.secondGap { return "\(Int(HeldBolusConfig.secondGap)) minutes after the first part not yet up" }
        let line = HeldBolusConfig.secondLine(startBG: startBG)
        if bg < line { return "second part: glucose under \(Int(line))" }
        if delta <= 0 { return "second part: last reading not up" }
        return nil
    }

    /// What is needed now by the loop's own numbers: carbs on board over the carb ratio, plus the
    /// correction to target, less insulin on board. Never negative. (Rescue carbs are not in the
    /// loop's carbs on board, so they never add to this.)
    static func needed(bg: Double, iob: Double?, cob: Double?, carbRatio: Double?, isf: Double?, target: Double?) -> Double? {
        guard let carbRatio, carbRatio > 0, let isf, isf > 0, let target, let iob else { return nil }
        return max(0, (cob ?? 0) / carbRatio + (bg - target) / isf - iob)
    }

    /// Called once per loop.
    func note(sample: AlgorithmTelemetryLoopSample) -> [AlgorithmTelemetryEvent] {
        // Without the pump side wired up nothing can be given, so nothing is decided.
        guard releaseHandler != nil else { return [] }
        let lowAlert = lowAlertProvider?() ?? true
        lock.lock()
        defer { lock.unlock() }
        guard let bg = sample.bg else { return [] }
        let now = sample.timestamp
        let before = recent
            .filter { abs(now.timeIntervalSince($0.at) - 900) <= 180 }
            .min { abs(now.timeIntervalSince($0.at) - 900) < abs(now.timeIntervalSince($1.at) - 900) }
        let change15: Double? = before.map { bg - $0.bg }
        recent.append((at: now, bg: bg))
        recent.removeAll { now.timeIntervalSince($0.at) > 30 * 60 }
        lastIOB = sample.iob
        guard var held = current else {
            holdsAutomaticBoluses = false
            return []
        }

        if !HeldBolusConfig.enabled {
            current = nil
            save()
            return [event("dropped", held, at: now, ["reason": .string("switched off")])]
        }
        let expiry = held.slow ? HeldBolusConfig.expirySlowMinutes : HeldBolusConfig.expiryMinutes
        if now.timeIntervalSince(held.at) > expiry * 60 {
            current = nil
            save()
            return [event("dropped", held, at: now, ["reason": .string("not given in \(Int(expiry)) minutes"), "bg": .double(bg)])]
        }
        // Automatic boluses: off only while the first part waits under the line that brings them back.
        holdsAutomaticBoluses = held.first > 0 && bg < HeldBolusConfig.smbResumeAt
        // Only on a fresh reading.
        guard Date().timeIntervalSince(now) <= 10 * 60 else { return [] }

        var out: [AlgorithmTelemetryEvent] = []
        // A reading under 70 pauses it, as rescue carbs do.
        if bg < 70 {
            let until = now.addingTimeInterval(HeldBolusConfig.pauseMinutes * 60)
            let fresh = !held.afterLow
            held.pausedUntil = max(held.pausedUntil ?? until, until)
            held.afterLow = true
            current = held
            save()
            if fresh {
                lastWaitReason = "glucose under 70"
                out.append(event("paused", held, at: now, ["reason": .string("glucose under 70"), "bg": .double(bg)]))
            }
            return out
        }
        // The second part has to be earned within its time, unless a low or rescue carbs got in the way.
        if held.first <= 0, held.second > 0, !held.afterLow,
           now.timeIntervalSince(held.at) > HeldBolusConfig.secondWindow * 60
        {
            current = nil
            save()
            return [event("dropped", held, at: now, [
                "reason": .string("second part not earned: glucose did not reach \(Int(HeldBolusConfig.secondLine(startBG: held.startBG))) rising within \(Int(HeldBolusConfig.secondWindow)) minutes"),
                "bg": .double(bg)
            ])]
        }

        var why: String?
        if let until = held.pausedUntil, now < until {
            why = "paused after a low or rescue carbs"
        } else if held.first > 0 {
            why = Self.waitReason(
                startBG: held.startBG, bg: bg, delta: sample.delta5m ?? 0, change15: change15, lowAlert: lowAlert,
                afterLow: held.afterLow
            )
        } else {
            let since = held.firstGivenAt.map { now.timeIntervalSince($0) / 60 } ?? 999
            why = Self.secondWaitReason(
                startBG: held.startBG, bg: bg, delta: sample.delta5m ?? 0, minutesSinceFirst: since, lowAlert: lowAlert,
                afterLow: held.afterLow
            )
        }
        let firstPart = held.first > 0
        let part = firstPart ? held.first : held.second
        var give = 0.0
        if why == nil {
            let need = Self.needed(
                bg: bg, iob: sample.iob, cob: sample.cob, carbRatio: sample.carbRatio, isf: sample.isf, target: sample.target
            )
            if let need {
                give = (min(part, need) * 20).rounded(.down) / 20
                if give < HeldBolusConfig.leastUnits { why = "nothing needed yet" }
            } else {
                why = "no ratio, sensitivity or insulin on board to work with"
            }
        }
        if let why {
            // One line per change of reason, not one per loop.
            guard why != lastWaitReason else { return [] }
            lastWaitReason = why
            return [event("waiting", held, at: now, ["reason": .string(why), "bg": .double(bg)])]
        }
        // Given. What the loop's numbers did not call for in this part is not carried forward.
        var given = held
        given.part = firstPart ? (held.second > 0 ? "first" : "all") : "second"
        if firstPart {
            held.first = 0
            held.firstGivenAt = now
        } else {
            held.second = 0
        }
        lastWaitReason = ""
        current = held.second > 0 ? held : nil
        save()
        let handler = releaseHandler
        DispatchQueue.main.async { handler?(given, give) }
        return [event("released", given, at: now, [
            "part": .string(given.part),
            "give": .double(give),
            "bg": .double(bg),
            "stillHeld": .double(current?.units ?? 0),
            "change15m": change15.map { AlgorithmTelemetryJSONValue.double($0) } ?? .null,
            "iob": sample.iob.map { AlgorithmTelemetryJSONValue.double($0) } ?? .null,
            "cob": sample.cob.map { AlgorithmTelemetryJSONValue.double($0) } ?? .null
        ])]
    }
}

// MARK: - What I ate: names for meals, shared with Z-Score

/// What one meal was, or why it has no name. Keyed by the minute of the meal's first carb entry,
/// the same key Z-Score uses, so a name given in either place shows in both.
struct AteMark: Codable, Equatable {
    /// The name, when it has one.
    var n: String?
    /// "hidden" (not a meal), "forgot" (stop asking) or "none" (a name taken back).
    var s: String?
    /// When it was set, in milliseconds: the newer of two marks for a meal stands.
    var t: Double
}

final class AteNames {
    static let shared = AteNames()

    private static let mineKey = "AteNames.mine"
    private static let theirsKey = "AteNames.theirs"
    private static let pendingKey = "AteNames.pending"
    private let lock = NSLock()
    /// Set on this phone, and what Z-Score last sent.
    private var mine: [String: AteMark]
    private var theirs: [String: AteMark]

    private static func read(_ key: String) -> [String: AteMark] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: AteMark].self, from: data) else { return [:] }
        return map
    }

    private init() {
        mine = Self.read(Self.mineKey)
        theirs = Self.read(Self.theirsKey)
    }

    static func key(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / 60).rounded()) }

    private func text(_ map: [String: AteMark]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(map)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Names a meal, or marks it as not a meal or not remembered. `name` nil with `state` "none" takes a name back.
    func mark(key: Int, name: String?, state: String?) {
        lock.lock()
        defer { lock.unlock() }
        mine[String(key)] = AteMark(n: name, s: state, t: Date().timeIntervalSince1970 * 1000)
        // Three weeks is kept: older meals are no longer asked about anywhere.
        let oldest = Self.key(Date().addingTimeInterval(-21 * 86400))
        mine = mine.filter { (Int($0.key) ?? 0) >= oldest }
        UserDefaults.standard.set(try? JSONEncoder().encode(mine), forKey: Self.mineKey)
        UserDefaults.standard.set(true, forKey: Self.pendingKey)
    }

    /// The mark that stands for a meal: the newest of this phone's and Z-Score's, within a minute of the key.
    func mark(for key: Int) -> AteMark? {
        lock.lock()
        defer { lock.unlock() }
        var best: AteMark?
        for k in [key, key - 1, key + 1] {
            for found in [mine[String(k)], theirs[String(k)]] {
                if let found, found.t >= (best?.t ?? -1) { best = found }
            }
        }
        return best
    }

    /// This phone's marks as text for the shared record, when something has changed since it was sent.
    var pending: String? {
        lock.lock()
        defer { lock.unlock() }
        return UserDefaults.standard.bool(forKey: Self.pendingKey) ? text(mine) : nil
    }

    func noteSent(_ sent: String) {
        lock.lock()
        defer { lock.unlock() }
        if text(mine) == sent { UserDefaults.standard.set(false, forKey: Self.pendingKey) }
    }

    /// What Z-Score holds, read from the shared record.
    func apply(theirs json: String) {
        guard let data = json.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: AteMark].self, from: data) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard map != theirs else { return }
        theirs = map
        UserDefaults.standard.set(try? JSONEncoder().encode(map), forKey: Self.theirsKey)
    }
}

// =====================================================================
// Unified meal plan (2026-12-13). The same source is tested outside the app:
// OpenDose engine/ (232 tests). Keep the two copies identical.
// =====================================================================

// MARK: - Unified meal plan engine (Foundation only; no screen, pump or storage code)
//
// One plan per meal: a Now part (carbs entered at once, one bolus given at once or waiting
// for the rise) and a Later part (portions the loop doses for). One waiting list. One pause.
// The engine is stepped once per sensor reading from the loop cycle and returns what to do.
// Specification: OpenDose docs/DESIGN_unified_dosing_v3_agreed_2026-12-13.md

public struct PlanSettings: Codable, Equatable {
    // trend
    public var risingBy = 25.0
    public var fallingBy = 25.0
    public var freshMinutes = 12.0
    // waits for the rise
    public var waitUnder = 100.0
    public var goRisingAt = 110.0
    public var goOverStart = 30.0
    public var goOverStartFloor = 100.0
    public var goLevel = 140.0
    public var clockMinutes = 30.0
    public var clockLevel = 110.0
    public var smbBackAt = 140.0
    /// A waiting bolus does not go while the loop's lowest forecast is under this (2026-12-14).
    public var forecastStop = 54.0
    /// When the calculator gives 0 only because the forecast dips under 54, offer the sums as a bolus that waits for the rise.
    public var forecastHoldOn = true
    /// "Add now" (2026-12-14): most carbs for one meal, typed plus added, and its latest end.
    public var addMaxGrams = 250.0
    public var addMaxHours = 12.0
    /// Turn (2026-12-14): a share goes when glucose turns up (readings up in a row), the rest at a level and rise.
    public var turnOn = true
    public var turnPercent = 50.0
    public var turnUp = 8.0
    public var turnFloor = 100.0
    /// A leftover this small or less is dropped once the meal is plainly over, rather than being
    /// carried until the bolus expires: 0.30 U sat waiting for hours after a 72 g meal on
    /// 30 December 2026, which also kept the meal card on screen.
    public var sliverUnits = 0.3
    public var sliverAfterMinutes = 150.0
    public var sliverLevel = 120.0
    public var restLevel = 100.0
    public var restRise = 15.0
    public var bolusEndsMinutes = 180.0
    /// How long a bolus waits on a busy pod before it becomes an ordinary waiting bolus.
    public var podBusyMinutes = 15.0
    // later carbs
    public var laterLine = 110.0
    public var longLine = 140.0
    public var maxPortion = 20.0
    public var minGapMinutes = 30.0
    public var laterLimit = 120.0
    public var longLaterLimit = 120.0
    public var planHours = 5.0
    public var longHours = 8.0
    public var defaultPortions = 3
    public var defaultGapMinutes = 45.0
    public var longPortions = 5
    public var longFirstMinutes = 90.0
    public var longNowShare = 0.35
    // sooner
    public var fastLevel = 140.0
    public var stuckLevel = 180.0
    public var stuckWindowMinutes = 30.0
    public var soonerNotBeforeMinutes = 15.0
    public var longSoonerNotBeforeMinutes = 60.0
    public var maxEarlyInRow = 2
    // after the scheduled portions
    public var afterLevel = 180.0
    public var afterGrams = 15.0
    public var afterGapMinutes = 45.0
    // end of plan
    public var endLevel = 180.0
    public var roundPortions = 3
    public var roundGrams = 15.0
    public var roundHours = 2.0
    public var nightAuto = true
    public var roundOutsideLimit = true
    // pause
    public var lowBG = 70.0
    public var pauseMinMinutes = 30.0
    public var resumeHigh = 140.0
    public var resumeAfterMinutes = 75.0
    public var resumeLevel = 100.0
    public var pauseMaxMinutes = 120.0
    public var alertClearMinutes = 15.0
    public var pauseAlertLevel = 2
    /// The safer choice after rescue carbs: automatic boluses also stay off until the older Rescue Hold ends
    /// (75 minutes, or glucose at its resume line), even if the pause has already resumed.
    public var keepRescueHold = false
    public var saferMinutes = 75.0
    public var saferEndAt = 150.0
    // "Last time" on step 2: a suggestion from the meal's previous result (2026-12-13)
    public var lastTimeOn = true
    public var lastAboveMinutes = 60.0
    public var lastMorePercent = 15.0
    public var lastLessPercent = 10.0
    public var lastLateMinutes = 120.0
    public var lastLowLine = 70.0
    /// A low counts toward "less" only from this many minutes after the meal to that many (2026-12-14).
    public var lastLowFromMinutes = 30.0
    public var lastLowToMinutes = 360.0
    // Fast meals (2026-12-14): a saved meal that rose fast last time starts with everything counted now
    public var fastOn = true
    public var fastRise = 70.0
    public var fastMinutes = 60.0
    public var fastUses = 1

    public init() {}
}

/// How a saved meal went the last time, over the 8 hours after it.
public struct LastTimeResult: Equatable {
    public var carbs: Double
    public var peak: Double
    public var peakMinutes: Int?
    public var minutesAbove180: Int
    public var lowest: Double
    public var lowestMinutes: Int?
    public var rescueGrams: Double
    /// Glucose every 10 minutes from the meal (-1 = none); used for the low window when present.
    public var curve: [Double]?
    /// The carb ratio in effect when it was logged (grams per unit), if recorded.
    public var ratio: Double?
    public init(carbs: Double, peak: Double, peakMinutes: Int?, minutesAbove180: Int, lowest: Double, lowestMinutes: Int?,
                rescueGrams: Double, curve: [Double]? = nil, ratio: Double? = nil) {
        self.carbs = carbs; self.peak = peak; self.peakMinutes = peakMinutes; self.minutesAbove180 = minutesAbove180
        self.lowest = lowest; self.lowestMinutes = lowestMinutes; self.rescueGrams = rescueGrams
        self.curve = curve; self.ratio = ratio
    }
}

/// What "Last time" suggests. `later`: the change goes to the later part (the high or low came late).
public enum LastTimeAdvice: Equatable {
    case more(total: Int, extra: Int, later: Bool)
    case less(total: Int, cut: Int, later: Bool)
    /// High first, then low: the same total, all counted now.
    case earlier
    /// It went high, but the ratio is now stronger than it was by at least the suggested share.
    case ratioCovers(then: Double, now: Double, percent: Int)
    case none(String)
}

public extension PlanEngine {
    /// How fast a meal rose: glucose every 5 minutes from the meal (index 0 = at the meal, -1 = no
    /// reading). The largest rise over the start within the first `minutes`, and when it came.
    /// Nil when the start or most of that hour is missing.
    static func earlyRise(_ early: [Double], minutes: Double) -> (rise: Double, at: Int)? {
        guard let start = early.first, start > 0 else { return nil }
        let n = min(early.count - 1, Int(minutes / 5))
        guard n >= 1 else { return nil }
        let seen = (1 ... n).filter { early[$0] > 0 }
        guard Double(seen.count) >= Double(n) * 0.6, let top = seen.max(by: { early[$0] < early[$1] }) else { return nil }
        return (early[top] - start, top * 5)
    }

    /// A meal is fast when each of its last `fastUses` uses (newest first, those with an early
    /// record) rose at least `fastRise` within `fastMinutes`. Returns the newest such rise.
    static func isFast(_ uses: [[Double]], _ s: PlanSettings) -> (rise: Double, at: Int)? {
        guard s.fastOn, s.fastUses >= 1 else { return nil }
        let rises = uses.compactMap { earlyRise($0, minutes: s.fastMinutes) }
        guard rises.count >= s.fastUses else { return nil }
        let recent = rises.prefix(s.fastUses)
        return recent.allSatisfy { $0.rise >= s.fastRise } ? recent.first : nil
    }

    /// By rule, from one meal: a low means less; otherwise a rescue means no suggestion; otherwise a
    /// long time above 180 means more. Nothing is changed by itself: it is shown on step 2.
    /// The first low under the line inside the low window (minutes after the meal), from the
    /// curve when there is one, else from the lowest reading.
    static func lowInWindow(_ r: LastTimeResult, _ s: PlanSettings) -> (value: Double, minutes: Int)? {
        if let curve = r.curve {
            for (k, v) in curve.enumerated() where v > 0 && v < s.lastLowLine {
                let m = Double(k * 10)
                if m >= s.lastLowFromMinutes, m <= s.lastLowToMinutes { return (v, k * 10) }
            }
            // The 10-minute curve can step over a short dip: the lowest reading decides then.
        }
        guard r.lowest < s.lastLowLine, let m = r.lowestMinutes,
              Double(m) >= s.lastLowFromMinutes, Double(m) <= s.lastLowToMinutes else { return nil }
        return (r.lowest, m)
    }

    /// `current`: what the meal is set to now. A suggestion always moves from there in the direction
    /// last time called for: more is never fewer grams than it is set to now (Dec 14: last time 70 g
    /// and high, set to 89 g since, suggested 81 g). `ratioNow`: the ratio in effect now; when it is
    /// stronger than last time's by at least the suggested share, no extra grams (Dec 14: 1:10 to 1:8).
    static func lastTimeAdvice(
        _ r: LastTimeResult, hasLater: Bool, current: Double? = nil, ratioNow: Double? = nil, _ s: PlanSettings
    ) -> LastTimeAdvice {
        let last = r.carbs.rounded()
        guard last >= 1 else { return .none("No carbs were recorded for it.") }
        if let low = lowInWindow(r, s) {
            // High first, then low (Dec 14 oatmeal): the insulin came late, not too much of it.
            if r.peak > 180, let pm = r.peakMinutes, Double(pm) <= s.lastLateMinutes, pm < low.minutes { return .earlier }
            let carbs = min(last, (current ?? last).rounded())
            let cut = max(1, Int((carbs * s.lastLessPercent / 100).rounded()))
            let late = hasLater && low.minutes >= Int(s.lastLateMinutes)
            return .less(total: Int(carbs) - cut, cut: cut, later: late)
        }
        if r.rescueGrams > 0 {
            return .none("A rescue was needed, so the result does not say whether to add or remove carbs. No change suggested.")
        }
        if Double(r.minutesAbove180) > s.lastAboveMinutes {
            if let then = r.ratio, let now = ratioNow, now > 0, then / now - 1 >= s.lastMorePercent / 100 - 0.0001 {
                return .ratioCovers(then: then, now: now, percent: Int(((then / now - 1) * 100).rounded()))
            }
            let carbs = max(last, (current ?? last).rounded())
            let extra = max(1, Int((carbs * s.lastMorePercent / 100).rounded()))
            let late = hasLater && (r.peakMinutes ?? 0) >= Int(s.lastLateMinutes)
            return .more(total: Int(carbs) + extra, extra: extra, later: late)
        }
        return .none(r.minutesAbove180 == 0 ? "In range all 8 hours. No change suggested." : "Little time above 180. No change suggested.")
    }
}

/// The switches as they stood when the meal was logged (so a Compare arm stays fixed per meal).
public struct PlanSwitches: Codable, Equatable {
    public var wait = true
    public var later = true
    public var sooner = true
    public var after = true
    public var end = true
    public var pause = true
    public var arm = ""
    public init() {}
}

public struct PlanPortion: Codable, Equatable {
    public var grams: Double
    public var due: Date
    public var enteredAt: Date?
    public var early: Bool?
    public var round: Bool?
    /// Glucose this portion needs, when it differs from the meal's line (the night round: only while still high).
    public var minBG: Double?
    public init(grams: Double, due: Date) { self.grams = grams; self.due = due }
}

public struct MealPlan: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var loggedAt: Date
    public var mealAt: Date
    public var typedCarbs: Double
    public var nowCarbs: Double
    public var long: Bool
    public var startBG: Double?
    public var switches: PlanSwitches
    // now bolus
    public var bolusUnits: Double // what the user confirmed
    public var waitingUnits: Double // still waiting
    public var waitWhy: String
    public var waitedForFall: Bool
    public var firstReleaseAt: Date?
    public var givenUnits: Double
    public var bolusEnds: Date
    // later
    public var portions: [PlanPortion]
    public var gapMinutes: Double
    public var extraGrams: Double
    public var lastEntryAt: Date?
    public var earlyInRow: Int
    public var endAt: Date
    public var endHandled: Bool
    public var endNotice: Bool
    public var roundAdded: Bool
    public var finishedAt: Date?
    public var failedUnits: Double?
    /// A bolus he approved to give at once that the pod could not take (busy): it goes as soon as the pod is free,
    /// never more than approved, less if less is called for by then; what is not called for is dropped.
    public var podBusy: Bool?
    /// Units of a waiting bolus that ended ungiven (shown on the card).
    public var endedUnits: Double?
    /// Grams added by hand with "Add now" (2026-12-14): they raise this meal's later-carbs limit.
    public var addedGrams: Double?

    public var laterPlanned: Double { portions.reduce(0) { $0 + $1.grams } }
    public var laterEntered: Double { portions.filter { $0.enteredAt != nil }.reduce(0) { $0 + $1.grams } + extraGrams }
    public var nextPortion: Int? { portions.firstIndex { $0.enteredAt == nil } }
    public var hasWork: Bool { finishedAt == nil && (waitingUnits > 0 || !portions.isEmpty) }
}

public struct PlanPause: Codable, Equatable {
    public var start: Date
    public var lastTrigger: Date
    public var why: String // "low", "rescue", "alert"
    public var alertOnly: Bool
    public var alertClearSince: Date?
}

public struct PlanState: Codable, Equatable {
    public var plans: [MealPlan] = []
    public var pause: PlanPause?
    public var lastRescueSeen: Date?
    public var lastPortionAt: Date?
    public var lastSteppedReading: Date?
    public var smbOff = false
    public var smbOffWhy = ""
    public init() {}
}

public struct PlanReading: Equatable {
    public var at: Date
    public var bg: Double
    public init(at: Date, bg: Double) { self.at = at; self.bg = bg }
}

public struct PlanInputs {
    public var now: Date
    public var readings: [PlanReading] // ascending, at least the last 45 minutes
    public var loopAgeMinutes: Double? // age of the last loop result
    public var calledFor: Double? // calculator's units for carbs on board and glucose, before waiting insulin
    public var maxBolus: Double
    public var iobRoom: Double // Max IOB minus insulin on board
    public var lowAlertLevel: Int
    /// A low actually seen, not predicted. Only this may start a pause; see LowAlertPolicy.holdReasons.
    public var lowHoldWorthy: Bool
    public var lastRescueAt: Date?
    public var closedLoop: Bool
    public var night: Bool
    public var pauseDefault: Bool // the Pause rule's switch right now; decides when no meal plan is running
    public var minPredBG: Double? // the loop's lowest forecast, from the calculation just run
    public init(now: Date, readings: [PlanReading], loopAgeMinutes: Double? = 0, calledFor: Double? = nil, maxBolus: Double = 8, iobRoom: Double = 10, lowAlertLevel: Int = 0, lowHoldWorthy: Bool = false, lastRescueAt: Date? = nil, closedLoop: Bool = true, night: Bool = false, pauseDefault: Bool = true, minPredBG: Double? = nil) {
        self.now = now; self.readings = readings; self.loopAgeMinutes = loopAgeMinutes; self.calledFor = calledFor; self.minPredBG = minPredBG
        self.maxBolus = maxBolus; self.iobRoom = iobRoom; self.lowAlertLevel = lowAlertLevel; self.lowHoldWorthy = lowHoldWorthy
        self.lastRescueAt = lastRescueAt; self.closedLoop = closedLoop; self.night = night; self.pauseDefault = pauseDefault
    }
}

public enum PlanAction: Equatable {
    case bolus(plan: String, units: Double, route: String)
    case carbs(plan: String, grams: Double, kind: String) // kind: "scheduled", "early-fast", "early-stuck", "after", "round"
    case notice(plan: String, text: String)
    case log(plan: String, what: String, detail: String)
}

public struct PlanTrend: Equatable {
    public var bg: Double
    public var prev: Double?
    public var ago15: Double?
    public var ago30: Double?
    public var prevAgo15: Double? // 15 minutes before the previous reading
    public var prev2: Double? // the reading before the previous one (each no more than 11 minutes apart)
    public var prev2Ago15: Double?
    public var prev2Falling: Bool { guard let p = prev2, let a = prev2Ago15 else { return false }; return a - p >= fallingBy }
    /// Turning up: three readings in a row each higher, up `by` or more, at `floor` or more, none falling.
    public func turning(by: Double, floor: Double) -> Bool {
        guard let p = prev, let p2 = prev2 else { return false }
        return bg > p && p > p2 && bg - p2 >= by && bg >= floor && trendKnown && !falling && !prevFalling && !prev2Falling
    }
    public var risingBy: Double
    public var fallingBy: Double
    public var rising: Bool { guard let a = ago15 else { return false }; return bg - a >= risingBy && bg >= (prev ?? bg) }
    public var falling: Bool { guard let a = ago15 else { return false }; return a - bg >= fallingBy }
    public var trendKnown: Bool { ago15 != nil }
    /// "Not falling" for a release gate: the trend must be known.
    public var steadyOrUp: Bool { trendKnown && !falling }
    public var prevFalling: Bool { guard let p = prev, let a = prevAgo15 else { return false }; return a - p >= fallingBy }
    public var word: String { !trendKnown ? "trend unknown" : rising ? "rising" : falling ? "falling" : "steady" }
}

public enum PlanEngine {
    static func minutes(_ a: Date, _ b: Date) -> Double { b.timeIntervalSince(a) / 60 }

    /// Most later carbs for this meal: Long meals have their own limit.
    public static func limit(_ p: MealPlan, _ s: PlanSettings) -> Double { (p.long ? s.longLaterLimit : s.laterLimit) + (p.addedGrams ?? 0) }

    static func value(_ readings: [PlanReading], minutesBefore m: Double, of ref: Date, tolerance: Double = 4) -> Double? {
        var best: (Double, Double)?
        for r in readings {
            let d = abs(minutes(r.at, ref) - m)
            if d <= tolerance, best == nil || d < best!.0 { best = (d, r.bg) }
        }
        return best?.1
    }

    public static func trend(_ readings: [PlanReading], _ s: PlanSettings) -> PlanTrend? {
        guard let last = readings.last else { return nil }
        let prev = readings.count >= 2 ? readings[readings.count - 2] : nil
        let prevOK = prev.map { minutes($0.at, last.at) <= 11 } ?? false
        let prev2 = readings.count >= 3 ? readings[readings.count - 3] : nil
        let prev2OK = prevOK && (prev2.map { minutes($0.at, prev!.at) <= 11 } ?? false)
        var t = PlanTrend(
            bg: last.bg,
            prev: prevOK ? prev?.bg : nil,
            ago15: value(readings, minutesBefore: 15, of: last.at),
            ago30: value(readings, minutesBefore: 30, of: last.at),
            prevAgo15: prevOK ? value(readings, minutesBefore: 15, of: prev!.at) : nil,
            risingBy: s.risingBy, fallingBy: s.fallingBy
        )
        if prev2OK {
            t.prev2 = prev2?.bg
            t.prev2Ago15 = value(readings, minutesBefore: 15, of: prev2!.at)
        }
        return t
    }

    public static func fresh(_ i: PlanInputs, _ s: PlanSettings) -> Bool {
        guard let last = i.readings.last, minutes(last.at, i.now) <= s.freshMinutes, minutes(last.at, i.now) >= -1 else { return false }
        guard let age = i.loopAgeMinutes, age <= 15 else { return false }
        return true
    }

    // MARK: Logging a meal

    /// Should the Now bolus wait? nil = give at once; otherwise the reason shown to the user.
    public static func waitReason(trend: PlanTrend?, fresh: Bool, paused: Bool, mealSaysWait: Bool, on: Bool, _ s: PlanSettings) -> String? {
        if paused { return "a pause is on" }
        guard on else { return nil }
        guard fresh, let t = trend else { return "no fresh glucose reading" }
        if t.bg < s.waitUnder { return "glucose is under \(Int(s.waitUnder))" }
        if t.falling { return "glucose is falling" }
        if mealSaysWait { return "this meal is set to wait" }
        return nil
    }

    /// Portions for the Later carbs: never more than maxPortion each; more carbs become more portions.
    public static func portions(later: Double, count: Int, firstAfterMinutes: Double, gapMinutes: Double, from mealAt: Date, long: Bool = false, _ s: PlanSettings) -> [PlanPortion] {
        let total = min(max(0, later.rounded()), long ? s.longLaterLimit : s.laterLimit)
        guard total >= 1 else { return [] }
        let n = max(max(1, count), Int((total / s.maxPortion).rounded(.up)))
        let each = (total / Double(n)).rounded(.down)
        var left = total
        var out: [PlanPortion] = []
        for k in 0 ..< n {
            let g = k == n - 1 ? left : each
            left -= g
            if g >= 1 { out.append(PlanPortion(grams: g, due: mealAt.addingTimeInterval((firstAfterMinutes + Double(k) * gapMinutes) * 60))) }
        }
        return out
    }

    public static func makePlan(
        id: String, name: String, loggedAt: Date, mealAt: Date, typedCarbs: Double, nowCarbs: Double, long: Bool,
        startBG: Double?, bolusUnits: Double, waits: Bool, waitWhy: String, waitedForFall: Bool,
        portions: [PlanPortion], gapMinutes: Double, switches: PlanSwitches, _ s: PlanSettings
    ) -> MealPlan {
        MealPlan(
            id: id, name: name, loggedAt: loggedAt, mealAt: mealAt, typedCarbs: typedCarbs, nowCarbs: nowCarbs, long: long,
            startBG: startBG, switches: switches, bolusUnits: bolusUnits, waitingUnits: waits ? bolusUnits : 0,
            waitWhy: waits ? waitWhy : "", waitedForFall: waits && waitedForFall, firstReleaseAt: nil,
            givenUnits: waits ? 0 : bolusUnits, bolusEnds: mealAt.addingTimeInterval(s.bolusEndsMinutes * 60),
            portions: switches.later ? portions : [], gapMinutes: gapMinutes, extraGrams: 0, lastEntryAt: nil, earlyInRow: 0,
            endAt: mealAt.addingTimeInterval((long ? s.longHours : s.planHours) * 3600), endHandled: false, endNotice: false,
            roundAdded: false, finishedAt: nil, failedUnits: nil, podBusy: nil, endedUnits: nil
        )
    }

    // MARK: The user's buttons

    public static func giveNow(_ state: inout PlanState, plan id: String) -> Double {
        guard let k = state.plans.firstIndex(where: { $0.id == id }) else { return 0 }
        let u = state.plans[k].waitingUnits
        state.plans[k].waitingUnits = 0
        state.plans[k].givenUnits += u
        if state.plans[k].firstReleaseAt == nil { state.plans[k].firstReleaseAt = Date() }
        return u
    }

    public static func cancel(_ state: inout PlanState, plan id: String, at now: Date) {
        guard let k = state.plans.firstIndex(where: { $0.id == id }) else { return }
        state.plans[k].waitingUnits = 0
        state.plans[k].finishedAt = now
    }

    /// What "Add now" would do, or why it cannot: (new limit, new end, the next portion's new time).
    public static func addPreview(_ p: MealPlan, grams: Double, at now: Date, _ s: PlanSettings) -> (ok: Bool, why: String, limit: Double, endAt: Date, next: Date?, mealGrams: Double) {
        let meal = p.typedCarbs + p.extraGrams + grams
        let latest = p.loggedAt.addingTimeInterval(s.addMaxHours * 3600)
        let endAt = min(max(p.endAt, now).addingTimeInterval(p.gapMinutes * 60), latest)
        var prev = now
        var next: Date?
        for q in p.portions where q.enteredAt == nil {
            let due = max(q.due, prev.addingTimeInterval(p.gapMinutes * 60))
            if next == nil { next = due }
            prev = due
        }
        if grams < 1 { return (false, "Nothing to add.", limit(p, s), p.endAt, next, meal - grams) }
        if p.finishedAt != nil { return (false, "This meal has ended.", limit(p, s), p.endAt, next, meal) }
        if meal > s.addMaxGrams { return (false, "Over \(Int(s.addMaxGrams)) g for one meal.", limit(p, s), p.endAt, next, meal) }
        return (true, "", limit(p, s) + grams, endAt, next, meal)
    }

    /// "Add now": grams entered at once by hand, on top of the plan. The later-carbs limit rises by them,
    /// the end moves out one spacing (never past the latest end), and portions still to come move later
    /// only where needed to keep one spacing between entries. Nothing moves earlier. Returns false if refused.
    @discardableResult
    public static func addNow(_ state: inout PlanState, plan id: String, grams: Double, at now: Date, _ s: PlanSettings) -> Bool {
        guard let k = state.plans.firstIndex(where: { $0.id == id }) else { return false }
        var p = state.plans[k]
        let look = addPreview(p, grams: grams, at: now, s)
        guard look.ok else { return false }
        var prev = now
        for j in p.portions.indices where p.portions[j].enteredAt == nil {
            p.portions[j].due = max(p.portions[j].due, prev.addingTimeInterval(p.gapMinutes * 60))
            prev = p.portions[j].due
        }
        var q = PlanPortion(grams: grams, due: now); q.enteredAt = now; q.early = true
        p.portions.insert(q, at: p.portions.firstIndex { $0.enteredAt == nil } ?? p.portions.endIndex)
        p.addedGrams = (p.addedGrams ?? 0) + grams
        p.typedCarbs += grams
        p.endAt = look.endAt
        p.endHandled = false; p.endNotice = false
        p.lastEntryAt = now; state.lastPortionAt = now
        state.plans[k] = p
        return true
    }

    /// Stop here, keep what is eaten (2026-12-14): later portions not yet entered are dropped; the
    /// waiting bolus for the carbs already in stays and goes by its rules. Ends once nothing waits.
    public static func stopLater(_ state: inout PlanState, plan id: String, at now: Date) {
        guard let k = state.plans.firstIndex(where: { $0.id == id }) else { return }
        var p = state.plans[k]
        p.portions = p.portions.filter { $0.enteredAt != nil }
        p.endAt = min(p.endAt, now)
        p.endHandled = true; p.endNotice = false; p.roundAdded = true
        if p.waitingUnits < 0.05 { p.waitingUnits = 0; p.finishedAt = now }
        state.plans[k] = p
    }

    public static func addRound(_ state: inout PlanState, plan id: String, at now: Date, auto: Bool = false, _ s: PlanSettings) {
        guard let k = state.plans.firstIndex(where: { $0.id == id }) else { return }
        var p = state.plans[k]
        let step = s.roundHours * 60 / Double(max(1, s.roundPortions))
        // The one end-of-plan round may sit outside the limit on later carbs (a setting).
        for j in 0 ..< s.roundPortions where s.roundOutsideLimit || p.laterPlanned + p.extraGrams + s.roundGrams <= limit(p, s) {
            var q = PlanPortion(grams: s.roundGrams, due: now.addingTimeInterval(Double(j) * step * 60)); q.round = true
            if auto { q.minBG = s.endLevel }
            p.portions.append(q)
        }
        p.endAt = max(p.endAt, now).addingTimeInterval(s.roundHours * 3600)
        p.roundAdded = true; p.endNotice = false; p.finishedAt = nil
        state.plans[k] = p
    }

    public static func extend(_ state: inout PlanState, plan id: String, at now: Date, _ s: PlanSettings) {
        guard let k = state.plans.firstIndex(where: { $0.id == id }) else { return }
        state.plans[k].endAt = max(state.plans[k].endAt, now).addingTimeInterval(s.roundHours * 3600)
        state.plans[k].endNotice = false; state.plans[k].finishedAt = nil; state.plans[k].roundAdded = true
    }

    /// His "Enter now" button: the next portion is marked entered. Returns its grams (the app stores the carbs).
    public static func enterNext(_ state: inout PlanState, plan id: String, at now: Date) -> Double? {
        guard let k = state.plans.firstIndex(where: { $0.id == id }), let n = state.plans[k].nextPortion else { return nil }
        state.plans[k].portions[n].enteredAt = now
        state.plans[k].lastEntryAt = now
        state.lastPortionAt = now
        return state.plans[k].portions[n].grams
    }

    /// "Leave it" after the end-of-plan notice, or leftovers let go: the plan is finished.
    public static func finish(_ state: inout PlanState, plan id: String, at now: Date) {
        guard let k = state.plans.firstIndex(where: { $0.id == id }) else { return }
        state.plans[k].endNotice = false
        state.plans[k].waitingUnits = 0
        state.plans[k].finishedAt = now
    }

    /// Whether the Pause rule acts right now: a running meal's own setting (taken when it was logged)
    /// decides; with no meal running, the switch as it stands now.
    public static func pauseRuleActs(_ state: PlanState, default d: Bool) -> Bool {
        let running = state.plans.filter { $0.finishedAt == nil }
        return running.isEmpty ? d : running.contains { $0.switches.pause }
    }

    /// The safer choice after rescue carbs (a setting, off unless switched on): automatic boluses stay
    /// off for a set time after the rescue, or until glucose is back at a line, even when the pause
    /// has already resumed. Entering later carbs does not end it.
    public static func saferRescueHolds(_ state: PlanState, bg: Double?, at now: Date, _ s: PlanSettings) -> Bool {
        guard s.keepRescueHold, let rescue = state.lastRescueSeen else { return false }
        let since = minutes(rescue, now)
        guard since >= 0, since < s.saferMinutes else { return false }
        return (bg ?? 0) < s.saferEndAt
    }

    /// One line for the card while a pause is on.
    public static func pauseLine(_ state: PlanState, _ s: PlanSettings, tz: TimeZone = .current) -> String? {
        guard let p = state.pause else { return nil }
        if p.alertOnly { return "Paused by a low alert since \(clock(p.start, tz)). Resumes \(Int(s.alertClearMinutes)) minutes after it clears. Nothing dropped." }
        return "Paused after \(p.why == "rescue" ? "rescue carbs" : "a low") \(clock(p.lastTrigger, tz)). Resumes at \(Int(s.resumeHigh)), or \(clock(p.lastTrigger.addingTimeInterval(s.resumeAfterMinutes * 60), tz)) at \(Int(s.resumeLevel)). Nothing dropped."
    }

    public static func makeLong(_ state: inout PlanState, plan id: String, _ s: PlanSettings) {
        guard let k = state.plans.firstIndex(where: { $0.id == id }), state.plans[k].finishedAt == nil else { return }
        state.plans[k].long = true
        state.plans[k].endAt = state.plans[k].mealAt.addingTimeInterval(s.longHours * 3600)
    }

    public static func paused(_ state: PlanState) -> Bool { state.pause != nil }

    /// Insulin still waiting, for the calculator and Bolus check to subtract.
    public static func waitingUnits(_ state: PlanState) -> Double {
        state.plans.filter { $0.finishedAt == nil }.reduce(0) { $0 + $1.waitingUnits }
    }

    /// True when a running plan still has later carbs to come, or is a Long meal: its older carbs are spared from the write-off.
    public static func sparesWriteOff(_ state: PlanState, at now: Date) -> Bool {
        state.plans.contains { $0.finishedAt == nil && now < $0.endAt && ($0.long || $0.nextPortion != nil) }
    }

    // MARK: A bolus the pod was too busy to take

    /// Gives, now, a bolus he approved to give at once that the pod could not take because it was busy.
    /// Never more than he approved; less if less is called for by now (an automatic bolus may have gone in
    /// meanwhile). What is not called for is dropped, not kept. Not during a pause. One per call.
    public static func releasePodBusy(_ state: inout PlanState, calledFor: Double?, maxBolus: Double, iobRoom: Double, fresh: Bool, at now: Date, _ s: PlanSettings) -> [PlanAction] {
        // A pod that stays busy (suspended, being changed) is not waited on for long: after a set time
        // the bolus becomes an ordinary waiting bolus, with the rise rules and the 3-hour end.
        var out: [PlanAction] = []
        for k in state.plans.indices where state.plans[k].finishedAt == nil && state.plans[k].podBusy == true
            && minutes(state.plans[k].loggedAt, now) > s.podBusyMinutes
        {
            state.plans[k].podBusy = nil
            state.plans[k].waitWhy = "the pod stayed busy"
            out.append(.log(plan: state.plans[k].id, what: "podBusyTimedOut", detail: String(format: "%.2f U now waits for the rise", state.plans[k].waitingUnits)))
        }
        guard state.pause == nil, fresh, let called = calledFor else { return out }
        let order = state.plans.indices.sorted { state.plans[$0].loggedAt < state.plans[$1].loggedAt }
        for k in order where state.plans[k].finishedAt == nil && state.plans[k].podBusy == true && state.plans[k].waitingUnits > 0 {
            var p = state.plans[k]
            let give = (min(p.waitingUnits, max(0, called), maxBolus, max(0, iobRoom)) * 20).rounded(.down) / 20
            let dropped = p.waitingUnits - give
            p.waitingUnits = 0
            p.podBusy = nil
            if give >= 0.05 {
                p.givenUnits += give
                p.firstReleaseAt = now
                out.append(.bolus(plan: p.id, units: give, route: "pod free"))
            }
            if dropped >= 0.05 { out.append(.log(plan: p.id, what: "notCalledFor", detail: String(format: "%.2f U of the approved bolus was no longer called for", dropped))) }
            if p.portions.isEmpty, give < 0.05 { p.finishedAt = now }
            state.plans[k] = p
            return out
        }
        return out
    }

    // MARK: One step per sensor reading

    public static func step(_ state: inout PlanState, _ i: PlanInputs, _ s: PlanSettings) -> [PlanAction] {
        var out: [PlanAction] = []
        let now = i.now
        // tidy: forget finished plans after 30 minutes
        state.plans.removeAll { if let f = $0.finishedAt { return minutes(f, now) > 30 } else { return false } }

        let isFresh = fresh(i, s)
        let t = trend(i.readings, s)

        // ---- pause ----
        let pauseOn = pauseRuleActs(state, default: i.pauseDefault)
        // A new rescue is always remembered, also with the Pause rule off: the safer after-rescue
        // choice has its own clock and must not depend on the pause.
        var newRescue: Date?
        if let r = i.lastRescueAt, state.lastRescueSeen.map({ r > $0 }) ?? true {
            state.lastRescueSeen = r
            newRescue = r
        }
        if pauseOn {
            var trigger: String?
            // The pause is stamped with when the thing happened, not when the app heard about it:
            // a rescue logged late (or back-dated after the fact) must not restart the clock
            // (owner, 2026-12-19: a 7:17 am rescue re-logged at 9:24 am paused as if eaten at 9:24).
            var triggerAt = now
            if isFresh, let t = t, t.bg < s.lowBG { trigger = "low" } // a low is read live, so now is its time
            if let r = newRescue, minutes(r, now) <= s.pauseMaxMinutes {
                // A low and a rescue together: keep the later of the two.
                if trigger == nil || r > triggerAt { triggerAt = r }
                trigger = "rescue"
            }
            // A CONFIRMED low, not a predicted one. Until 31 December 2026 this read the alert
            // level, so the projection rule (own hit rate about 43%) could hold a meal bolus: that
            // day three predictions held 3.85 U for 45 minutes while the loop forecast 500, and the
            // whole dose then landed at 177 and rising. A prediction alerts; it does not hold food
            // insulin. Every release route already requires `steadyOrUp`, so nothing can go out
            // while he is actually falling, pause or no pause.
            let alert = i.lowHoldWorthy
            if let why = trigger {
                if var p = state.pause {
                    // Never move the clock backwards.
                    p.lastTrigger = max(p.lastTrigger, triggerAt); p.alertOnly = false; p.why = why; state.pause = p
                } else {
                    state.pause = PlanPause(start: triggerAt, lastTrigger: triggerAt, why: why, alertOnly: false, alertClearSince: nil)
                    out.append(.log(plan: "", what: "pauseStart", detail: why))
                }
            } else if alert, state.pause == nil {
                // Still recorded as alertOnly so the card can say where it came from, but it no
                // longer has rules of its own: every pause now ends on the same glucose exits.
                state.pause = PlanPause(start: now, lastTrigger: now, why: "alert", alertOnly: true, alertClearSince: nil)
                out.append(.log(plan: "", what: "pauseStart", detail: "alert"))
            }
            if var p = state.pause, trigger == nil {
                var end = false
                // The alert having cleared is tracked for every pause, not just an alert one.
                // Cleared for alertClearMinutes ends a pause that began from the alert system,
                // with no minimum length: that low is over by the alert system's own judgement,
                // and `alert` stays true for as long as a confirmed low persists. A pause from a
                // real low reading or rescue carbs keeps its full length and its glucose guards.
                if alert { p.alertClearSince = nil } else if p.alertClearSince == nil { p.alertClearSince = now }
                if p.alertOnly, !alert,
                   p.alertClearSince.map({ minutes($0, now) >= s.alertClearMinutes }) ?? false { end = true }
                if !end, !alert, isFresh, let t = t, minutes(p.start, now) >= s.pauseMinMinutes {
                    let since = minutes(p.lastTrigger, now)
                    end = (t.bg >= s.resumeHigh && t.steadyOrUp)
                        || (since >= s.resumeAfterMinutes && t.bg >= s.resumeLevel && t.steadyOrUp)
                        || (since >= s.pauseMaxMinutes && t.bg >= s.lowBG && t.steadyOrUp)
                }
                if end {
                    let add = now.timeIntervalSince(p.start)
                    for k in state.plans.indices where state.plans[k].finishedAt == nil {
                        // A meal logged during the pause gets only the part it waited through.
                        let own = max(0, now.timeIntervalSince(max(p.start, state.plans[k].loggedAt)))
                        state.plans[k].endAt.addTimeInterval(own)
                        state.plans[k].bolusEnds.addTimeInterval(own)
                    }
                    state.pause = nil
                    out.append(.log(plan: "", what: "pauseEnd", detail: "\(Int(add / 60)) min"))
                } else { state.pause = p }
            }
        } else if state.pause != nil { state.pause = nil }

        if state.pause != nil {
            state.smbOff = true; state.smbOffWhy = "pause"
            return out
        }

        // A bolus the pod was too busy to take goes first, on any loop, whatever the trend.
        out += releasePodBusy(&state, calledFor: i.calledFor, maxBolus: i.maxBolus, iobRoom: i.iobRoom, fresh: isFresh, at: now, s)
        let podWaiting = state.plans.contains { $0.finishedAt == nil && $0.podBusy == true && $0.waitingUnits > 0 }
        let podReleased = out.contains { if case .bolus = $0 { return true } else { return false } }

        // The rest once per sensor reading (the pause above is checked on every loop, so rescue
        // carbs logged between two loops on one reading still start it).
        if let last = i.readings.last, isFresh {
            if state.lastSteppedReading == last.at {
                if podReleased { state.smbOff = true; state.smbOffWhy = "bolus released this reading" }
                return out
            }
            state.lastSteppedReading = last.at
        }

        guard isFresh, let t = t else {
            // nothing automatic without a fresh reading; keep the flag as it was for a waiting bolus
            let waiting = state.plans.contains { $0.finishedAt == nil && $0.waitingUnits > 0 && $0.firstReleaseAt == nil }
            state.smbOff = podReleased || podWaiting || (waiting && state.smbOff)
            state.smbOffWhy = state.smbOff ? (podReleased ? "bolus released this reading" : "bolus waiting") : ""
            return out
        }

        // ---- waiting boluses: oldest first, one release per reading ----
        let atMaxIOB = "there is no room under Max IOB"
        var remaining = max(0, i.calledFor ?? 0)
        var released = podReleased
        if podReleased { remaining = 0 }
        let order = state.plans.indices.sorted { state.plans[$0].loggedAt < state.plans[$1].loggedAt }
        for k in order where state.plans[k].finishedAt == nil && state.plans[k].waitingUnits > 0 && state.plans[k].podBusy != true {
            var p = state.plans[k]
            if now >= p.bolusEnds {
                out.append(.log(plan: p.id, what: "bolusEnded", detail: String(format: "%.2f U not given", p.waitingUnits)))
                p.endedUnits = p.waitingUnits
                p.waitingUnits = 0; state.plans[k] = p; continue
            }
            // A leftover too small to matter, on a meal that is plainly over: drop it rather than
            // carry it. `calledFor` is the calculator with no new carbs, so it already prices what
            // is left of the meal against insulin on board; it must be known, not missing.
            if p.waitingUnits <= s.sliverUnits, p.nextPortion == nil, isFresh,
               let called = i.calledFor, called <= s.sliverUnits,
               minutes(p.loggedAt, now) >= s.sliverAfterMinutes, t.bg <= s.sliverLevel, !t.rising
            {
                out.append(.log(plan: p.id, what: "bolusEnded", detail: String(format: "%.2f U dropped, meal over", p.waitingUnits)))
                p.endedUnits = p.waitingUnits
                p.waitingUnits = 0; state.plans[k] = p; continue
            }
            if released { continue }
            // Never while the loop's lowest forecast is under the stop.
            if let low = i.minPredBG, low < s.forecastStop { continue }
            let steady = t.steadyOrUp && (!p.waitedForFall || !t.prevFalling)
            var route: String?
            var share = 1.0
            if s.turnOn, p.firstReleaseAt == nil, t.turning(by: s.turnUp, floor: s.turnFloor), steady {
                route = "turn"; share = s.turnPercent / 100
            }
            else if t.bg >= s.goRisingAt, t.rising, steady { route = "rising" }
            else if s.turnOn, p.firstReleaseAt != nil, t.bg >= s.restLevel, let a = t.ago15, t.bg - a >= s.restRise, steady { route = "rest" }
            else if let b0 = p.startBG, t.bg >= b0 + s.goOverStart, t.bg >= s.goOverStartFloor, steady { route = "over start" }
            else if t.bg >= s.goLevel, steady { route = "level" }
            else if minutes(p.loggedAt, now) >= s.clockMinutes, t.bg >= s.clockLevel, t.bg >= (p.startBG ?? t.bg), steady { route = "clock" }
            guard let r = route else { continue }
            let give = (min(p.waitingUnits, p.bolusUnits * share, remaining, i.maxBolus, max(0, i.iobRoom)) * 20).rounded(.down) / 20
            guard give >= 0.05 else {
                // A release the rules called for, stopped by the insulin-on-board ceiling. Never
                // silently: an unexplained withholding is what produced 31 December 2026.
                if i.iobRoom < 0.05, p.waitWhy != atMaxIOB {
                    p.waitWhy = atMaxIOB; state.plans[k] = p
                    out.append(.log(plan: p.id, what: "waitingAtMaxIOB", detail: String(format: "%.2f U waiting, no room under Max IOB", p.waitingUnits)))
                }
                continue
            }
            if p.waitWhy == atMaxIOB { p.waitWhy = "" }
            if i.closedLoop {
                p.waitingUnits = ((p.waitingUnits - give) * 100).rounded() / 100
                if p.waitingUnits < 0.05 { p.waitingUnits = 0 }
                p.givenUnits += give
                if p.firstReleaseAt == nil { p.firstReleaseAt = now }
                remaining -= give; released = true
                out.append(.bolus(plan: p.id, units: give, route: r))
            } else {
                out.append(.log(plan: p.id, what: "readyLoopOpen", detail: String(format: "%.2f U", give)))
            }
            state.plans[k] = p
        }

        // ---- later carbs: one entry per reading, spaced across all plans ----
        var entered = false
        let gapOK = state.lastPortionAt.map { minutes($0, now) >= s.minGapMinutes } ?? true
        for k in order where state.plans[k].finishedAt == nil {
            var p = state.plans[k]
            defer { state.plans[k] = p }
            // end of plan
            if now >= p.endAt {
                if !p.endHandled {
                    p.endHandled = true
                    if p.switches.end, !p.roundAdded, (p.nextPortion != nil || !p.portions.isEmpty), t.bg >= s.endLevel, t.steadyOrUp {
                        if i.night, s.nightAuto, i.closedLoop {
                            state.plans[k] = p
                            addRound(&state, plan: p.id, at: now, auto: true, s)
                            p = state.plans[k]
                            out.append(.log(plan: p.id, what: "nightRound", detail: "\(s.roundPortions) x \(Int(s.roundGrams)) g"))
                            continue
                        }
                        p.endNotice = true
                        out.append(.notice(plan: p.id, text: "\(p.name) ended, still \(Int(t.bg)). Not all covered."))
                        continue
                    }
                }
                if !p.endNotice, p.waitingUnits == 0 { p.finishedAt = now; out.append(.log(plan: p.id, what: "ended", detail: "\(Int(p.laterPlanned + p.extraGrams - p.laterEntered)) g not entered")) }
                continue
            }
            guard p.switches.later, !entered, gapOK, !p.portions.isEmpty else { continue }
            let notLower = t.ago30.map { t.bg >= $0 } ?? false
            let stuck = t.bg >= s.stuckLevel && notLower && p.lastEntryAt != nil
            if let n = p.nextPortion {
                let line = p.portions[n].minBG ?? (p.long ? s.longLine : s.laterLine)
                let due = now >= p.portions[n].due
                var kind: String?
                if due, t.bg >= line, t.steadyOrUp { kind = "scheduled" }
                else if !due, p.switches.sooner, t.steadyOrUp,
                        minutes(p.loggedAt, now) >= (p.long ? s.longSoonerNotBeforeMinutes : s.soonerNotBeforeMinutes) {
                    // Sooner stops when glucose is lower than 30 minutes ago: a bounce during a fall is not the food.
                    let fast = t.bg >= s.fastLevel && t.rising && notLower
                    let room = p.earlyInRow < s.maxEarlyInRow || (p.lastEntryAt.map { minutes($0, now) >= p.gapMinutes } ?? true)
                    if room, fast { kind = "early-fast" } else if room, stuck { kind = "early-stuck" }
                }
                guard let kd = kind else { continue }
                if i.closedLoop {
                    p.portions[n].enteredAt = now
                    p.portions[n].early = kd != "scheduled"
                    if kd == "scheduled" { p.earlyInRow = 0 }
                    else if p.earlyInRow >= s.maxEarlyInRow { p.earlyInRow = 1 }
                    else { p.earlyInRow += 1 }
                    p.lastEntryAt = now; state.lastPortionAt = now; entered = true
                    out.append(.carbs(plan: p.id, grams: p.portions[n].grams, kind: p.portions[n].round == true ? "round" : kd))
                } else if due {
                    out.append(.log(plan: p.id, what: "dueLoopOpen", detail: "\(Int(p.portions[n].grams)) g"))
                }
            } else if p.switches.after, t.bg >= s.afterLevel, t.steadyOrUp,
                      p.laterPlanned + p.extraGrams + s.afterGrams <= limit(p, s),
                      p.lastEntryAt.map({ minutes($0, now) >= (stuck ? s.minGapMinutes : s.afterGapMinutes) }) ?? true {
                if i.closedLoop {
                    p.extraGrams += s.afterGrams
                    p.lastEntryAt = now; state.lastPortionAt = now; entered = true
                    out.append(.carbs(plan: p.id, grams: s.afterGrams, kind: "after"))
                }
            }
        }

        // ---- the single "automatic boluses off" reason from the list ----
        // Until 31 December 2026 this also required `firstReleaseAt == nil`, so one tranche going
        // out switched automatic boluses back on at any glucose. They now stay off until glucose
        // itself is up.
        let holding = podWaiting || (state.plans.contains { $0.finishedAt == nil && $0.waitingUnits > 0 } && t.bg < s.smbBackAt)
        state.smbOff = holding || released
        state.smbOffWhy = released ? "bolus released this reading" : holding ? "bolus waiting" : ""
        return out
    }

    // MARK: What the card says

    static func clock(_ d: Date, _ tz: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "h:mm a"
        return f.string(from: d).lowercased()
    }

    /// The nearest condition for each part of a plan: (now line, next line, end line).
    public static func lines(_ p: MealPlan, state: PlanState, bg: Double?, _ s: PlanSettings, tz: TimeZone = .current, now: Date = Date()) -> (now: String?, next: String?, end: String) {
        var nowLine: String?
        if p.waitingUnits > 0 {
            let u = String(format: "%.2f U waiting", p.waitingUnits)
            if let ps = state.pause {
                nowLine = "\(u). Paused after \(ps.why) \(clock(ps.start, tz)). Resumes at \(Int(s.resumeHigh)), or \(clock(ps.lastTrigger.addingTimeInterval(s.resumeAfterMinutes * 60), tz)) at \(Int(s.resumeLevel)). Nothing dropped."
            } else if p.firstReleaseAt != nil {
                nowLine = "\(u): not called for yet."
            } else {
                let clockAt = p.loggedAt.addingTimeInterval(s.clockMinutes * 60)
                let turnWords = !s.turnOn ? "" : (p.firstReleaseAt == nil
                    ? " \(Int(s.turnPercent))% when it turns up from \(Int(s.turnFloor))."
                    : " The rest at \(Int(s.restLevel)) and up \(Int(s.restRise)) in 15 minutes.")
                nowLine = (now < clockAt
                    ? "\(u). Goes at \(Int(s.goRisingAt)) rising, or \(clock(clockAt, tz)) if \(Int(s.clockLevel)) or more."
                    : "\(u). Goes at \(Int(s.clockLevel)) or more, not falling.") + turnWords
            }
        }
        var next: String?
        if let n = p.nextPortion {
            let line = Int(p.long ? s.longLine : s.laterLine)
            let q = p.portions[n]
            next = now >= q.due
                ? "\(Int(q.grams)) g was due \(clock(q.due, tz)). Goes in at \(line) or more."
                : "\(Int(q.grams)) g at \(clock(q.due, tz)) if \(line) or more."
        } else if !p.portions.isEmpty, p.switches.after, p.finishedAt == nil {
            next = p.extraGrams > 0
                ? "All portions in. \(Int(p.extraGrams)) g extra entered; more only at \(Int(s.afterLevel)) or more."
                : "All portions in. More only at \(Int(s.afterLevel)) or more."
        }
        return (nowLine, next, "Ends \(clock(p.endAt, tz))")
    }
}

// MARK: - Unified meal plan: settings and stored state (Foundation only)

/// One tunable number: where it lives, how it is shown, and its limits. The settings page is built from this table.
public struct PlanNumber {
    public let key: String
    public let group: String
    public let label: String
    public let unit: String
    public let path: WritableKeyPath<PlanSettings, Double>
    public let range: ClosedRange<Double>
    public let step: Double
}

public struct PlanFlag {
    public let key: String
    public let group: String
    public let label: String
    public let path: WritableKeyPath<PlanSettings, Bool>
}

public struct PlanCount {
    public let key: String
    public let group: String
    public let label: String
    public let path: WritableKeyPath<PlanSettings, Int>
    public let range: ClosedRange<Int>
}

public enum PlanConfig {
    public static var store: UserDefaults = .standard
    public static let enabledKey = "Plan.enabled"
    public static let numbersKey = "Plan.numbers"
    public static let countsKey = "Plan.counts"
    public static let compareOddKey = "Plan.compare.oddDates"
    public static let compareBlockDaysKey = "Plan.compare.blockDays"
    public static let compareFromKey = "Plan.compare.from"

    /// The unified system is on. Off until its screens are in place, so the old and new engines never run together.
    public static var enabled: Bool { store.object(forKey: enabledKey) as? Bool ?? false }

    public static let groups = ["Waits for the rise", "Later carbs", "Sooner", "After the scheduled portions", "At the end time", "Pause after a low or rescue", "Last time", "Fast meals", "Trend"]

    public static let numbers: [PlanNumber] = [
        PlanNumber(key: "waitUnder", group: "Waits for the rise", label: "Bolus waits when glucose is under", unit: "mg/dL", path: \.waitUnder, range: 70 ... 160, step: 5),
        PlanNumber(key: "goRisingAt", group: "Waits for the rise", label: "Goes when rising at", unit: "mg/dL", path: \.goRisingAt, range: 90 ... 180, step: 5),
        PlanNumber(key: "goOverStart", group: "Waits for the rise", label: "Goes at this much over logging", unit: "mg/dL", path: \.goOverStart, range: 10 ... 80, step: 5),
        PlanNumber(key: "goLevel", group: "Waits for the rise", label: "Goes when not falling at", unit: "mg/dL", path: \.goLevel, range: 110 ... 220, step: 5),
        PlanNumber(key: "clockMinutes", group: "Waits for the rise", label: "Latest: after", unit: "min", path: \.clockMinutes, range: 10 ... 120, step: 5),
        PlanNumber(key: "clockLevel", group: "Waits for the rise", label: "Latest: needs glucose at", unit: "mg/dL", path: \.clockLevel, range: 90 ... 180, step: 5),
        PlanNumber(key: "smbBackAt", group: "Waits for the rise", label: "Automatic boluses back at", unit: "mg/dL", path: \.smbBackAt, range: 110 ... 220, step: 5),
        PlanNumber(key: "forecastStop", group: "Waits for the rise", label: "Never goes while the forecast is under", unit: "mg/dL", path: \.forecastStop, range: 40 ... 90, step: 1),
        PlanNumber(key: "turnPercent", group: "Waits for the rise", label: "At the turn: share given", unit: "%", path: \.turnPercent, range: 10 ... 100, step: 5),
        PlanNumber(key: "turnUp", group: "Waits for the rise", label: "Turn: up over two readings", unit: "mg/dL", path: \.turnUp, range: 3 ... 30, step: 1),
        PlanNumber(key: "turnFloor", group: "Waits for the rise", label: "Turn: glucose at least", unit: "mg/dL", path: \.turnFloor, range: 60 ... 140, step: 5),
        PlanNumber(key: "restLevel", group: "Waits for the rise", label: "Rest goes at", unit: "mg/dL", path: \.restLevel, range: 80 ... 180, step: 5),
        PlanNumber(key: "restRise", group: "Waits for the rise", label: "Rest: up in 15 minutes", unit: "mg/dL", path: \.restRise, range: 5 ... 40, step: 1),
        PlanNumber(key: "addMaxGrams", group: "Later carbs", label: "Add now: most carbs for one meal", unit: "g", path: \.addMaxGrams, range: 50 ... 500, step: 10),
        PlanNumber(key: "addMaxHours", group: "Later carbs", label: "Add now: meal ends at the latest after", unit: "h", path: \.addMaxHours, range: 4 ... 24, step: 1),
        PlanNumber(key: "podBusyMinutes", group: "Waits for the rise", label: "A busy pod is waited on for", unit: "min", path: \.podBusyMinutes, range: 1 ... 60, step: 1),
        PlanNumber(key: "bolusEndsMinutes", group: "Waits for the rise", label: "A waiting bolus ends after", unit: "min", path: \.bolusEndsMinutes, range: 60 ... 360, step: 15),
        PlanNumber(key: "laterLine", group: "Later carbs", label: "Each portion waits under", unit: "mg/dL", path: \.laterLine, range: 80 ... 180, step: 5),
        PlanNumber(key: "longLine", group: "Later carbs", label: "Long meal: waits under", unit: "mg/dL", path: \.longLine, range: 100 ... 220, step: 5),
        PlanNumber(key: "maxPortion", group: "Later carbs", label: "Most per portion", unit: "g", path: \.maxPortion, range: 5 ... 40, step: 1),
        PlanNumber(key: "minGapMinutes", group: "Later carbs", label: "Least time apart", unit: "min", path: \.minGapMinutes, range: 10 ... 90, step: 5),
        PlanNumber(key: "laterLimit", group: "Later carbs", label: "Most later carbs per meal", unit: "g", path: \.laterLimit, range: 20 ... 300, step: 5),
        PlanNumber(key: "longLaterLimit", group: "Later carbs", label: "Long meal: most later carbs", unit: "g", path: \.longLaterLimit, range: 20 ... 300, step: 5),
        PlanNumber(key: "defaultGapMinutes", group: "Later carbs", label: "Portions apart when split", unit: "min", path: \.defaultGapMinutes, range: 15 ... 120, step: 5),
        PlanNumber(key: "longFirstMinutes", group: "Later carbs", label: "Long meal: first portion after", unit: "min", path: \.longFirstMinutes, range: 30 ... 180, step: 5),
        PlanNumber(key: "longNowShare", group: "Later carbs", label: "Long meal: share now", unit: "", path: \.longNowShare, range: 0 ... 1, step: 0.05),
        PlanNumber(key: "planHours", group: "Later carbs", label: "Plan ends after", unit: "h", path: \.planHours, range: 2 ... 10, step: 0.5),
        PlanNumber(key: "longHours", group: "Later carbs", label: "Long meal ends after", unit: "h", path: \.longHours, range: 4 ... 12, step: 0.5),
        PlanNumber(key: "fastLevel", group: "Sooner", label: "Rising fast: at", unit: "mg/dL", path: \.fastLevel, range: 110 ... 220, step: 5),
        PlanNumber(key: "stuckLevel", group: "Sooner", label: "Stuck high: at", unit: "mg/dL", path: \.stuckLevel, range: 140 ... 260, step: 5),
        PlanNumber(key: "soonerNotBeforeMinutes", group: "Sooner", label: "Not in the first", unit: "min", path: \.soonerNotBeforeMinutes, range: 0 ... 90, step: 5),
        PlanNumber(key: "longSoonerNotBeforeMinutes", group: "Sooner", label: "Long meal: not in the first", unit: "min", path: \.longSoonerNotBeforeMinutes, range: 0 ... 180, step: 5),
        PlanNumber(key: "afterLevel", group: "After the scheduled portions", label: "More carbs only at", unit: "mg/dL", path: \.afterLevel, range: 140 ... 260, step: 5),
        PlanNumber(key: "afterGrams", group: "After the scheduled portions", label: "Each", unit: "g", path: \.afterGrams, range: 5 ... 30, step: 1),
        PlanNumber(key: "afterGapMinutes", group: "After the scheduled portions", label: "Spacing", unit: "min", path: \.afterGapMinutes, range: 20 ... 120, step: 5),
        PlanNumber(key: "endLevel", group: "At the end time", label: "Counts as still high at", unit: "mg/dL", path: \.endLevel, range: 140 ... 260, step: 5),
        PlanNumber(key: "roundGrams", group: "At the end time", label: "One round: each portion", unit: "g", path: \.roundGrams, range: 5 ... 30, step: 1),
        PlanNumber(key: "roundHours", group: "At the end time", label: "One round: over", unit: "h", path: \.roundHours, range: 0.5 ... 4, step: 0.5),
        PlanNumber(key: "lowBG", group: "Pause after a low or rescue", label: "Starts under", unit: "mg/dL", path: \.lowBG, range: 55 ... 90, step: 1),
        PlanNumber(key: "pauseMinMinutes", group: "Pause after a low or rescue", label: "Lasts at least", unit: "min", path: \.pauseMinMinutes, range: 0 ... 90, step: 5),
        PlanNumber(key: "resumeHigh", group: "Pause after a low or rescue", label: "Resumes at", unit: "mg/dL", path: \.resumeHigh, range: 100 ... 200, step: 5),
        PlanNumber(key: "resumeAfterMinutes", group: "Pause after a low or rescue", label: "Or after", unit: "min", path: \.resumeAfterMinutes, range: 20 ... 180, step: 5),
        PlanNumber(key: "resumeLevel", group: "Pause after a low or rescue", label: "Then needs glucose at", unit: "mg/dL", path: \.resumeLevel, range: 80 ... 160, step: 5),
        PlanNumber(key: "pauseMaxMinutes", group: "Pause after a low or rescue", label: "Lasts at most", unit: "min", path: \.pauseMaxMinutes, range: 30 ... 240, step: 5),
        PlanNumber(key: "alertClearMinutes", group: "Pause after a low or rescue", label: "Alert-only pause ends after clear", unit: "min", path: \.alertClearMinutes, range: 0 ... 60, step: 5),
        PlanNumber(key: "saferMinutes", group: "Pause after a low or rescue", label: "Safer choice: for", unit: "min", path: \.saferMinutes, range: 15 ... 180, step: 5),
        PlanNumber(key: "saferEndAt", group: "Pause after a low or rescue", label: "Safer choice: or until glucose is", unit: "mg/dL", path: \.saferEndAt, range: 100 ... 220, step: 5),
        PlanNumber(key: "risingBy", group: "Trend", label: "Rising: up in 15 minutes", unit: "mg/dL", path: \.risingBy, range: 10 ... 50, step: 1),
        PlanNumber(key: "fallingBy", group: "Trend", label: "Falling: down in 15 minutes", unit: "mg/dL", path: \.fallingBy, range: 10 ... 50, step: 1),
        PlanNumber(key: "lastAboveMinutes", group: "Last time", label: "Suggest more after this long above 180", unit: "min", path: \.lastAboveMinutes, range: 15 ... 240, step: 5),
        PlanNumber(key: "lastMorePercent", group: "Last time", label: "More by", unit: "%", path: \.lastMorePercent, range: 5 ... 50, step: 5),
        PlanNumber(key: "lastLessPercent", group: "Last time", label: "Less by, after a low", unit: "%", path: \.lastLessPercent, range: 5 ... 50, step: 5),
        PlanNumber(key: "lastLowFromMinutes", group: "Last time", label: "A low counts from", unit: "min after", path: \.lastLowFromMinutes, range: 0 ... 120, step: 5),
        PlanNumber(key: "lastLowToMinutes", group: "Last time", label: "A low counts until", unit: "min after", path: \.lastLowToMinutes, range: 120 ... 480, step: 15),
        PlanNumber(key: "lastLowLine", group: "Last time", label: "A low is under", unit: "mg/dL", path: \.lastLowLine, range: 54 ... 90, step: 1),
        PlanNumber(key: "fastRise", group: "Fast meals", label: "Fast: rose at least", unit: "mg/dL", path: \.fastRise, range: 30 ... 200, step: 5),
        PlanNumber(key: "fastMinutes", group: "Fast meals", label: "Within the first", unit: "min", path: \.fastMinutes, range: 30 ... 120, step: 5),
        PlanNumber(key: "lastLateMinutes", group: "Last time", label: "Late: the change goes to the later part after", unit: "min", path: \.lastLateMinutes, range: 30 ... 300, step: 15)
    ]

    public static let counts: [PlanCount] = [
        PlanCount(key: "defaultPortions", group: "Later carbs", label: "Portions when split", path: \.defaultPortions, range: 1 ... 8),
        PlanCount(key: "fastUses", group: "Fast meals", label: "Judged from the last uses", path: \.fastUses, range: 1 ... 5),
        PlanCount(key: "longPortions", group: "Later carbs", label: "Long meal: portions", path: \.longPortions, range: 1 ... 10),
        PlanCount(key: "maxEarlyInRow", group: "Sooner", label: "Most early portions in a row", path: \.maxEarlyInRow, range: 1 ... 5),
        PlanCount(key: "roundPortions", group: "At the end time", label: "One round: portions", path: \.roundPortions, range: 1 ... 6)
    ]

    public static let flags: [PlanFlag] = [
        PlanFlag(key: "nightAuto", group: "At the end time", label: "At night: add one round automatically", path: \.nightAuto),
        PlanFlag(key: "keepRescueHold", group: "Pause after a low or rescue", label: "Safer after rescue carbs: no automatic boluses until Rescue Hold also ends", path: \.keepRescueHold),
        PlanFlag(key: "forecastHoldOn", group: "Waits for the rise", label: "When only the forecast stops the bolus, offer it to wait for the rise", path: \.forecastHoldOn),
        PlanFlag(key: "turnOn", group: "Waits for the rise", label: "Give a share when glucose turns up, the rest as it keeps rising", path: \.turnOn),
        PlanFlag(key: "fastOn", group: "Fast meals", label: "Count fast meals all now", path: \.fastOn),
        PlanFlag(key: "lastTimeOn", group: "Last time", label: "Show how the meal went last time, with a suggestion", path: \.lastTimeOn),
        PlanFlag(key: "roundOutsideLimit", group: "At the end time", label: "The one round may go over the later-carbs limit", path: \.roundOutsideLimit)
    ]

    /// The defaults with the user's changes applied. A number outside its limits is pulled back inside.
    public static var settings: PlanSettings {
        var s = PlanSettings()
        let changed = store.dictionary(forKey: numbersKey) as? [String: Double] ?? [:]
        for n in numbers { if let v = changed[n.key] { s[keyPath: n.path] = min(max(v, n.range.lowerBound), n.range.upperBound) } }
        let ints = store.dictionary(forKey: countsKey) as? [String: Int] ?? [:]
        for c in counts { if let v = ints[c.key] { s[keyPath: c.path] = min(max(v, c.range.lowerBound), c.range.upperBound) } }
        for f in flags { if let b = store.object(forKey: "Plan.flag.\(f.key)") as? Bool { s[keyPath: f.path] = b } }
        return s
    }

    public static func set(_ key: String, to value: Double?) {
        var d = store.dictionary(forKey: numbersKey) as? [String: Double] ?? [:]
        d[key] = value
        store.set(d, forKey: numbersKey)
    }

    public static func setFlag(_ key: String, to value: Bool) { store.set(value, forKey: "Plan.flag.\(key)") }

    public static func setCount(_ key: String, to value: Int?) {
        var d = store.dictionary(forKey: countsKey) as? [String: Int] ?? [:]
        d[key] = value
        store.set(d, forKey: countsKey)
    }

    // Switches: "on", "off" or "compare".
    public static let switchNames = ["wait", "later", "sooner", "after", "end", "pause"]
    public static func mode(_ name: String) -> String { store.string(forKey: "Plan.switch.\(name)") ?? "on" }
    public static func setMode(_ name: String, _ mode: String) { store.set(mode, forKey: "Plan.switch.\(name)") }

    /// Which arm a date falls in for switches set to Compare: true = on.
    public static func compareArmOn(_ date: Date, calendar: Calendar = .current) -> Bool {
        let days = store.integer(forKey: compareBlockDaysKey)
        if days > 0, let from = store.object(forKey: compareFromKey) as? Date {
            let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: date)).day ?? 0
            return (max(0, n) / days) % 2 == 0
        }
        return calendar.component(.day, from: date) % 2 == 1
    }

    /// The switches as they stand for a meal logged at `date`; fixed on the plan from then on.
    public static func switches(at date: Date, calendar: Calendar = .current) -> PlanSwitches {
        var w = PlanSwitches()
        var arms: [String] = []
        func on(_ name: String) -> Bool {
            switch mode(name) {
            case "off": return false
            case "compare":
                let a = compareArmOn(date, calendar: calendar)
                arms.append("\(name):\(a ? "on" : "off")")
                return a
            default: return true
            }
        }
        w.wait = on("wait"); w.later = on("later"); w.sooner = on("sooner")
        w.after = on("after"); w.end = on("end"); w.pause = on("pause")
        w.arm = arms.joined(separator: ",")
        return w
    }
}

/// The stored waiting list. Every change is written to disk at once, so a restart loses nothing.
public final class PlanStore {
    public static let shared = PlanStore()
    public static let stateKey = "Plan.state"
    private let lock = NSLock()
    private var state: PlanState
    private let store: UserDefaults

    /// What the bolus calculator calls for now (carbs on board, glucose, trend, insulin on board; 80%), set by the app.
    /// Returns the calculator's amount and the insulin on board it used.
    public var calledForProvider: (() async -> (calledFor: Double, iob: Double)?)?
    /// Set by the dosing manager: watches for the pod to come free when a bolus is waiting on it.
    public var podBusyWatcher: (() -> Void)?
    public var lowAlertLevelProvider: (() -> Int)?
    public var lowHoldWorthyProvider: (() -> Bool)?
    /// A dose that failed, or an end-of-plan notice: (plan id, text, isFailure).
    public var noticeHandler: ((String, String, Bool) -> Void)?

    public init(store: UserDefaults = .standard) {
        self.store = store
        if let data = store.data(forKey: PlanStore.stateKey), let s = try? JSONDecoder().decode(PlanState.self, from: data) {
            state = s
        } else { state = PlanState() }
    }

    private var lastReadings: [PlanReading] = []

    /// The loop hands over the sensor readings it just read, for the watch and the card.
    public func note(readings: [PlanReading]) { lock.lock(); lastReadings = readings; lock.unlock() }

    /// The trend from the last readings the loop saw, and whether the newest is fresh.
    public func trendNow(_ s: PlanSettings, now: Date = Date()) -> (trend: PlanTrend?, fresh: Bool) {
        lock.lock(); let r = lastReadings; lock.unlock()
        guard let last = r.last else { return (nil, false) }
        let age = now.timeIntervalSince(last.at) / 60
        return (PlanEngine.trend(r, s), age <= s.freshMinutes && age >= -1)
    }

    public var snapshot: PlanState { lock.lock(); defer { lock.unlock() }; return state }

    @discardableResult public func mutate<T>(_ body: (inout PlanState) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        let before = state
        let r = body(&state)
        if state != before, let data = try? JSONEncoder().encode(state) { store.set(data, forKey: PlanStore.stateKey) }
        return r
    }

    /// A new plan. A waiting bolus switches automatic boluses off at once (not at the next loop),
    /// so the loop cannot dose for the meal's carbs in between.
    public func add(_ plan: MealPlan, _ s: PlanSettings = PlanConfig.settings) {
        mutate { st in
            st.plans.append(plan)
            if plan.waitingUnits > 0, plan.podBusy == true || (plan.startBG ?? 0) < s.smbBackAt { st.smbOff = true; st.smbOffWhy = "bolus waiting" }
        }
    }
    public func step(_ inputs: PlanInputs, _ s: PlanSettings) -> [PlanAction] { mutate { PlanEngine.step(&$0, inputs, s) } }

    public var holdsAutomaticBoluses: Bool { PlanConfig.enabled && snapshot.smbOff }
    public var waitingUnits: Double { PlanConfig.enabled ? PlanEngine.waitingUnits(snapshot) : 0 }
    /// The safer after-rescue choice is holding automatic boluses right now.
    public var saferRescueHolding: Bool {
        guard PlanConfig.enabled else { return false }
        let s = PlanConfig.settings
        let seen = trendNow(s)
        return PlanEngine.saferRescueHolds(snapshot, bg: seen.fresh ? seen.trend?.bg : nil, at: Date(), s)
    }

    /// The Pause rule is the one acting after a low or rescue carbs right now.
    public var pauseRuleActs: Bool {
        PlanConfig.enabled && PlanEngine.pauseRuleActs(snapshot, default: PlanConfig.switches(at: Date()).pause)
    }

    public var paused: Bool { PlanConfig.enabled && snapshot.pause != nil }
    public var running: [MealPlan] { snapshot.plans.filter { $0.finishedAt == nil } }

    /// A released bolus the pump did not confirm: taken back out of "given" and shown on the card. Never retried by itself.
    public func noteFailed(plan id: String, units: Double) {
        mutate { st in
            guard let k = st.plans.firstIndex(where: { $0.id == id }) else { return }
            st.plans[k].givenUnits = max(0, st.plans[k].givenUnits - units)
            st.plans[k].failedUnits = (st.plans[k].failedUnits ?? 0) + units
        }
    }

    /// A release the pump certainly did not start (it was busy, suspended or not connected): the units go
    /// back on the waiting list as they were.
    public func putBack(plan id: String, units: Double, podBusy: Bool) {
        mutate { st in
            guard let k = st.plans.firstIndex(where: { $0.id == id }) else { return }
            st.plans[k].givenUnits = max(0, st.plans[k].givenUnits - units)
            st.plans[k].waitingUnits += units
            if podBusy { st.plans[k].podBusy = true }
            if st.plans[k].givenUnits < 0.05 { st.plans[k].firstReleaseAt = nil }
            if st.plans[k].finishedAt != nil, podBusy { st.plans[k].finishedAt = nil }
        }
    }

    /// Insulin on board as the calculator last saw it, for the Max IOB check on "Give now".
    public var lastIOB: Double?

    /// A carb entry that could not be saved: the portion goes back on the list.
    public func noteCarbsNotSaved(plan id: String, grams: Double, kind: String) {
        mutate { st in
            guard let k = st.plans.firstIndex(where: { $0.id == id }) else { return }
            if kind == "after" { st.plans[k].extraGrams = max(0, st.plans[k].extraGrams - grams) }
            else if let n = st.plans[k].portions.lastIndex(where: { $0.enteredAt != nil }) { st.plans[k].portions[n].enteredAt = nil; st.plans[k].portions[n].early = nil }
        }
    }
}

// MARK: - Paste a change (Foundation only)
//
// Settings > Meals and Rescue > Paste a change. A short text, written for the owner, that names
// saved meals (and uses in their logs) and the new values of a few fields. Nothing else can be
// reached from it: no settings, no limits, no pump, no running meal plan, no carb or insulin entry.
// This part only reads the text and works out the changed meals; the page shows what will change
// and saves after he confirms. Every text can be undone by pasting the reverse it produces.
//
// {"trioChange": 1, "note": "...", "changes": [
//   {"meal": "<meal id>", "name": "<name, checked>", "expect": {"typedTotal": null}, "set": {"typedTotal": 80}},
//   {"meal": "<meal id>", "use": "<use id>", "expect": {"enteredGrams": 32}, "set": {"enteredGrams": 80}},
//   {"meal": "<meal id>", "use": "<use id>", "remove": true}
// ]}

public enum PasteChange {
    public struct Outcome {
        /// One line per changed field, in plain words, old value and new value.
        public var lines: [String]
        /// The whole list of meals as it will be saved (JSON objects).
        public var meals: [[String: Any]]
        /// Ids of the meals that change, in order, with the words that changed for each.
        public var changed: [(id: String, name: String, words: [String])]
        /// The text that puts everything back; nil when a use is removed (that cannot be pasted back).
        public var undo: String?
        public var note: String
    }

    public struct Failure: Error, Equatable {
        public var text: String
        public init(_ text: String) { self.text = text }
    }

    enum Kind { case int(ClosedRange<Int>), double(ClosedRange<Double>), bool, text([String]?, Int) }

    /// The fields of a saved meal a text may set. `dosing`: only for a meal without strategies
    /// (with strategies, the numbers mirror the default strategy and are changed on the meal's page).
    static let mealFields: [String: (kind: Kind, optional: Bool, dosing: Bool)] = [
        "name": (.text(nil, 80), false, false),
        "starred": (.bool, false, false),
        "carbsNow": (.int(0 ... 300), false, true),
        "laterStart": (.int(0 ... 600), false, true),
        "portions": (.int(0 ... 12), false, true),
        "portionGrams": (.int(0 ... 60), false, true),
        "portionMinutes": (.int(5 ... 240), false, true),
        "uses": (.int(0 ... 100_000), false, false),
        "longMeal": (.bool, true, false),
        "size": (.text(["small", "medium", "large"], 10), true, false),
        "speed": (.text(["fast", "normal", "slow"], 10), true, false),
        "typedTotal": (.int(0 ... 300), true, false)
    ]

    /// The fields of one use in a meal's log.
    static let useFields: [String: (kind: Kind, optional: Bool)] = [
        "carbsNow": (.double(0 ... 300), false),
        "carbsLater": (.double(0 ... 300), false),
        "units": (.double(0 ... 30), false),
        "enteredGrams": (.double(0 ... 300), true),
        "photoGrams": (.double(0 ... 500), true),
        "ratio": (.double(2 ... 40), true),
        "portion": (.text(nil, 20), false)
    ]

    static func isNull(_ v: Any?) -> Bool { v == nil || v is NSNull }

    static func bool(_ v: Any) -> Bool? {
        if type(of: v) == Bool.self { return v as? Bool }
        if let n = v as? NSNumber, String(cString: n.objCType) == "c" { return n.boolValue }
        return nil
    }

    static func number(_ v: Any) -> Double? {
        guard bool(v) == nil else { return nil }
        if let n = v as? NSNumber { return n.doubleValue }
        if let i = v as? Int { return Double(i) }
        return v as? Double
    }

    /// A value as it is shown.
    static func words(_ v: Any?) -> String {
        if isNull(v) { return "nothing" }
        if let b = bool(v!) { return b ? "yes" : "no" }
        if let n = number(v!) { return n == n.rounded() ? String(Int(n)) : String(format: "%.2f", n) }
        return "\u{201C}\(v!)\u{201D}"
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        if isNull(a) || isNull(b) { return isNull(a) && isNull(b) }
        if let x = bool(a!), let y = bool(b!) { return x == y }
        if let x = number(a!), let y = number(b!) { return abs(x - y) < 0.005 }
        if let x = a as? String, let y = b as? String { return x == y }
        return false
    }

    /// Checks one new value against the field's kind. Returns the value to store, or why not.
    static func checked(_ value: Any, _ kind: Kind, optional: Bool, field: String) -> Result<Any, Failure> {
        if isNull(value) {
            return optional ? .success(NSNull()) : .failure(Failure("\u{201C}\(field)\u{201D} cannot be empty."))
        }
        switch kind {
        case let .int(range):
            guard let n = number(value), n == n.rounded(), range.contains(Int(n)) else {
                return .failure(Failure("\u{201C}\(field)\u{201D} must be a whole number from \(range.lowerBound) to \(range.upperBound)."))
            }
            return .success(Int(n))
        case let .double(range):
            guard let n = number(value), range.contains(n) else {
                return .failure(Failure("\u{201C}\(field)\u{201D} must be a number from \(Int(range.lowerBound)) to \(Int(range.upperBound))."))
            }
            return .success(n)
        case .bool:
            guard let b = bool(value) else { return .failure(Failure("\u{201C}\(field)\u{201D} must be true or false.")) }
            return .success(b)
        case let .text(allowed, limit):
            guard let s = value as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, s.count <= limit else {
                return .failure(Failure("\u{201C}\(field)\u{201D} must be text of at most \(limit) characters."))
            }
            if let allowed, !allowed.contains(s) {
                return .failure(Failure("\u{201C}\(field)\u{201D} must be one of: \(allowed.joined(separator: ", "))."))
            }
            return .success(s)
        }
    }

    static func useLabel(_ use: [String: Any], tz: TimeZone) -> String {
        guard let seconds = (use["date"]).flatMap({ number($0) }) else { return "use" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "MMM d, h:mm a"
        return "use of " + f.string(from: Date(timeIntervalSinceReferenceDate: seconds))
    }

    /// Reads a pasted text against the saved meals (as JSON objects, dates as stored). Changes
    /// nothing. Any problem with any part rejects the whole text.
    public static func read(_ text: String, meals: [[String: Any]], tz: TimeZone = .current) -> Result<Outcome, Failure> {
        guard text.utf8.count <= 20000 else { return .failure(Failure("The text is too long.")) }
        // Text copied through Messages or Notes can arrive with curly quotes.
        let cleaned = text
            .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = cleaned.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return .failure(Failure("This is not a change text: it could not be read.")) }
        guard let version = root["trioChange"].flatMap({ number($0) }), version == 1 else {
            return .failure(Failure("This is not a change text for this build (trioChange must be 1)."))
        }
        guard Set(root.keys).isSubset(of: ["trioChange", "note", "changes"]) else {
            return .failure(Failure("The text has a part this build does not know. Nothing was changed."))
        }
        guard let changes = root["changes"] as? [[String: Any]], !changes.isEmpty, changes.count <= 40 else {
            return .failure(Failure("The text names no changes (or more than 40)."))
        }
        var list = meals
        var lines: [String] = []
        var changed: [(id: String, name: String, words: [String])] = []
        var undo: [[String: Any]] = []
        var canUndo = true

        func note(_ id: String, _ name: String, _ line: String) {
            lines.append(line)
            if let k = changed.firstIndex(where: { $0.id == id }) { changed[k].words.append(line) } else { changed.append((id, name, [line])) }
        }

        for (n, change) in changes.enumerated() {
            let at = "Change \(n + 1): "
            guard Set(change.keys).isSubset(of: ["meal", "name", "use", "expect", "set", "remove"]) else {
                return .failure(Failure(at + "it has a part this build does not know."))
            }
            guard let mealId = change["meal"] as? String, let m = list.firstIndex(where: { ($0["id"] as? String) == mealId }) else {
                return .failure(Failure(at + "no saved meal has that id."))
            }
            let mealName = (list[m]["name"] as? String) ?? "Meal"
            if let name = change["name"] as? String, name.lowercased() != mealName.lowercased() {
                return .failure(Failure(at + "the meal with that id is \u{201C}\(mealName)\u{201D}, not \u{201C}\(name)\u{201D}."))
            }
            let expect = change["expect"] as? [String: Any] ?? [:]
            let set = change["set"] as? [String: Any] ?? [:]
            let remove = change["remove"].flatMap { bool($0) } ?? false

            if let useId = change["use"] as? String {
                var log = list[m]["useLog"] as? [[String: Any]] ?? []
                guard let u = log.firstIndex(where: { ($0["id"] as? String) == useId }) else {
                    return .failure(Failure(at + "\(mealName) has no use with that id."))
                }
                let label = useLabel(log[u], tz: tz)
                for (field, want) in expect {
                    guard useFields[field] != nil else { return .failure(Failure(at + "\u{201C}\(field)\u{201D} cannot be checked.")) }
                    guard same(log[u][field], want) else {
                        return .failure(Failure(at + "\(mealName), \(label): \(field) is \(words(log[u][field])), not \(words(want)) as the text expects."))
                    }
                }
                if remove {
                    guard set.isEmpty else { return .failure(Failure(at + "a use is either removed or changed, not both.")) }
                    log.remove(at: u)
                    list[m]["useLog"] = log
                    canUndo = false
                    note(mealId, mealName, "\(mealName): the \(label) is removed from its log.")
                    continue
                }
                guard !set.isEmpty else { return .failure(Failure(at + "nothing to set.")) }
                var back: [String: Any] = [:], forward: [String: Any] = [:]
                for field in set.keys.sorted() {
                    guard let rule = useFields[field] else {
                        return .failure(Failure(at + "\u{201C}\(field)\u{201D} of a use cannot be changed by a pasted text."))
                    }
                    switch checked(set[field]!, rule.kind, optional: rule.optional, field: field) {
                    case let .failure(f): return .failure(Failure(at + f.text))
                    case let .success(value):
                        let old = log[u][field]
                        guard !same(old, value) else { continue }
                        back[field] = old ?? NSNull(); forward[field] = value
                        if isNull(value) { log[u].removeValue(forKey: field) } else { log[u][field] = value }
                        note(mealId, mealName, "\(mealName), \(label): \(field) \(words(old)) \u{2192} \(words(value))")
                    }
                }
                list[m]["useLog"] = log
                if !back.isEmpty { undo.insert(["meal": mealId, "use": useId, "expect": forward, "set": back], at: 0) }
                continue
            }

            guard !remove else { return .failure(Failure(at + "a saved meal cannot be removed by a pasted text.")) }
            guard !set.isEmpty else { return .failure(Failure(at + "nothing to set.")) }
            for (field, want) in expect {
                guard mealFields[field] != nil else { return .failure(Failure(at + "\u{201C}\(field)\u{201D} cannot be checked.")) }
                guard same(list[m][field], want) else {
                    return .failure(Failure(at + "\(mealName): \(field) is \(words(list[m][field])), not \(words(want)) as the text expects."))
                }
            }
            var back: [String: Any] = [:], forward: [String: Any] = [:]
            for field in set.keys.sorted() {
                guard let rule = mealFields[field] else {
                    return .failure(Failure(at + "\u{201C}\(field)\u{201D} of a meal cannot be changed by a pasted text."))
                }
                if rule.dosing, !isNull(list[m]["strategies"]) {
                    return .failure(Failure(at + "\(mealName) has strategies: change \u{201C}\(field)\u{201D} on the meal's own page."))
                }
                switch checked(set[field]!, rule.kind, optional: rule.optional, field: field) {
                case let .failure(f): return .failure(Failure(at + f.text))
                case let .success(value):
                    let old = list[m][field]
                    guard !same(old, value) else { continue }
                    back[field] = old ?? NSNull(); forward[field] = value
                    if isNull(value) { list[m].removeValue(forKey: field) } else { list[m][field] = value }
                    note(mealId, mealName, "\(mealName): \(field) \(words(old)) \u{2192} \(words(value))")
                }
            }
            if !back.isEmpty { undo.insert(["meal": mealId, "expect": forward, "set": back], at: 0) }
        }
        guard !lines.isEmpty else { return .failure(Failure("Everything in this text is already so. Nothing to change.")) }
        var undoText: String?
        if canUndo, !undo.isEmpty,
           let d = try? JSONSerialization.data(withJSONObject: ["trioChange": 1, "note": "Undo", "changes": undo], options: [.sortedKeys])
        {
            undoText = String(data: d, encoding: .utf8)
        }
        return .success(Outcome(lines: lines, meals: list, changed: changed, undo: undoText, note: (root["note"] as? String) ?? ""))
    }
}

// MARK: - Restore a deleted meal (2026-12-14)
//
// The one text that makes carb entries: it puts back the carbs of a meal that was deleted by
// mistake, each at its own time, and only when every time is older than the loop's carb
// absorption window plus an hour, so none of it counts as carbs on board (no insulin follows).
//
// {"trioChange": 1, "restoreMeal": {"name": "Chili with Tortilla Chips",
//   "entries": [{"at": "2026-12-14T17:45:13-06:00", "grams": 45}, ...]}}

public enum RestoreMeal {
    public struct Entry: Equatable { public var at: Date; public var grams: Double }
    public struct Outcome { public var name: String; public var entries: [Entry]; public var lines: [String] }

    public static func isRestore(_ text: String) -> Bool { text.contains("\"restoreMeal\"") }

    /// `minAgeHours`: the absorption window plus a margin. `tz` only words the lines.
    public static func read(_ text: String, now: Date, minAgeHours: Double, tz: TimeZone = .current) -> Result<Outcome, PasteChange.Failure> {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .failure(.init("The text is not readable. Paste it whole, from { to }.")) }
        guard PasteChange.number(root["trioChange"] ?? NSNull()) == 1 else { return .failure(.init("This is not a change text for this Trio.")) }
        guard let r = root["restoreMeal"] as? [String: Any] else { return .failure(.init("No meal to restore.")) }
        guard let name = r["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty, name.count <= 80 else {
            return .failure(.init("The meal has no name."))
        }
        guard let list = r["entries"] as? [[String: Any]], !list.isEmpty, list.count <= 8 else {
            return .failure(.init("Give 1 to 8 entries."))
        }
        let iso = ISO8601DateFormatter()
        var entries: [Entry] = []
        for e in list {
            guard let s = e["at"] as? String, let at = iso.date(from: s) else { return .failure(.init("An entry has no readable time.")) }
            guard let g = PasteChange.number(e["grams"] ?? NSNull()), g >= 1, g <= 150 else {
                return .failure(.init("An entry's grams must be 1 to 150."))
            }
            guard now.timeIntervalSince(at) <= 48 * 3600 else { return .failure(.init("Only meals from the last 48 hours.")) }
            guard now.timeIntervalSince(at) >= minAgeHours * 3600 else {
                let ok = at.addingTimeInterval(minAgeHours * 3600)
                let f = DateFormatter(); f.timeZone = tz; f.dateStyle = .none; f.timeStyle = .short
                return .failure(.init("Not yet: carbs from \(f.string(from: at)) would still count as on board and the loop would dose for them. Paste this again after \(f.string(from: ok))."))
            }
            entries.append(Entry(at: at, grams: g))
        }
        let total = entries.reduce(0) { $0 + $1.grams }
        guard total <= 300 else { return .failure(.init("More than 300 g in all.")) }
        let f = DateFormatter(); f.timeZone = tz; f.dateStyle = .none; f.timeStyle = .short
        var lines = entries.sorted { $0.at < $1.at }.map { "\(Int($0.grams)) g at \(f.string(from: $0.at)), as eaten" }
        lines.insert("Puts back \(name): \(Int(total)) g in \(entries.count) entries at their own times. History, Nightscout and Apple Health get them again. Too old to count as carbs on board: no insulin follows.", at: 0)
        return .success(Outcome(name: name, entries: entries.sorted { $0.at < $1.at }, lines: lines))
    }
}
