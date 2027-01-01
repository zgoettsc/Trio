import Combine
import CoreData
import Foundation
import LoopKit
import LoopKitUI
import SwiftDate
import Swinject
import UserNotifications

protocol APSManager {
    func heartbeat(date: Date)
    func enactBolus(amount: Double, isSMB: Bool, callback: ((Bool, String) -> Void)?) async
    var pumpManager: PumpManagerUI? { get set }
    var bluetoothManager: BluetoothStateManager? { get }
    var pumpDisplayState: CurrentValueSubject<PumpDisplayState?, Never> { get }
    var pumpName: CurrentValueSubject<String, Never> { get }
    var isLooping: CurrentValueSubject<Bool, Never> { get }
    var lastLoopDate: Date { get }
    var lastLoopDateSubject: PassthroughSubject<Date, Never> { get }
    var bolusProgress: CurrentValueSubject<Decimal?, Never> { get }
    var pumpExpiresAtDate: CurrentValueSubject<Date?, Never> { get }
    var pumpActivatedAtDate: CurrentValueSubject<Date?, Never> { get }
    var isManualTempBasal: Bool { get }
    var isScheduledBasal: Bool? { get }
    var isSuspended: Bool { get }
    func enactTempBasal(rate: Double, duration: TimeInterval) async
    func determineBasal() async throws
    func determineBasalSync() async throws
    func simulateDetermineBasal(
        simulatedCarbsAmount: Decimal,
        simulatedBolusAmount: Decimal,
        simulatedCarbsDate: Date?
    ) async -> Determination?
    func roundBolus(amount: Decimal) -> Decimal
    var lastError: CurrentValueSubject<Error?, Never> { get }
    func cancelBolus(_ callback: ((Bool, String) -> Void)?) async
    var iobFileDidUpdate: PassthroughSubject<Void, Never> { get }
}

enum APSError: LocalizedError {
    case pumpError(Error)
    case invalidPumpState(message: String)
    case glucoseError(message: String)
    case apsError(message: String)
    case manualBasalTemp(message: String)

    var errorDescription: String? {
        switch self {
        case let .pumpError(error):
            return String(localized: "Pump Error (\(error.localizedDescription)).")
        case let .invalidPumpState(message):
            return String(localized: "Invalid Pump State (\(message)).")
        case let .glucoseError(message):
            return String(localized: "Invalid Glucose (\(message)).")
        case let .apsError(message):
            return String(localized: "Invalid Algorithm Response (\(message)).")
        case let .manualBasalTemp(message):
            return String(localized: "Manual Temporary Basal Rate (\(message)). Looping suspended.")
        }
    }

    static func pumpErrorMatches(message: String) -> Bool {
        message.contains(String(localized: "Pump Error"))
    }

    static func pumpWarningMatches(message: String) -> Bool {
        message.contains(String(localized: "Invalid Pump State")) || message
            .contains("PumpMessage") || message
            .contains("PumpOpsError") || message.contains("RileyLink") || message
            .contains(String(localized: "Pump did not respond in time"))
    }
}

final class BaseAPSManager: APSManager, Injectable {
    private let processQueue = DispatchQueue(label: "BaseAPSManager.processQueue")
    @Injected() private var storage: FileStorage!
    @Injected() private var pumpHistoryStorage: PumpHistoryStorage!
    @Injected() private var alertHistoryStorage: AlertHistoryStorage!
    @Injected() private var tempTargetsStorage: TempTargetsStorage!
    @Injected() private var carbsStorage: CarbsStorage!
    @Injected() private var determinationStorage: DeterminationStorage!
    @Injected() private var deviceDataManager: DeviceDataManager!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var tddStorage: TDDStorage!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var profileManager: ProfileManager!
    @Injected() private var signalPipeline: OrefSignalPipeline!
    @Injected() private var algorithmTelemetryManager: AlgorithmTelemetryManager!
    private lazy var mealClassifier: MealClassifier = {
        MealClassifier(
            settingsManager: settingsManager,
            telemetry: algorithmTelemetryManager,
            viewContext: CoreDataStack.shared.persistentContainer.viewContext
        )
    }()
    @Persisted(key: "lastLoopStartDate") private var lastLoopStartDate: Date = .distantPast
    @Persisted(key: "lastLoopDate") var lastLoopDate: Date = .distantPast {
        didSet {
            lastLoopDateSubject.send(lastLoopDate)
        }
    }

    let viewContext = CoreDataStack.shared.persistentContainer.viewContext
    let privateContext = CoreDataStack.shared.newTaskContext()

    private var openAPS: OpenAPS!

    private var lifetime = Lifetime()

    private var backgroundTaskID: UIBackgroundTaskIdentifier?
    /// Closed Loop as the last loop saw it, to write a flip down when it happens.
    private var lastClosedLoopSeen: Bool?

    var pumpManager: PumpManagerUI? {
        get { deviceDataManager.pumpManager }
        set { deviceDataManager.pumpManager = newValue }
    }

    var bluetoothManager: BluetoothStateManager? { deviceDataManager.bluetoothManager }

    @Persisted(key: "isManualTempBasal") var isManualTempBasal: Bool = false

    @Persisted(key: "isScheduledBasal") var isScheduledBasal: Bool? = false

    @Persisted(key: "isSuspended") var isSuspended: Bool = false

    let isLooping = CurrentValueSubject<Bool, Never>(false)
    let lastLoopDateSubject = PassthroughSubject<Date, Never>()
    let lastError = CurrentValueSubject<Error?, Never>(nil)
    let iobFileDidUpdate = PassthroughSubject<Void, Never>()

    let bolusProgress = CurrentValueSubject<Decimal?, Never>(nil)

    var pumpDisplayState: CurrentValueSubject<PumpDisplayState?, Never> {
        deviceDataManager.pumpDisplayState
    }

    var pumpName: CurrentValueSubject<String, Never> {
        deviceDataManager.pumpName
    }

    var pumpExpiresAtDate: CurrentValueSubject<Date?, Never> {
        deviceDataManager.pumpExpiresAtDate
    }

    var pumpActivatedAtDate: CurrentValueSubject<Date?, Never> {
        deviceDataManager.pumpActivatedAtDate
    }

    var settings: TrioSettings {
        get { settingsManager.settings }
        set { settingsManager.settings = newValue }
    }

    init(resolver: Resolver) {
        injectServices(resolver)
        // Unified meal plan: a bolus waiting on a busy pod asks for this watcher when it is logged.
        PlanStore.shared.podBusyWatcher = { [weak self] in self?.watchForFreePod() }
        openAPS = OpenAPS(storage: storage, tddStorage: tddStorage)
        subscribe()
        lastLoopDateSubject.send(lastLoopDate)

        isLooping
            .weakAssign(to: \.deviceDataManager.loopInProgress, on: self)
            .store(in: &lifetime)
    }

    private func subscribe() {
        if settingsManager.settings.units == .mmolL {
            let wasParsed = storage.parseOnFileSettingsToMgdL()
            if wasParsed {
                Task {
                    do {
                        try await openAPS.createProfiles()
                    } catch {
                        debug(
                            .apsManager,
                            "\(DebuggingIdentifiers.failed) Error creating profiles: \(error)"
                        )
                    }
                }
            }
        }

        deviceDataManager.recommendsLoop
            .receive(on: processQueue)
            .sink { [weak self] in
                self?.loop()
            }
            .store(in: &lifetime)
        pumpManager?.addStatusObserver(self, queue: processQueue)

        deviceDataManager.errorSubject
            .receive(on: processQueue)
            .map { APSError.pumpError($0) }
            .sink {
                self.processError($0)
            }
            .store(in: &lifetime)

        deviceDataManager.bolusTrigger
            .receive(on: processQueue)
            .sink { bolusing in
                if bolusing {
                    self.createBolusReporter()
                } else {
                    self.clearBolusReporter()
                }
            }
            .store(in: &lifetime)

        deviceDataManager.scheduledBasal
            .receive(on: processQueue)
            .sink { scheduledBasal in
                self.isScheduledBasal = scheduledBasal
            }
            .store(in: &lifetime)

        deviceDataManager.suspended
            .receive(on: processQueue)
            .sink { suspended in
                self.isSuspended = suspended
            }
            .store(in: &lifetime)

        // manage a manual Temp Basal from PumpManager - force loop() after manual temp basal is cancelled or finishes
        deviceDataManager.manualTempBasal
            .receive(on: processQueue)
            .sink { manualBasal in
                if manualBasal {
                    self.isManualTempBasal = true
                } else {
                    if self.isManualTempBasal {
                        self.isManualTempBasal = false
                        self.loop()
                    }
                }
            }
            .store(in: &lifetime)
    }

    func heartbeat(date: Date) {
        deviceDataManager.heartbeat(date: date)
        // Check for scheduled therapy profile switch
        profileManager.checkForScheduledSwitch()
    }

    // Loop entry point
    private func loop() {
        Task { [weak self] in
            guard let self else { return }

            // Check if we can start a new loop
            guard await self.canStartNewLoop() else { return }

            // Setup loop and background task
            var (loopStatRecord, backgroundTask) = await self.setupLoop()

            do {
                // Execute loop logic
                try await self.executeLoop(loopStatRecord: &loopStatRecord)

                requestNightscoutUpload(
                    [.carbs, .pumpHistory, .overrides, .tempTargets],
                    source: "APSManager"
                )
            } catch {
                var updatedStats = loopStatRecord
                updatedStats.end = Date()
                updatedStats.duration = roundDouble((updatedStats.end! - updatedStats.start).timeInterval / 60, 2)
                updatedStats.loopStatus = error.localizedDescription
                await loopCompleted(error: error, loopStatRecord: updatedStats)
                debug(.apsManager, "\(DebuggingIdentifiers.failed) Failed to complete Loop: \(error)")
            }

            // Cleanup background task
            if let backgroundTask = backgroundTask {
                await UIApplication.shared.endBackgroundTask(backgroundTask)
                self.backgroundTaskID = .invalid
            }
        }
    }

    private func canStartNewLoop() async -> Bool {
        // Check if too soon for next loop
        if lastLoopDate > lastLoopStartDate {
            guard lastLoopStartDate.addingTimeInterval(Config.loopInterval) < Date() else {
                debug(.apsManager, "Not enough time have passed since last loop at : \(lastLoopStartDate)")
                return false
            }
        }

        // Check if loop already in progress
        guard !isLooping.value else {
            warning(.apsManager, "Loop already in progress. Skip recommendation.")
            return false
        }

        return true
    }

    private func setupLoop() async -> (LoopStats, UIBackgroundTaskIdentifier?) {
        // Start background task
        let backgroundTask = await UIApplication.shared.beginBackgroundTask(withName: "Loop starting") { [weak self] in
            guard let self, let backgroundTask = self.backgroundTaskID else { return }
            Task {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
            self.backgroundTaskID = .invalid
        }
        backgroundTaskID = backgroundTask

        // Set loop start time
        lastLoopStartDate = Date()

        // Calculate interval from previous loop
        let interval = await calculateLoopInterval()

        // Create initial loop stats record
        let loopStatRecord = LoopStats(
            start: lastLoopStartDate,
            loopStatus: "Starting",
            interval: interval
        )

        isLooping.send(true)

        return (loopStatRecord, backgroundTask)
    }

    private func executeLoop(loopStatRecord: inout LoopStats) async throws {
        // Unified meal plan: step the waiting list once, before the loop's own calculation, so a
        // released bolus or an entered portion is already counted when the loop decides.
        await stepMealPlans()
        try await determineBasal()

        // Handle open loop
        guard settings.closedLoop else {
            loopStatRecord.end = Date()
            loopStatRecord.duration = roundDouble((loopStatRecord.end! - loopStatRecord.start).timeInterval / 60, 2)
            loopStatRecord.loopStatus = "Success"
            await loopCompleted(loopStatRecord: loopStatRecord)
            return
        }

        // Handle closed loop
        try await enactDetermination()
        loopStatRecord.end = Date()
        loopStatRecord.duration = roundDouble((loopStatRecord.end! - loopStatRecord.start).timeInterval / 60, 2)
        loopStatRecord.loopStatus = "Success"
        await loopCompleted(loopStatRecord: loopStatRecord)
    }

    // MARK: - Unified meal plan (2026-12-13)

    /// True while planCalledForNow runs its extra calculation (see there).
    private var planExtraPass = false
    /// The lowest forecast of the newest calculation: a waiting bolus never goes while it is under the stop.
    private var planLastMinPred: Double?
    private static var rescueRepairDone = false

    /// What the calculator calls for now, from numbers that are fresh: the loop's calculation is
    /// run first, so an automatic bolus given since the last loop is already counted as insulin
    /// on board. (Sizing a release from the previous loop's numbers could land it on top of one.)
    private func planCalledForNow() async -> Double? {
        // This extra pass only refreshes the numbers; it is not written to the record as a loop.
        planExtraPass = true
        _ = try? await determineBasalSync()
        planExtraPass = false
        guard let answer = await PlanStore.shared.calledForProvider?() else { return nil }
        PlanStore.shared.lastIOB = answer.iob
        return answer.calledFor
    }

    /// One step of the waiting list per loop cycle. Carbs are stored and a released bolus is given
    /// before the loop's calculation runs. Nothing here runs unless the unified system is on.
    private func stepMealPlans() async {
        guard PlanConfig.enabled else { return }
        let planSettings = PlanConfig.settings
        let now = Date()

        // Sensor readings of the last hour, oldest first.
        var readings: [PlanReading] = []
        if let rows = try? await fetchGlucose(predicate: NSPredicate.predicateForOneHourAgo, fetchLimit: 14) {
            readings = await privateContext.perform {
                rows.compactMap { row -> PlanReading? in
                    guard let date = row.date else { return nil }
                    return PlanReading(at: date, bg: Double(row.glucose))
                }.sorted { $0.at < $1.at }
            }
        }
        PlanStore.shared.note(readings: readings)

        // Once per launch: a rescue edited in History before the fix came back as an ordinary meal
        // (flag lost, note kept). Any entry of the last 30 days whose note still says "Rescue" is a
        // rescue again, so it is not counted or dosed (owner, 2026-12-20).
        if !Self.rescueRepairDone {
            Self.rescueRepairDone = true
            let repaired: Int = await privateContext.perform {
                let request = CarbEntryStored.fetchRequest()
                request.predicate = NSPredicate(
                    format: "date >= %@ AND isFPU == NO AND (isRescueCarbs == NO OR isRescueCarbs == nil) AND note BEGINSWITH %@",
                    now.addingTimeInterval(-30 * 86400) as NSDate, "Rescue"
                )
                guard let rows = try? self.privateContext.fetch(request), !rows.isEmpty else { return 0 }
                for row in rows {
                    row.isRescueCarbs = true
                    if row.rescuePresetName == nil, let note = row.note, note.hasPrefix("Rescue: ") {
                        row.rescuePresetName = String(note.dropFirst("Rescue: ".count))
                    }
                }
                try? self.privateContext.save()
                return rows.count
            }
            if repaired > 0 {
                TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
                    kind: .plan, timestamp: now, windowId: nil,
                    payload: ["action": .string("rescuesRepaired"), "count": .int(repaired)]
                ))
            }
        }

        // The newest rescue carbs of the last four hours, entered by any route.
        let lastRescue: Date? = await privateContext.perform {
            let request = CarbEntryStored.fetchRequest()
            request.predicate = NSPredicate(
                format: "date >= %@ AND isFPU == NO AND isRescueCarbs == YES",
                now.addingTimeInterval(-4 * 3600) as NSDate
            )
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            request.fetchLimit = 1
            return (try? self.privateContext.fetch(request))?.first?.date
        }

        // Only a bolus still waiting needs the calculator (and the fresh numbers behind it).
        let calledFor = PlanStore.shared.waitingUnits > 0 ? await planCalledForNow() : nil
        let inputs = PlanInputs(
            now: now,
            readings: readings,
            loopAgeMinutes: now.timeIntervalSince(lastLoopDate) / 60,
            calledFor: calledFor,
            maxBolus: Double(truncating: settingsManager.pumpSettings.maxBolus as NSNumber),
            // Max IOB minus insulin on board. The calculator already bounds its own amount, so
            // this normally changes nothing; it binds when insulin on board has risen since that
            // amount was worked out. When it does bind the card says so, because a silent
            // withholding is what produced 31 December 2026.
            iobRoom: {
                let maxIOB = Double(truncating: settingsManager.preferences.maxIOB as NSDecimalNumber)
                guard let iob = PlanStore.shared.lastIOB else { return 99 }
                return max(0, maxIOB - iob)
            }(),
            lowAlertLevel: PlanStore.shared.lowAlertLevelProvider?() ?? 0,
            lowHoldWorthy: PlanStore.shared.lowHoldWorthyProvider?() ?? false,
            lastRescueAt: lastRescue,
            closedLoop: settings.closedLoop,
            night: NightConfig.current.isNight(now),
            pauseDefault: PlanConfig.switches(at: now).pause,
            minPredBG: planLastMinPred
        )
        let actions = PlanStore.shared.step(inputs, planSettings)
        await performPlanActions(actions, calledFor: calledFor, bg: readings.last?.bg, at: now)
    }

    /// A bolus he approved to give at once could not go because the pod was busy (usually with an
    /// automatic bolus). This watches for the pod to come free, for up to five minutes, then gives
    /// what is called for by then: never more than he approved, less if some insulin just went in.
    /// The loop cycle does the same on its next pass, so nothing depends on this watcher alone.
    private func watchForFreePod() {
        Task { [weak self] in
            for _ in 0 ..< 60 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, PlanConfig.enabled else { return }
                let waiting = PlanStore.shared.running.contains { $0.podBusy == true && $0.waitingUnits > 0 }
                guard waiting else { return }
                // Not while a loop cycle is running (it steps the list itself), and only once the pump is free.
                guard !self.isLooping.value, self.verifyStatus() == nil else { continue }
                let calledFor = await self.planCalledForNow()
                // A loop cycle may have started meanwhile: it steps the list itself, so leave it to that.
                guard !self.isLooping.value, self.verifyStatus() == nil else { continue }
                let planSettings = PlanConfig.settings
                let fresh = PlanStore.shared.trendNow(planSettings).fresh
                let actions = PlanStore.shared.mutate {
                    PlanEngine.releasePodBusy(
                        &$0, calledFor: calledFor,
                        maxBolus: Double(truncating: self.settingsManager.pumpSettings.maxBolus as NSNumber),
                        iobRoom: 99, fresh: fresh, at: Date(), planSettings
                    )
                }
                await self.performPlanActions(actions, calledFor: calledFor, bg: nil, at: Date())
                return
            }
        }
    }

    /// Carries out what a step of the list decided: stores carbs, gives a released bolus, posts a notice.
    private func performPlanActions(_ actions: [PlanAction], calledFor: Double?, bg: Double?, at now: Date) async {
        guard !actions.isEmpty else { return }
        let names = Dictionary(PlanStore.shared.snapshot.plans.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

        func record(_ action: String, plan: String, _ more: [String: AlgorithmTelemetryJSONValue] = [:]) {
            var payload: [String: AlgorithmTelemetryJSONValue] = [
                "action": .string(action), "plan": .string(plan), "meal": .string(names[plan] ?? ""),
                "bg": bg.map { AlgorithmTelemetryJSONValue.double($0) } ?? .null
            ]
            for (k, v) in more { payload[k] = v }
            algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(kind: .plan, timestamp: now, windowId: nil, payload: payload))
        }

        for action in actions {
            switch action {
            case let .carbs(plan, grams, kind):
                let entry = CarbsEntry(
                    id: UUID().uuidString,
                    createdAt: now,
                    actualDate: now,
                    carbs: Decimal(grams),
                    fat: nil,
                    protein: nil,
                    note: "\(names[plan] ?? "Meal"): later carbs (\(kind))",
                    enteredBy: CarbsEntry.local,
                    isFPU: false,
                    fpuID: nil,
                    isRescueCarbs: false,
                    rescuePresetName: nil,
                    tagIDs: nil
                )
                do {
                    try await carbsStorage.storeCarbs([entry], areFetchedFromRemote: false)
                    record("carbsEntered", plan: plan, ["grams": .double(grams), "how": .string(kind)])
                    AlertStatusStore.shared.noteActivity("\(names[plan] ?? "Meal"): \(Int(grams)) g entered")
                } catch {
                    PlanStore.shared.noteCarbsNotSaved(plan: plan, grams: grams, kind: kind)
                    record("carbsNotSaved", plan: plan, ["grams": .double(grams), "note": .string(error.localizedDescription)])
                }
            case let .bolus(plan, units, route):
                // The pump cannot take a bolus right now (busy with another, suspended, not set):
                // nothing was sent, so the units go back on the list as they were. No alert.
                if let blocked = verifyStatus() {
                    PlanStore.shared.putBack(plan: plan, units: units, podBusy: route == "pod free")
                    record("bolusPutBack", plan: plan, ["units": .double(units), "note": .string(blocked.localizedDescription)])
                    if route == "pod free" { watchForFreePod() }
                    continue
                }
                var outcome: (Bool, String)?
                await enactBolus(amount: units, isSMB: false) { success, message in
                    if outcome == nil { outcome = (success, message) }
                }
                if outcome?.0 == true {
                    record("bolusReleased", plan: plan, [
                        "units": .double(units), "route": .string(route),
                        "calledFor": calledFor.map { AlgorithmTelemetryJSONValue.double($0) } ?? .null
                    ])
                    AlertStatusStore.shared.noteActivity(String(format: "%@: %.2f U given", names[plan] ?? "Meal", units))
                } else {
                    // It was sent and not confirmed: delivery is uncertain. Never retried by itself;
                    // the card shows it and he decides.
                    PlanStore.shared.noteFailed(plan: plan, units: units)
                    let text = String(format: "%@: %.2f U NOT confirmed. %@", names[plan] ?? "Meal", units, outcome?.1 ?? "No answer from the pump.")
                    record("bolusFailed", plan: plan, ["units": .double(units), "note": .string(outcome?.1 ?? "no answer")])
                    PlanStore.shared.noticeHandler?(plan, text, true)
                }
            case let .notice(plan, text):
                record("notice", plan: plan, ["text": .string(text)])
                PlanStore.shared.noticeHandler?(plan, text, false)
            case let .log(plan, what, detail):
                record(what, plan: plan, ["detail": .string(detail)])
            }
        }
    }

    private func calculateLoopInterval() async -> Double? {
        do {
            return try await privateContext.perform {
                let requestStats = LoopStatRecord.fetchRequest() as NSFetchRequest<LoopStatRecord>
                let sortStats = NSSortDescriptor(key: "end", ascending: false)
                requestStats.sortDescriptors = [sortStats]
                requestStats.fetchLimit = 1
                let previousLoop = try self.privateContext.fetch(requestStats)

                if (previousLoop.first?.end ?? .distantFuture) < self.lastLoopStartDate {
                    return self.roundDouble(
                        (self.lastLoopStartDate - (previousLoop.first?.end ?? Date())).timeInterval / 60,
                        1
                    )
                }
                return nil
            }
        } catch {
            debugPrint("\(DebuggingIdentifiers.failed) \(#file) \(#function) Failed to fetch the last loop with error: \(error)")
            return nil
        }
    }

    // Loop exit point
    private func loopCompleted(error: Error? = nil, loopStatRecord: LoopStats) async {
        isLooping.send(false)

        if let error = error {
            warning(.apsManager, "Loop failed with error: \(error)")
            if let backgroundTask = backgroundTaskID {
                await UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTaskID = .invalid
            }
            processError(error)
        } else {
            debug(.apsManager, "Loop succeeded")
            lastLoopDate = Date()
            lastError.send(nil)
        }

        loopStats(loopStatRecord: loopStatRecord)

        // Persist signal pipeline data
        signalPipeline.save()

        if settings.closedLoop {
            await reportEnacted(wasEnacted: error == nil)
        }

        // End of the BG tasks
        if let backgroundTask = backgroundTaskID {
            await UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTaskID = .invalid
        }
    }

    private func verifyStatus() -> Error? {
        guard let pump = pumpManager else {
            return APSError.invalidPumpState(message: String(localized: "Pump not set"))
        }
        let status = pump.status.pumpStatus

        guard !status.bolusing else {
            return APSError.invalidPumpState(message: String(localized: "Pump is bolusing"))
        }

        guard !status.suspended else {
            return APSError.invalidPumpState(message: String(localized: "Pump suspended"))
        }

        let reservoir = storage.retrieve(OpenAPS.Monitor.reservoir, as: Decimal.self) ?? 100
        guard reservoir >= 0 else {
            return APSError.invalidPumpState(message: String(localized: "Reservoir is empty"))
        }

        return nil
    }

    func autosense() async throws -> Bool {
        guard let autosense = await storage.retrieveAsync(OpenAPS.Settings.autosense, as: Autosens.self),
              (autosense.timestamp ?? .distantPast).addingTimeInterval(30.minutes.timeInterval) > Date()
        else {
            let result = try await openAPS.autosense(shouldSmoothGlucose: settingsManager.settings.smoothGlucose)
            return result != nil
        }

        return false
    }

    /// Calculates and stores the Total Daily Dose (TDD)
    private func calculateAndStoreTDD() async throws {
        guard let pumpManager else { return }

        async let pumpHistory = pumpHistoryStorage.getPumpHistory()
        async let basalProfile = storage
            .retrieveAsync(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self) ??
            [BasalProfileEntry](from: OpenAPS.defaults(for: OpenAPS.Settings.basalProfile)) ??
            [] // OpenAPS.defaults ensures we at least get default rate of 1u/hr for 24 hrs

        // Calculate TDD
        let tddResult = try await tddStorage.calculateTDD(
            pumpManager: pumpManager,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile
        )

        // Store TDD in Core Data
        await tddStorage.storeTDD(tddResult)
    }

    func determineBasal() async throws {
        debug(.apsManager, "Start determine basal")

        try await calculateAndStoreTDD()

        // Fetch glucose asynchronously
        let glucose = try await fetchGlucose(predicate: NSPredicate.predicateForOneHourAgo, fetchLimit: 6)

        var invalidGlucoseError: String?

        // Perform the context-related checks and actions
        let isValidGlucoseData = await privateContext.perform { [weak self] in
            guard let self else { return false }

            guard glucose.count > 2 else {
                debug(.apsManager, "Not enough glucose data")
                invalidGlucoseError =
                    String(
                        localized: "Not enough glucose data. You need at least three glucose readings in the last six hours to run the algorithm."
                    )
                return false
            }

            let dateOfLastGlucose = glucose.first?.date
            guard dateOfLastGlucose ?? Date() >= Date().addingTimeInterval(-12.minutes.timeInterval) else {
                debug(.apsManager, "Glucose data is stale")
                invalidGlucoseError =
                    String(localized: "Glucose data is stale. The most recent glucose reading is from more than 12 minutes ago.")
                return false
            }

            return true
        }

        do {
            let now = Date()

            // Parallelize the fetches using async let
            async let currentTemp = fetchCurrentTempBasal(date: now)
            async let autosenseResult = autosense()

            _ = try await autosenseResult
            try await openAPS.createProfiles()
            let determination = try await openAPS.determineBasal(
                currentTemp: await currentTemp,
                shouldSmoothGlucose: settingsManager.settings.smoothGlucose,
                clock: now
            )
            iobFileDidUpdate.send(())
            planLastMinPred = (determination?.minPredBGFromReason ?? determination?.minPredBG).map { Double(truncating: $0 as NSNumber) }

            // Run signal pipeline (Phase 1: compute and log, no dosing changes)
            if let determination = determination, let bg = determination.bg {
                // Read insulin activity from oref IOB data (captures ALL delivery:
                // basals, temps, boluses, SMBs, corrections, external insulin)
                let activity: Double? = storage.retrieve(OpenAPS.Monitor.iob, as: [IOBEntry].self)?
                    .first.map { Double(truncating: $0.activity as NSNumber) }

                signalPipeline.processGlucose(
                    rawBG: Double(truncating: bg as NSNumber),
                    at: now,
                    activity: activity,
                    isf: determination.isf.map { Double(truncating: $0 as NSNumber) },
                    cr: determination.carbRatio.map { Double(truncating: $0 as NSNumber) }
                )
            }

            guard isValidGlucoseData else {
                throw APSError.glucoseError(message: "Glucose validation failed")
            }

            if let determination = determination {
                // Capture weak self in closure
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.broadcaster.notify(DeterminationObserver.self, on: .main) {
                        $0.determinationDidUpdate(determination)
                    }
                }
            }

            // Telemetry: log a loop sample iff a meal window is active. Outside windows
            // we don't write per-loop rows (would balloon to thousands of entries/day).
            // The manager itself gates on telemetryEnabled so this is cheap when off.
            logTelemetryLoopSample(determination: determination)
        } catch {
            iobFileDidUpdate.send(())

            // if we have a glucose validation error we might still run
            // determineBasal to try to get IoB and CoB updates but we
            // know that it will fail, so the invalidGlucoseError always
            // takes priority
            if let invalidGlucoseError = invalidGlucoseError {
                throw APSError.apsError(message: invalidGlucoseError)
            } else {
                throw APSError.apsError(message: "Error determining basal: \(error.localizedDescription)")
            }
        }
    }

    func determineBasalSync() async throws {
        _ = try await determineBasal()
    }

    /// Telemetry: emit one row per loop pass into loop.jsonl. We log CONTINUOUSLY (not
    /// only during meal windows) so we have the data we need for:
    /// - missed-meal detection (find unexplained rises with no carb entry)
    /// - basal / ISF / carb-ratio tuning (Claude-o-Tune style analysis)
    /// - quick-action validation (A/B compare meal vs non-meal periods)
    ///
    /// Volume: ~288 rows/day × ~600 bytes ≈ 170 KB/day → 5 MB/month. The manager
    /// short-circuits when telemetry is disabled so this is free when off.
    ///
    /// Floor activation is inferred from the oref reason string (Phase A heuristic).
    /// Phase B replaces this with a structured `rT.mealWindowFloor` field from the JS.
    /// Diagnostic: attempts to JSON-decode `snippet` as `type` and returns
    /// (success, error-description-if-failed). Both nil-snippet and empty-snippet
    /// produce (false, nil) so we can tell the JS-not-emitting case from a real
    /// decode failure.
    private static func tryDecodeSnippet<T: Decodable>(
        _ snippet: String?,
        as type: T.Type
    ) -> (Bool, String?) {
        guard let snippet, !snippet.isEmpty else { return (false, nil) }
        guard let data = snippet.data(using: .utf8) else { return (false, "snippet→utf8 failed") }
        do {
            _ = try JSONDecoder().decode(T.self, from: data)
            return (true, nil)
        } catch {
            return (false, String(describing: error))
        }
    }

    private func logTelemetryLoopSample(determination: Determination?) {
        guard !planExtraPass else { return }
        let s = settingsManager.settings
        guard s.telemetryEnabled else { return }

        let now = Date()
        let activatedAt = s.mealWindowActivationDate
        let minutesSinceOpen = activatedAt.map { now.timeIntervalSince($0) / 60 }

        let remainingMinutes: Double? = {
            guard let activatedAt else { return nil }
            let durationMinutes: Decimal = s.mealWindowCarbsConfirmed
                ? s.mealWindowExtendedDurationMinutes
                : s.mealWindowDurationMinutes
            // When behavior-based exit is on, the timer becomes a
            // *safety cap*, not the primary close mechanism — the
            // window's actual life is driven by signals
            // (peak-passed-and-dropping OR loop quiet in range; see
            // evaluateMealWindowExit). The display + the
            // mealWindowActive gate below must reflect the bigger cap,
            // otherwise the classifier / estimators / exit detector
            // all stop firing at the old 90/240 mark even though the
            // window is still meant to be running. Mirrors the cap
            // logic in AlgorithmTelemetryManager.auditExpiredMealWindow.
            let hardCap: Decimal = s.mealWindowBehaviorBasedExitEnabled
                ? s.mealWindowBehaviorExitMaxMinutes
                : 360
            let cappedDuration = min(durationMinutes, hardCap)
            return max(
                0,
                Double(truncating: cappedDuration as NSDecimalNumber) - now.timeIntervalSince(activatedAt) / 60
            )
        }()
        let mealWindowActive = (remainingMinutes ?? 0) > 0

        // Structured floor data from determine-basal.js (preferred). Falls back to
        // parsing the reason string if the structured field is missing (older oref).
        let reason = determination?.reason ?? ""
        let floor = determination?.mealWindowFloor
        let floorActivated = (floor?.activated ?? false) || reason.contains("Meal-window floor:")
        let floorPriorInsulinReq: Double? = floor?.prior.map { Double(truncating: $0 as NSNumber) }
        let floorMagnitude: Double? = floor?.floored.map { Double(truncating: $0 as NSNumber) }
        let floorVelocityFactor: Double? = floor?.factor.map { Double(truncating: $0 as NSNumber) }

        let sig = signalPipeline.latestOutput
        let adj = algorithmTelemetryManager?.currentAdjustments()
            ?? AlgorithmTelemetryAdjustmentSnapshot(
                overrideId: nil, overrideActive: false, overrideName: nil,
                overridePercentage: nil, overrideTargetMgdL: nil, overrideDuration: nil,
                overrideMinutesRemaining: nil,
                tempTargetId: nil, tempTargetActive: false, tempTargetName: nil,
                tempTargetTargetMgdL: nil, tempTargetDuration: nil, tempTargetMinutesRemaining: nil
            )
        let applied = determination?.mealWindowApplied

        // Shadow-mode compute for the auto-phantom-COB injector. Runs
        // every loop pass while a meal window is active, regardless of
        // whether the user has enabled the live injector. Stashed in
        // lastAutoPhantomShadow so the live evaluator (after sample
        // logging) can reuse the result without re-computing.
        let bgForShadow = determination?.bg.map { Double(truncating: $0 as NSNumber) }
        let isfForShadow = determination?.isf.map { Double(truncating: $0 as NSNumber) }
        let crForShadow = determination?.carbRatio.map { Double(truncating: $0 as NSNumber) }
        let iobForShadow = determination?.iob.map { Double(truncating: $0 as NSNumber) }
        let delta5mForShadow = determination?.minDelta.map { Double(truncating: $0 as NSNumber) }
        let shortAvgForShadow: Double? = nil // Not available on Determination today; field reserved
        let shadow: AutoPhantomComputation? = {
            guard mealWindowActive,
                  let windowId = s.mealWindowId,
                  let activatedAt = s.mealWindowActivationDate,
                  let bgAtActivation = s.mealClassifierActivationBG, bgAtActivation > 0
            else { return nil }
            return computeAutoPhantomShadow(
                windowId: windowId,
                activatedAt: activatedAt,
                bgAtActivation: bgAtActivation,
                bg: bgForShadow,
                isf: isfForShadow,
                cr: crForShadow,
                iob: iobForShadow,
                shortAvgDelta: shortAvgForShadow ?? delta5mForShadow,
                classification: s.mealCurrentClassification,
                settings: s
            )
        }()
        lastAutoPhantomShadow = shadow

        var sample = AlgorithmTelemetryLoopSample(
            timestamp: now,
            windowId: s.mealWindowId,
            minutesSinceWindowOpen: minutesSinceOpen,
            bg: determination?.bg.map { Double(truncating: $0 as NSNumber) },
            smoothedBG: sig?.smoothedBG,
            velocity: sig?.velocity,
            acceleration: sig?.acceleration,
            jerk: sig?.jerk,
            delta5m: determination?.minDelta.map { Double(truncating: $0 as NSNumber) },
            shortAvgDelta: nil,
            longAvgDelta: nil,
            mealDetection: sig?.mealDetectionConfidence.rawValue,
            iob: determination?.iob.map { Double(truncating: $0 as NSNumber) },
            cob: determination?.cob.map { Double(truncating: $0 as NSNumber) },
            bayesianCOB: nil,
            eventualBG: determination?.eventualBG.map { Double($0) },
            minPredBG: determination?.minPredBG.map { Double(truncating: $0 as NSNumber) },
            insulinReq: determination?.insulinReq.map { Double(truncating: $0 as NSNumber) },
            // Open loop: nothing is enacted, so nothing was delivered. The suggestion is kept apart below.
            smbDelivered: s.closedLoop ? determination?.units.map { Double(truncating: $0 as NSNumber) } : nil,
            tempBasalRate: determination?.rate.map { Double(truncating: $0 as NSNumber) },
            sensitivityRatio: determination?.sensitivityRatio.map { Double(truncating: $0 as NSNumber) },
            mealWindowActive: mealWindowActive,
            mealWindowMinutesRemaining: remainingMinutes,
            mealWindowCarbsConfirmed: s.mealWindowCarbsConfirmed,
            mealWindowEstimatedCarbs: Double(truncating: s.mealWindowEstimatedCarbs as NSDecimalNumber),
            floorActivated: floorActivated,
            floorPriorInsulinReq: floorPriorInsulinReq,
            floorMagnitude: floorMagnitude,
            floorVelocityFactor: floorVelocityFactor,
            effectiveSmbDeliveryRatio: applied?.smbDeliveryRatio.map { Double(truncating: $0 as NSNumber) },
            effectiveMaxSMBBasalMinutes: applied?.maxSMBBasalMinutes.map { Double(truncating: $0 as NSNumber) },
            effectiveMaxUAMSMBBasalMinutes: applied?.maxUAMSMBBasalMinutes.map { Double(truncating: $0 as NSNumber) },
            effectiveToughMealCapPercent: applied?.toughMealCapPercent.map { Double(truncating: $0 as NSNumber) },
            floorBehavior: applied?.floorBehavior,
            forcedUAM: applied?.forcedUAM,
            phantomCOBGrams: applied?.phantomCOBGrams.map { Double(truncating: $0 as NSNumber) },
            relaxedRisingGuard: applied?.relaxedRisingGuard,
            effectiveCOBDecayMultiplier: mealWindowActive
                ? Double(truncating: s.mealWindowCOBDecayMultiplier as NSDecimalNumber)
                : nil,
            mealWindowAppliedDecoded: mealWindowActive ? (applied != nil) : nil,
            mealWindowFloorDecoded: mealWindowActive ? (floor != nil) : nil,
            mealWindowAppliedRaw: mealWindowActive ? openAPS.lastRawMealWindowAppliedSnippet : nil,
            mealWindowFloorRaw: mealWindowActive ? openAPS.lastRawMealWindowFloorSnippet : nil,
            mealWindowAppliedRawDecodes: mealWindowActive ? Self.tryDecodeSnippet(
                openAPS.lastRawMealWindowAppliedSnippet,
                as: MealWindowAppliedData.self
            ).0 : nil,
            mealWindowFloorRawDecodes: mealWindowActive ? Self.tryDecodeSnippet(
                openAPS.lastRawMealWindowFloorSnippet,
                as: MealWindowFloorData.self
            ).0 : nil,
            mealWindowAppliedDecodeError: mealWindowActive ? Self.tryDecodeSnippet(
                openAPS.lastRawMealWindowAppliedSnippet,
                as: MealWindowAppliedData.self
            ).1 : nil,
            buildSchema: 15,
            autoPhantomShadowGramsThisLoop: mealWindowActive ? (shadow?.gramsThisLoop ?? 0) : nil,
            autoPhantomShadowCumulativeGrams: mealWindowActive ? (shadow?.cumulativeAfter ?? 0) : nil,
            autoPhantomGateStatus: mealWindowActive ? (shadow?.gateStatus ?? "noContext") : nil,
            classification: mealWindowActive ? s.mealCurrentClassification.rawValue : nil,
            classifierPhase1Confirmed: mealWindowActive ? (s.mealClassifierPhase1ConfirmedAt != nil) : nil,
            classifierPhase2Confirmed: mealWindowActive ? (s.mealClassifierPhase2ConfirmedAt != nil) : nil,
            classifierUpgradedAtMinutes: (s.mealClassifierUpgradedAt.flatMap { up in
                s.mealWindowActivationDate.map { up.timeIntervalSince($0) / 60 }
            }),
            target: determination?.current_target.map { Double(truncating: $0 as NSNumber) },
            // ↑ Trio's Determination uses `current_target` (snake_case from oref JS)
            isf: determination?.isf.map { Double(truncating: $0 as NSNumber) },
            carbRatio: determination?.carbRatio.map { Double(truncating: $0 as NSNumber) },
            maxIOB: Double(truncating: settingsManager.preferences.maxIOB as NSDecimalNumber),
            overrideActive: adj.overrideActive,
            overrideName: adj.overrideName,
            overridePercentage: adj.overridePercentage,
            overrideTargetMgdL: adj.overrideTargetMgdL,
            overrideMinutesRemaining: adj.overrideMinutesRemaining,
            tempTargetActive: adj.tempTargetActive,
            tempTargetName: adj.tempTargetName,
            tempTargetTargetMgdL: adj.tempTargetTargetMgdL,
            tempTargetMinutesRemaining: adj.tempTargetMinutesRemaining,
            reason: reason
        )
        sample.closedLoop = s.closedLoop
        // A flip of Closed Loop is written to the record within one loop (it used to wait for
        // the next time the app was opened, which dated a 2 am flip at 6:24 am).
        if lastClosedLoopSeen != s.closedLoop {
            lastClosedLoopSeen = s.closedLoop
            DispatchQueue.main.async { [weak self] in
                self?.algorithmTelemetryManager?.maintainDailySnapshot()
            }
        }
        if !s.closedLoop {
            sample.smbSuggested = determination?.units.map { Double(truncating: $0 as NSNumber) }
        }
        algorithmTelemetryManager?.logLoopSample(sample)
        PhoneIdentity.remindIfRunningPumpWithoutUploads(hasPump: pumpManager != nil, closedLoop: s.closedLoop)

        // Run the live meal classifier — may upgrade the window to Complex and
        // trigger window-extension + phantom-COB on the next pass.
        if mealWindowActive {
            mealClassifier.evaluate()
        }

        // Floor activation gets its own event so we can find them quickly without
        // scanning every loop row.
        if floorActivated {
            algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                kind: .insulinReqFloorActivated,
                timestamp: now,
                windowId: s.mealWindowId,
                payload: [
                    "bg": .from(sample.bg),
                    "delta5m": .from(sample.delta5m),
                    "velocity": .from(sample.velocity),
                    "iob": .from(sample.iob),
                    "floorPriorInsulinReq": .from(floorPriorInsulinReq),
                    "floorMagnitude": .from(floorMagnitude),
                    "floorVelocityFactor": .from(floorVelocityFactor),
                    "insulinReq": .from(sample.insulinReq),
                    "smbDelivered": .from(sample.smbDelivered),
                    "minutesSinceWindowOpen": .from(minutesSinceOpen)
                ]
            ))
        }

        // Surface any SMB the loop just enacted as a discrete event.
        if let smb = sample.smbDelivered, smb > 0 {
            algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                kind: .smbDelivered,
                timestamp: now,
                windowId: s.mealWindowId,
                payload: [
                    "units": .double(smb),
                    "bg": .from(sample.bg),
                    "iob": .from(sample.iob),
                    "insulinReq": .from(sample.insulinReq),
                    "minutesSinceWindowOpen": .from(minutesSinceOpen),
                    "floorActivated": .bool(floorActivated)
                ]
            ))
        }

        // v2 spec Feature 5 — live carbs estimator. When the in-flight BG
        // arc implies the entered carb count was severely too low, fire a
        // local notification so the user can add carbs mid-meal. Uses the
        // same back-calc as the post-hoc estimator (1g raises BG by ISF/CR);
        // gated heavily to avoid noise.
        if mealWindowActive && s.liveCarbsEstimatorEnabled {
            evaluateLiveCarbsEstimate(sample: sample, settings: s, at: now)
        }

        // v3 spec — behavior-based meal-window exit. Closes the window
        // when BG has actually returned toward baseline (peak passed +
        // dropping) OR the loop has been idle with BG in range for
        // 30+ min. Replaces rigid timer-based expiry with a state-based
        // exit; a hard safety cap (mealWindowBehaviorExitMaxMinutes,
        // default 10h) is still enforced via auditExpiredMealWindow.
        if mealWindowActive && s.mealWindowBehaviorBasedExitEnabled {
            evaluateMealWindowExit(sample: sample, settings: s, at: now)
        }

        // v3 spec — real-time phantom COB auto-injector. EXPERIMENTAL.
        // Reads the BG-vs-expected residual each loop and accumulates
        // implied missing carbs into mealWindowAutoPhantomCOBInjectedGrams.
        // oref reads that as a floor on mealCOB so it doses for the
        // inferred arrival. DEFAULT OFF; user has to type "ENABLE" in
        // the UI to flip it on. Multiple gates inside (rising-only,
        // classifier >= Medium, per-loop cap, per-window cap) — see
        // the function for full safety model.
        // Shadow result is precomputed in the loop-sample builder for
        // every meal-window pass (so toggle-off windows still log the
        // would-have data); here we just persist + emit the triggered
        // event when the master switch is on.
        if mealWindowActive && s.mealWindowAutoPhantomCOBEnabled {
            evaluateAutoPhantomCOB(sample: sample, settings: s, at: now, precomputed: lastAutoPhantomShadow)
        }
    }

    /// Shadow result from the most recent computeAutoPhantomShadow call,
    /// captured during loop-sample construction so the live injector
    /// (evaluateAutoPhantomCOB) can reuse the math without re-running
    /// the residual computation. Nil outside meal windows or when
    /// inputs were insufficient.
    private var lastAutoPhantomShadow: AutoPhantomComputation?

    /// Backing storage for live-estimator dedupe. Re-fires at most once per
    /// 30 min per window. (windowId, last fire time).
    private var lastLiveCarbsTrigger: (windowId: String, at: Date)?

    /// Counts consecutive loops the threshold has been met (3 in a row to fire).
    private var liveCarbsConsecutiveAboveThreshold: Int = 0

    private func evaluateLiveCarbsEstimate(
        sample: AlgorithmTelemetryLoopSample,
        settings s: TrioSettings,
        at now: Date
    ) {
        // Gating preconditions
        guard let windowId = s.mealWindowId,
              let activatedAt = s.mealWindowActivationDate,
              let bg = sample.bg
        else { return }
        let minutesSinceOpen = now.timeIntervalSince(activatedAt) / 60

        // Auto-retract a stale pending banner the moment trajectory turns.
        // The pendingLiveCarbsSuggestion sits in settings until the user
        // taps it — but if BG started dropping after it fired, the
        // suggestion is no longer valid and the banner is wrong / harmful.
        // Retract on either: trend has turned negative, or loop has
        // parked at the safety floor (eventualBG ≤ 55). Logged as
        // suppressed with reason "retracted" so we can see how often
        // this happens.
        if let pending = s.pendingLiveCarbsSuggestion,
           pending.windowId == windowId
        {
            let nowFalling = (sample.shortAvgDelta ?? 1) <= 0
            let nowParked = (sample.eventualBG ?? 999) <= 55
            if nowFalling || nowParked {
                var updated = s
                updated.pendingLiveCarbsSuggestion = nil
                settingsManager.settings = updated
                algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                    kind: .liveCarbsEstimateSuppressed,
                    timestamp: now,
                    windowId: windowId,
                    payload: [
                        "reason": .string("retracted"),
                        "nowFalling": .bool(nowFalling),
                        "nowParked": .bool(nowParked),
                        "shortAvgDelta": .double(sample.shortAvgDelta ?? 0),
                        "eventualBG": .double(sample.eventualBG ?? 0),
                        "minutesSinceOpen": .double(minutesSinceOpen),
                        "priorSuggestedExtra": .double(pending.suggestedExtra)
                    ]
                ))
                return
            }
        }

        guard minutesSinceOpen >= 30 else { return } // signal needs time to develop

        // Inputs — fall back to current OrefDetermination's ISF/CR if the
        // window-snapshot fields haven't been backfilled yet on this row.
        let bgAtActivation = s.mealClassifierActivationBG
        guard let bgStart = bgAtActivation, bgStart > 0 else { return }
        // Sum ALL non-FPU carb entries since window open. Crucially this
        // includes any extra entries the user added (via the suggestion
        // sheet OR by hand) — `s.mealWindowEstimatedCarbs` freezes at
        // activation, so using it would have the estimator keep saying
        // "the meal is bigger" against the original 65g long after the
        // user already accepted a +31g suggestion bumping logged total
        // to 96g. Reading the live sum makes acceptance visible to the
        // trigger and stops the repeat-prompting loop cold.
        let enteredCarbs = sumCarbsSinceWindowOpen(activatedAt: activatedAt)
        // Skip if user hasn't logged carbs yet — no baseline to compare to.
        guard enteredCarbs > 0 else { return }
        // Resolve ISF / CR from the most recent determination.
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        var isf: Double = 0
        var cr: Double = 0
        ctx.performAndWait {
            let req = OrefDetermination.fetchRequest()
            req.sortDescriptors = [NSSortDescriptor(key: "deliverAt", ascending: false)]
            req.fetchLimit = 1
            if let last = (try? ctx.fetch(req))?.first {
                isf = last.insulinSensitivity?.doubleValue ?? 0
                cr = last.carbRatio?.doubleValue ?? 0
            }
        }
        guard isf > 0, cr > 0 else { return }

        // Skip during overrides — the math gets distorted (smbIsOff,
        // percentage scaling). Surfaced separately via the override-during-
        // meal warning instead.
        var overrideActive = false
        ctx.performAndWait {
            let req = OverrideStored.fetchRequest()
            req.predicate = NSPredicate(format: "enabled == YES")
            req.fetchLimit = 1
            overrideActive = ((try? ctx.fetch(req))?.first) != nil
        }
        if overrideActive { return }

        // Back-calc what total carbs the BG response implies so far.
        // implied_so_far = (currentBG - bgAtActivation) × CR/ISF + insulinDelivered × CR
        let rise = max(0, bg - bgStart)
        // Insulin delta from window start — approximate via IOB delta. Not
        // perfect (some delivered insulin has cleared by now), but biases
        // toward UNDER-estimating carbs, which makes the trigger conservative.
        let iobDelta = max(0, (sample.iob ?? 0))
        let impliedSoFar = rise * cr / isf + iobDelta * cr
        let extra = impliedSoFar - enteredCarbs
        let threshold = max(20.0, enteredCarbs * 0.3)

        if extra >= threshold {
            liveCarbsConsecutiveAboveThreshold += 1
        } else {
            liveCarbsConsecutiveAboveThreshold = 0
            return
        }
        guard liveCarbsConsecutiveAboveThreshold >= 3 else { return }

        // Trend guard. The implied-extra math is direction-blind — it
        // looks at accumulated rise + IOB, which both stay elevated long
        // after BG has peaked and started falling. Without this check
        // the estimator fires "your meal looks bigger" while BG is
        // actively dropping, which is the exact opposite of what's
        // happening. Require shortAvgDelta > 0 (15-min trend up) to
        // confirm there are still carbs arriving worth covering. If the
        // user is genuinely going low, that's a hypo alarm — different
        // signal, different path.
        let trendUp = (sample.shortAvgDelta ?? 0) > 0 || (sample.delta5m ?? 0) > 2
        if !trendUp {
            algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                kind: .liveCarbsEstimateSuppressed,
                timestamp: now,
                windowId: windowId,
                payload: [
                    "reason": .string("trendNotRising"),
                    "shortAvgDelta": .double(sample.shortAvgDelta ?? 0),
                    "delta5m": .double(sample.delta5m ?? 0),
                    "extra": .double(extra),
                    "enteredCarbs": .double(enteredCarbs),
                    "bg": .double(bg),
                    "minutesSinceOpen": .double(minutesSinceOpen)
                ]
            ))
            return
        }

        // Loop-active guard. eventualBG = 39 is oref's minimum-floor
        // sentinel — it predicts BG would crash if dosing continued, so
        // it has shut off all insulin. Telling the user to add more
        // carbs in this state is nonsense: the loop has zero room to
        // dose the new carbs anyway, and they'd just stack on top of
        // already-too-much IOB. Treat anything within 15 mg/dL of the
        // floor as "loop is parked, don't fire."
        let loopParked = (sample.eventualBG ?? 999) <= 55
        if loopParked {
            algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                kind: .liveCarbsEstimateSuppressed,
                timestamp: now,
                windowId: windowId,
                payload: [
                    "reason": .string("loopParked"),
                    "eventualBG": .double(sample.eventualBG ?? 0),
                    "extra": .double(extra),
                    "enteredCarbs": .double(enteredCarbs),
                    "bg": .double(bg),
                    "minutesSinceOpen": .double(minutesSinceOpen)
                ]
            ))
            return
        }

        // Fat-protein guard. On FP-heavy meals (≥25g fat+protein logged
        // by the user so far) the first 60 min show a "BG higher than
        // expected" signal that is the carb absorption curve, NOT
        // missing carbs. Accepting the suggestion stacks phantom carbs
        // that drive over-aggressive SMBs and parks the user with too
        // much IOB when the FP-delayed half of the rise finally lands.
        // After 60 min the rise has matured and the signal can be
        // trusted again — guard releases on its own without resetting
        // the consecutive counter.
        if s.liveCarbsEstimatorFPGuardEnabled, minutesSinceOpen < 60 {
            let fpSum = sumFatProteinSinceWindowOpen(activatedAt: activatedAt)
            if fpSum >= 25 {
                algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                    kind: .liveCarbsEstimateSuppressed,
                    timestamp: now,
                    windowId: windowId,
                    payload: [
                        "reason": .string("fpGuard"),
                        "fpGramsLogged": .double(fpSum),
                        "fpGuardThresholdGrams": .double(25),
                        "fpGuardWindowMinutes": .double(60),
                        "minutesSinceOpen": .double(minutesSinceOpen),
                        "extra": .double(extra),
                        "enteredCarbs": .double(enteredCarbs),
                        "bg": .double(bg)
                    ]
                ))
                return
            }
        }

        // Re-fire cooldown
        if let last = lastLiveCarbsTrigger,
           last.windowId == windowId,
           now.timeIntervalSince(last.at) < 30 * 60
        {
            return
        }
        lastLiveCarbsTrigger = (windowId, now)
        liveCarbsConsecutiveAboveThreshold = 0 // reset after firing

        // ±15% uncertainty on the suggestion
        let low = extra * 0.85
        let high = extra * 1.15
        let suggestion = Int(extra.rounded())

        // Persist the suggestion as a pending banner / sheet input. Survives
        // app restart and is the SOLE actionable surface — the notification
        // is just an alert that something is there to act on.
        var settingsToWrite = settingsManager.settings
        settingsToWrite.pendingLiveCarbsSuggestion = PendingLiveCarbsSuggestion(
            windowId: windowId,
            triggeredAt: now,
            enteredCarbs: enteredCarbs,
            suggestedExtra: extra,
            rangeLow: low,
            rangeHigh: high,
            bgAtTrigger: bg,
            savedMealInstanceId: settingsToWrite.mealWindowSavedMealInstanceId,
            savedMealName: nil // populated by view layer from CoreData if needed
        )
        settingsManager.settings = settingsToWrite

        // Local push — opt-in. Master switch + sound switch both honored.
        // When notifications are off, the user still sees the in-app
        // banner on next foreground; we just don't wake them up at 2am.
        if settingsToWrite.liveCarbsEstimatorNotificationsEnabled {
            let content = UNMutableNotificationContent()
            content.title = "⚠ Meal looking bigger than logged"
            content.body = "BG suggests ~\(suggestion) g more than the \(Int(enteredCarbs)) g you entered (range \(Int(low.rounded()))–\(Int(high.rounded())) g). Open Trio to add or adjust."
            if settingsToWrite.liveCarbsEstimatorNotificationSound {
                content.sound = .default
            }
            let request = UNNotificationRequest(
                identifier: "liveCarbsEstimate-\(windowId)-\(Int(now.timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request) { _ in }
        }

        algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
            kind: .liveCarbsEstimateTriggered,
            timestamp: now,
            windowId: windowId,
            payload: [
                "enteredCarbs": .double(enteredCarbs),
                "impliedSoFar": .double(impliedSoFar),
                "extra": .double(extra),
                "suggestedAdd": .double(extra),
                "minutesSinceOpen": .double(minutesSinceOpen),
                "bg": .double(bg),
                "bgAtActivation": .double(bgStart),
                "isf": .double(isf),
                "cr": .double(cr)
            ]
        ))
    }

    /// Behavior-based exit. Closes the meal window when BG has actually
    /// finished doing what it was going to do — peak passed and falling,
    /// OR loop idle with BG in range. Replaces timer-based expiry; the
    /// safety cap (mealWindowBehaviorExitMaxMinutes) still applies via
    /// auditExpiredMealWindow.
    ///
    /// Gates designed to avoid premature close:
    /// - Minimum duration (mealWindowDurationMinutes, default 90 min)
    ///   before any exit fires — protects against single-sample noise
    ///   and gives short fast-carb meals time to develop a real signal.
    /// - Floor-park inhibitor — if loop has parked at the safety floor
    ///   (eventualBG ≤ 55), do NOT close. Window stays open so the user
    ///   keeps meal-mode aggression/floor logic in play during recovery.
    /// - Peak-confirmation requires drop ≥ 30 mg/dL AND ≥ 45 min since
    ///   the running max — handles fat-protein second-peak meals where
    ///   a brief dip then re-rise should reset, not close.
    private func evaluateMealWindowExit(
        sample: AlgorithmTelemetryLoopSample,
        settings s: TrioSettings,
        at now: Date
    ) {
        guard let windowId = s.mealWindowId,
              let activatedAt = s.mealWindowActivationDate,
              let bg = sample.bg
        else { return }
        let minutesSinceOpen = now.timeIntervalSince(activatedAt) / 60

        // Minimum duration floor.
        let minDuration = Double(truncating: s.mealWindowDurationMinutes as NSDecimalNumber)
        guard minutesSinceOpen >= minDuration else { return }

        // Never close while loop is parked at the safety floor — the
        // meal isn't "done", the user is mid-recovery and needs meal-mode
        // protections (e.g. floor logic) to stay active.
        let eventualBG = sample.eventualBG ?? 999
        if eventualBG <= 55 { return }

        // Compute peak BG + when it happened. Same context (viewContext)
        // is fine here — GlucoseStored is the read-only-ish series of
        // sensor readings and ordering is deterministic.
        guard let (peakBG, peakAt) = peakBGSinceWindowOpen(activatedAt: activatedAt)
        else { return }
        let dropFromPeak = peakBG - bg
        let minutesSincePeak = now.timeIntervalSince(peakAt) / 60

        // Rule 1: peak passed + dropping. Three signals must agree:
        //   - drop ≥ 30 mg/dL from peak
        //   - ≥ 45 min since peak (lets FP late-second-peak reset by
        //     bumping the running max instead of triggering false exit)
        //   - shortAvgDelta < 0 (15-min trend negative, confirms direction)
        let shortAvg = sample.shortAvgDelta ?? 0
        if dropFromPeak >= 30, minutesSincePeak >= 45, shortAvg < 0 {
            algorithmTelemetryManager?.closeMealWindowByExitRule(
                reason: "peakDropConfirmed",
                payload: [
                    "bg": .double(bg),
                    "peakBG": .double(peakBG),
                    "dropFromPeak": .double(dropFromPeak),
                    "minutesSincePeak": .double(minutesSincePeak),
                    "shortAvgDelta": .double(shortAvg),
                    "eventualBG": .double(eventualBG)
                ]
            )
            return
        }

        // Rule 2: loop has been idle + BG in target range. Catches
        // monotonic-finish meals that never produce a sharp peak (e.g.
        // small carb-only meal absorbed cleanly).
        let minutesSinceLastSMB = minutesSinceLastSMBInWindow(activatedAt: activatedAt)
        let loopIdle = minutesSinceLastSMB >= 30
        let inRange = bg >= 80 && bg <= 140
        if loopIdle, inRange {
            algorithmTelemetryManager?.closeMealWindowByExitRule(
                reason: "loopIdleAtBaseline",
                payload: [
                    "bg": .double(bg),
                    "peakBG": .double(peakBG),
                    "minutesSinceLastSMB": .double(minutesSinceLastSMB),
                    "shortAvgDelta": .double(shortAvg),
                    "eventualBG": .double(eventualBG)
                ]
            )
            return
        }
    }

    /// Returns the highest BG seen in GlucoseStored since the window
    /// opened, plus when that sample was recorded. Returns nil if no
    /// samples exist in the interval yet (very fresh window or sensor gap).
    private func peakBGSinceWindowOpen(activatedAt: Date) -> (bg: Double, at: Date)? {
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        var result: (Double, Date)?
        ctx.performAndWait {
            let req = GlucoseStored.fetchRequest()
            req.predicate = NSPredicate(format: "date >= %@", activatedAt as NSDate)
            req.sortDescriptors = [NSSortDescriptor(key: "glucose", ascending: false)]
            req.fetchLimit = 1
            if let top = (try? ctx.fetch(req))?.first, let date = top.date {
                result = (Double(top.glucose), date)
            }
        }
        return result
    }

    /// Minutes since the most recent SMB in the active meal window.
    /// Returns 999 if none have fired — i.e. "the loop has not been
    /// dosing aggressively for the meal."
    private func minutesSinceLastSMBInWindow(activatedAt: Date) -> Double {
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        var lastDate: Date?
        ctx.performAndWait {
            let req = PumpEventStored.fetchRequest()
            req.predicate = NSPredicate(
                format: "timestamp >= %@ AND bolus != nil AND bolus.isSMB == YES",
                activatedAt as NSDate
            )
            req.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
            req.fetchLimit = 1
            lastDate = (try? ctx.fetch(req))?.first?.timestamp
        }
        guard let lastDate else { return 999 }
        return Date().timeIntervalSince(lastDate) / 60
    }

    /// Per-window state for the auto-phantom-COB injector. Resets on
    /// window-id change. Held only in memory — lost across app
    /// restart, which is intentional: on relaunch we re-derive what
    /// the model already knows from CoreData + settings rather than
    /// trusting potentially-stale in-memory smoothing state.
    private var autoPhantomActiveWindowId: String?
    /// Shadow-mode cumulative: what the injector WOULD have totaled if
    /// it were enabled. Lives independently of the actual injected
    /// total (in settings) so we can collect "what would have happened"
    /// data while the master switch is OFF — letting the user evaluate
    /// the injector before flipping it on. Reset on window-id change.
    private var autoPhantomShadowCumulative: Double = 0
    private var autoPhantomShadowActiveWindowId: String?

    /// Pure compute pass for the auto-phantom-COB math. Runs every loop
    /// while a meal window is active, regardless of whether the user has
    /// the master switch enabled. Returns the per-loop shadow result so
    /// the loop sample can carry it for offline assessment.
    ///
    /// When the master switch IS enabled, the caller (evaluateAutoPhantomCOB)
    /// uses the same result to actually persist the injection + emit the
    /// triggered event.
    struct AutoPhantomComputation {
        let gramsThisLoop: Double      // what the math says to inject this loop
        let cumulativeAfter: Double    // shadow running total after this loop
        let gateStatus: String         // "wouldFire" / one of the suppression reasons
        let impliedSoFar: Double       // total carbs the residual math implies
        let unmodeled: Double          // implied - already_modeled
    }

    /// Primitive-typed compute so it can run BEFORE the loop sample is
    /// built (the sample itself carries the shadow fields). Caller
    /// stashes the result in `lastAutoPhantomShadow` for reuse by the
    /// live evaluator after the sample is logged.
    private func computeAutoPhantomShadow(
        windowId: String,
        activatedAt: Date,
        bgAtActivation: Double,
        bg: Double?,
        isf: Double?,
        cr: Double?,
        iob: Double?,
        shortAvgDelta: Double?,
        classification: MealClassification,
        settings s: TrioSettings
    ) -> AutoPhantomComputation? {
        guard let bg = bg, let isf = isf, isf > 0, let cr = cr, cr > 0 else { return nil }

        // Reset shadow cumulative when window flips.
        if autoPhantomShadowActiveWindowId != windowId {
            autoPhantomShadowActiveWindowId = windowId
            autoPhantomShadowCumulative = 0
        }

        let insulinSinceWindow = max(0, iob ?? 0)
        let rise = max(0, bg - bgAtActivation)
        let impliedSoFar = rise * cr / isf + insulinSinceWindow * cr
        let loggedCarbs = sumCarbsSinceWindowOpen(activatedAt: activatedAt)
        let alreadyModeled = loggedCarbs + autoPhantomShadowCumulative
        let unmodeled = impliedSoFar - alreadyModeled

        let perLoopCap = Double(truncating: s.mealWindowAutoPhantomCOBMaxGramsPerLoop as NSDecimalNumber)
        let perWindowCap = Double(truncating: s.mealWindowAutoPhantomCOBMaxGramsPerWindow as NSDecimalNumber)
        let damping = Double(truncating: s.mealWindowAutoPhantomCOBDampingFactor as NSDecimalNumber)

        var gate: String = "wouldFire"
        var grams: Double = 0

        if classification.rank < MealClassification.medium.rank {
            gate = "classifierBelowMedium"
        } else if (shortAvgDelta ?? 0) <= 0 {
            gate = "notRising"
        } else if unmodeled <= 0 {
            gate = "noResidual"
        } else if autoPhantomShadowCumulative >= perWindowCap {
            gate = "perWindowCap"
        } else {
            let damped = unmodeled * (1.0 - damping)
            let proposed = min(damped, perLoopCap)
            let cumulativeAfter = autoPhantomShadowCumulative + proposed
            grams = cumulativeAfter > perWindowCap
                ? max(0, perWindowCap - autoPhantomShadowCumulative)
                : proposed
            if grams < 0.1 {
                gate = "noResidual"
                grams = 0
            } else if grams < proposed {
                gate = "perWindowCap"
            } else if damped >= perLoopCap {
                gate = "perLoopCap"
            }
        }

        autoPhantomShadowCumulative += grams

        return AutoPhantomComputation(
            gramsThisLoop: grams,
            cumulativeAfter: autoPhantomShadowCumulative,
            gateStatus: gate,
            impliedSoFar: impliedSoFar,
            unmodeled: unmodeled
        )
    }

    /// Real-time phantom COB auto-injector. Each loop, compute the
    /// carbs that BG behavior IMPLIES have arrived (forward estimator
    /// math), subtract carbs already in the model (logged entries +
    /// previously-injected phantom), and inject the delta as new
    /// phantom COB. oref sees a higher mealCOB next loop and doses
    /// for the inferred arrival.
    ///
    /// Mental model: "tap quick-action, walk away" — the loop infers
    /// the meal in real time from BG + insulin response, no carb
    /// entry required from the user.
    ///
    /// Safety gates (all must hold to inject):
    /// - Master switch on (`mealWindowAutoPhantomCOBEnabled`)
    /// - Meal window active
    /// - Classifier ≥ Medium (BG behavior confirms a meal, not noise)
    /// - `shortAvgDelta > 0` (BG still rising — never inject for carbs
    ///   that aren't actively arriving; protects against post-peak
    ///   over-stacking and sensor-noise creep)
    /// - Per-loop new phantom > 0 and ≤ `mealWindowAutoPhantomCOBMaxGramsPerLoop`
    /// - Cumulative phantom < `mealWindowAutoPhantomCOBMaxGramsPerWindow`
    ///
    /// The "rising-only" gate is the central safety: once BG turns
    /// down, no more injection. Previously-injected phantom decays
    /// naturally via oref's own COB model.
    private func evaluateAutoPhantomCOB(
        sample: AlgorithmTelemetryLoopSample,
        settings s: TrioSettings,
        at now: Date,
        precomputed: AutoPhantomComputation?
    ) {
        // Reset settings-side cumulative on window flip so it doesn't
        // leak across windows when the toggle was off then on. The
        // shadow accumulator is reset inside computeAutoPhantomShadow.
        guard let windowId = s.mealWindowId,
              let activatedAt = s.mealWindowActivationDate
        else { return }
        if autoPhantomActiveWindowId != windowId {
            autoPhantomActiveWindowId = windowId
            var ss = s
            ss.mealWindowAutoPhantomCOBInjectedGrams = 0
            settingsManager.settings = ss
        }

        // Reuse the shadow math result. If the shadow couldn't compute
        // (missing context), nothing to do here.
        guard let result = precomputed else { return }
        guard result.gramsThisLoop > 0, result.gateStatus == "wouldFire" || result.gateStatus == "perLoopCap" || result.gateStatus == "perWindowCap" else {
            return
        }

        let priorInjected = Double(truncating: s.mealWindowAutoPhantomCOBInjectedGrams as NSDecimalNumber)
        let perWindowCap = Double(truncating: s.mealWindowAutoPhantomCOBMaxGramsPerWindow as NSDecimalNumber)
        // Mirror the cap math against the ACTUAL (settings-side)
        // cumulative — the shadow cumulative may differ if the toggle
        // was off for some loops mid-window. Use the settings-side
        // value as the source of truth for live injection.
        var inject = result.gramsThisLoop
        if priorInjected + inject > perWindowCap {
            inject = max(0, perWindowCap - priorInjected)
        }
        guard inject > 0.1 else { return }

        let newCumulative = priorInjected + inject
        var ss = s
        ss.mealWindowAutoPhantomCOBInjectedGrams = Decimal(newCumulative)
        settingsManager.settings = ss

        algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
            kind: .mealWindowAutoPhantomCOBInjected,
            timestamp: now,
            windowId: windowId,
            payload: [
                "injectedThisLoop": .double(inject),
                "newCumulative": .double(newCumulative),
                "unmodeledImplied": .double(result.unmodeled),
                "impliedSoFar": .double(result.impliedSoFar),
                "priorInjected": .double(priorInjected),
                "bg": .double(sample.bg ?? 0),
                "shortAvgDelta": .double(sample.shortAvgDelta ?? 0),
                "iob": .double(sample.iob ?? 0),
                "isf": .double(sample.isf ?? 0),
                "cr": .double(sample.carbRatio ?? 0),
                "classification": .string(s.mealCurrentClassification.rawValue),
                "minutesSinceOpen": .double(now.timeIntervalSince(activatedAt) / 60)
            ]
        ))
    }

    /// Sum of carbs (g) logged via non-FPU, non-rescue CarbEntryStored
    /// rows from window activation through now. Includes the initial
    /// meal entry AND any subsequent additions (estimator add, estimator
    /// edit, manual carb entries during the window). EXCLUDES:
    /// - FPU-derived chunks (isFPU == YES) — absorption-curve fictional
    ///   carbs, not user macros; counting them double-credits the meal
    /// - Rescue-tagged entries (isRescueCarbs == YES) — carbs the user
    ///   ate to treat a low; not meal fuel, must not pollute the
    ///   live-estimator's "carbs known" baseline or the shadow-COB
    ///   accumulator's "already modeled" subtraction
    private func sumCarbsSinceWindowOpen(activatedAt: Date) -> Double {
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        var total: Double = 0
        ctx.performAndWait {
            let req = CarbEntryStored.fetchRequest()
            req.predicate = NSPredicate(
                format: "date >= %@ AND isFPU == NO AND (isRescueCarbs == NO OR isRescueCarbs == nil)",
                activatedAt as NSDate
            )
            let rows = (try? ctx.fetch(req)) ?? []
            total = rows.reduce(0) { $0 + $1.carbs }
        }
        return total
    }

    /// Sum of fat + protein grams logged via non-FPU, non-rescue carb
    /// entries from window activation through now. FPU-derived rows
    /// (isFPU == YES) are auto-generated late-carb-equivalent chunks,
    /// NOT user macros — including them double-counts. Rescue entries
    /// are excluded for the same reason as in sumCarbsSinceWindowOpen.
    private func sumFatProteinSinceWindowOpen(activatedAt: Date) -> Double {
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        var total: Double = 0
        ctx.performAndWait {
            let req = CarbEntryStored.fetchRequest()
            req.predicate = NSPredicate(
                format: "date >= %@ AND isFPU == NO AND (isRescueCarbs == NO OR isRescueCarbs == nil)",
                activatedAt as NSDate
            )
            let rows = (try? ctx.fetch(req)) ?? []
            total = rows.reduce(0) { $0 + $1.fat + $1.protein }
        }
        return total
    }

    func simulateDetermineBasal(
        simulatedCarbsAmount: Decimal,
        simulatedBolusAmount: Decimal,
        simulatedCarbsDate: Date? = nil
    ) async -> Determination? {
        do {
            let temp = try await fetchCurrentTempBasal(date: Date.now)
            return try await openAPS.determineBasal(
                currentTemp: temp,
                shouldSmoothGlucose: settingsManager.settings.smoothGlucose,
                clock: Date(),
                simulatedCarbsAmount: simulatedCarbsAmount,
                simulatedBolusAmount: simulatedBolusAmount,
                simulatedCarbsDate: simulatedCarbsDate,
                simulation: true
            )
        } catch {
            debugPrint(
                "\(DebuggingIdentifiers.failed) \(#file) \(#function) Error occurred in simulateDetermineBasal: \(error)"
            )
            return nil
        }
    }

    func roundBolus(amount: Decimal) -> Decimal {
        guard let pump = pumpManager else { return amount }
        let rounded = Decimal(pump.roundToSupportedBolusVolume(units: Double(amount)))
        let maxBolus = Decimal(pump.roundToSupportedBolusVolume(units: Double(settingsManager.pumpSettings.maxBolus)))
        return min(rounded, maxBolus)
    }

    private var bolusReporter: DoseProgressReporter?

    func enactBolus(amount: Double, isSMB: Bool, callback: ((Bool, String) -> Void)?) async {
        if amount <= 0 {
            return
        }

        if let error = verifyStatus() {
            processError(error)
            // Capture broadcaster and queue before async context
            let broadcaster = self.broadcaster
            Task { @MainActor in
                broadcaster?.notify(BolusFailureObserver.self, on: .main) {
                    $0.bolusDidFail()
                }
            }
            callback?(false, String(localized: "Error! Failed to enact bolus.", comment: "Error message for enacting a bolus"))
            return
        }

        guard let pump = pumpManager else {
            callback?(false, String(localized: "Error! Failed to enact bolus.", comment: "Error message for enacting a bolus"))
            return
        }

        let roundedAmount = pump.roundToSupportedBolusVolume(units: amount)

        debug(.apsManager, "Enact bolus \(roundedAmount), manual \(!isSMB)")

        do {
            try await pump.enactBolus(units: roundedAmount, automatic: isSMB)
            debug(.apsManager, "Bolus succeeded")
            bolusProgress.send(0)
            callback?(true, String(localized: "Bolus enacted successfully.", comment: "Success message for enacting a bolus"))

            // Telemetry: capture every bolus the pump enacts via Trio. Manual user
            // boluses are the gold-standard signal for ISF/CR tuning; SMBs are already
            // surfaced separately by the loop hook but doubling here keeps the bolus
            // event stream comprehensive.
            let s = settingsManager.settings
            if s.telemetryEnabled {
                let kind: AlgorithmTelemetryEventKind = isSMB ? .smbDelivered : .userBolus
                algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                    kind: kind,
                    timestamp: Date(),
                    windowId: s.mealWindowId,
                    payload: [
                        "units": .double(roundedAmount),
                        "isSMB": .bool(isSMB),
                        "duringMealWindow": .bool(s.mealWindowActivationDate != nil)
                    ]
                ))
            }

            if !isSMB {
                do {
                    try await determineBasalSync()
                } catch {
                    warning(
                        .apsManager,
                        "determineBasalSync after manual bolus failed: \(error.localizedDescription)"
                    )
                }
            }
        } catch {
            warning(.apsManager, "Bolus failed with error: \(error)")
            processError(APSError.pumpError(error))
            if !isSMB {
                // Use MainActor to handle broadcaster notification
                let broadcaster = self.broadcaster
                Task { @MainActor in
                    broadcaster?.notify(BolusFailureObserver.self, on: .main) {
                        $0.bolusDidFail()
                    }
                }
            }
            callback?(
                false,
                String(localized: "Error! Bolus failed with error: \(error.localizedDescription)")
            )
        }
    }

    func cancelBolus(_ callback: ((Bool, String) -> Void)?) async {
        guard let pump = pumpManager, pump.status.pumpStatus.bolusing else { return }
        debug(.apsManager, "Cancel bolus")
        do {
            _ = try await pump.cancelBolus()
            debug(.apsManager, "Bolus cancelled")
            callback?(true, String(localized: "Bolus cancelled successfully.", comment: "Success message for canceling a bolus"))
        } catch {
            debug(.apsManager, "Bolus cancellation failed with error: \(error)")
            processError(APSError.pumpError(error))
            callback?(
                false,
                String(
                    localized: "Error! Bolus cancellation failed with error: \(error.localizedDescription)",
                    comment: "Error message for canceling a bolus"
                )
            )
        }
        bolusReporter?.removeObserver(self)
        bolusReporter = nil
        bolusProgress.send(nil)
    }

    func enactTempBasal(rate: Double, duration: TimeInterval) async {
        if let error = verifyStatus() {
            processError(error)
            return
        }

        guard let pump = pumpManager else { return }

        // unable to do temp basal during manual temp basal 😁
        if isManualTempBasal {
            processError(APSError.manualBasalTemp(message: "Loop not possible during the manual basal temp"))
            return
        }

        debug(.apsManager, "Enact temp basal \(rate) - \(duration)")

        let roundedAmout = pump.roundToSupportedBasalRate(unitsPerHour: rate)

        do {
            try await pump.enactTempBasal(unitsPerHour: roundedAmout, for: duration)
            debug(.apsManager, "Temp Basal succeeded")
        } catch {
            debug(.apsManager, "Temp Basal failed with error: \(error)")
            processError(APSError.pumpError(error))
        }
    }

    private func fetchCurrentTempBasal(date: Date) async throws -> TempBasal {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: privateContext,
            predicate: NSPredicate.recentPumpHistory,
            key: "timestamp",
            ascending: false,
            fetchLimit: 1
        )

        let fetchedTempBasal = await privateContext.perform {
            guard let fetchedResults = results as? [PumpEventStored],
                  let tempBasalEvent = fetchedResults.first,
                  let tempBasal = tempBasalEvent.tempBasal,
                  let eventTimestamp = tempBasalEvent.timestamp
            else {
                return TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: date)
            }

            let delta = Int((date.timeIntervalSince1970 - eventTimestamp.timeIntervalSince1970) / 60)
            let duration = max(0, Int(tempBasal.duration) - delta)
            let rate = tempBasal.rate as? Decimal ?? 0
            return TempBasal(duration: duration, rate: rate, temp: .absolute, timestamp: date)
        }

        guard let state = pumpManager?.status.basalDeliveryState else { return fetchedTempBasal }

        switch state {
        case .active:
            return TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: date)
        case let .tempBasal(dose):
            let rate = Decimal(dose.unitsPerHour)
            let durationMin = max(0, Int((dose.endDate.timeIntervalSince1970 - date.timeIntervalSince1970) / 60))
            return TempBasal(duration: durationMin, rate: rate, temp: .absolute, timestamp: date)
        default:
            return fetchedTempBasal
        }
    }

    private func enactDetermination() async throws {
        guard let determinationID = try await determinationStorage
            .fetchLastDeterminationObjectID(predicate: NSPredicate.predicateFor30MinAgoForDetermination).first
        else {
            throw APSError.apsError(message: "Determination not found")
        }

        guard let pump = pumpManager else {
            throw APSError.apsError(message: "Pump not set")
        }

        // Check if pump is suspended and abort if it is
        if pump.status.pumpStatus.suspended {
            info(.apsManager, "Skipping enactDetermination because pump is suspended")
            return // return without throwing an error
        }

        // Unable to do temp basal during manual temp basal 😁
        if isManualTempBasal {
            throw APSError.manualBasalTemp(message: "Loop not possible during the manual basal temp")
        }

        let (rateDecimal, durationInSeconds, smbToDeliver) = try await setValues(determinationID: determinationID)

        if let rate = rateDecimal, let duration = durationInSeconds {
            try await performBasal(pump: pump, rate: rate, duration: duration)
        }

        // only perform a bolus if smbToDeliver is > 0
        if let smb = smbToDeliver, smb.compare(NSDecimalNumber(value: 0)) == .orderedDescending {
            try await performBolus(pump: pump, smbToDeliver: smb)
        }
    }

    private func setValues(determinationID: NSManagedObjectID) async throws
        -> (NSDecimalNumber?, TimeInterval?, NSDecimalNumber?)
    {
        return try await privateContext.perform {
            do {
                let determination = try self.privateContext.existingObject(with: determinationID) as? OrefDetermination

                let rate = determination?.rate
                let duration = determination?.duration.flatMap { TimeInterval(truncating: $0) * 60 }
                let smbToDeliver = determination?.smbToDeliver ?? 0

                return (rate, duration, smbToDeliver)
            } catch {
                throw error
            }
        }
    }

    private func performBasal(pump: PumpManager, rate: NSDecimalNumber, duration: TimeInterval) async throws {
        try await pump.enactTempBasal(unitsPerHour: Double(truncating: rate), for: duration)
    }

    private func performBolus(pump: PumpManager, smbToDeliver: NSDecimalNumber) async throws {
        try await pump.enactBolus(units: Double(truncating: smbToDeliver), automatic: true)
        bolusProgress.send(0)
    }

    private func reportEnacted(wasEnacted: Bool) async {
        do {
            guard let determinationID = try await determinationStorage
                .fetchLastDeterminationObjectID(predicate: NSPredicate.predicateFor30MinAgoForDetermination).first
            else {
                debug(.apsManager, "No determination found to report enacted status")
                return
            }

            try await privateContext.perform {
                guard let determinationUpdated = try self.privateContext
                    .existingObject(with: determinationID) as? OrefDetermination
                else {
                    debug(.apsManager, "Could not find determination object in context")
                    return
                }

                determinationUpdated.timestamp = Date()
                determinationUpdated.enacted = wasEnacted
                determinationUpdated.isUploadedToNS = false

                guard self.privateContext.hasChanges else { return }
                try self.privateContext.save()
                debug(.apsManager, "Determination enacted. Enacted: \(wasEnacted)")
            }
        } catch {
            debug(
                .apsManager,
                "\(DebuggingIdentifiers.failed) Error reporting enacted status: \(error)"
            )
        }
    }

    private func roundDecimal(_ decimal: Decimal, _ digits: Double) -> Decimal {
        let rounded = round(Double(decimal) * pow(10, digits)) / pow(10, digits)
        return Decimal(rounded)
    }

    private func roundDouble(_ double: Double, _ digits: Double) -> Double {
        let rounded = round(Double(double) * pow(10, digits)) / pow(10, digits)
        return rounded
    }

    private func medianCalculationDouble(array: [Double]) -> Double {
        guard !array.isEmpty else {
            return 0
        }
        let sorted = array.sorted()
        let length = array.count

        if length % 2 == 0 {
            return (sorted[length / 2 - 1] + sorted[length / 2]) / 2
        }
        return sorted[length / 2]
    }

    private func medianCalculation(array: [Int]) -> Double {
        guard !array.isEmpty else {
            return 0
        }
        let sorted = array.sorted()
        let length = array.count

        if length % 2 == 0 {
            return Double((sorted[length / 2 - 1] + sorted[length / 2]) / 2)
        }
        return Double(sorted[length / 2])
    }

    private func tir(_ glucose: [GlucoseStored]) -> (TIR: Double, hypos: Double, hypers: Double, normal_: Double) {
        privateContext.perform {
            let justGlucoseArray = glucose.compactMap({ each in Int(each.glucose as Int16) })
            let totalReadings = justGlucoseArray.count
            let highLimit = settingsManager.settings.high
            let lowLimit = settingsManager.settings.low
            let hyperArray = glucose.filter({ $0.glucose >= Int(highLimit) })
            let hyperReadings = hyperArray.compactMap({ each in each.glucose as Int16 }).count
            let hyperPercentage = Double(hyperReadings) / Double(totalReadings) * 100
            let hypoArray = glucose.filter({ $0.glucose <= Int(lowLimit) })
            let hypoReadings = hypoArray.compactMap({ each in each.glucose as Int16 }).count
            let hypoPercentage = Double(hypoReadings) / Double(totalReadings) * 100
            // Euglyccemic range
            let normalArray = glucose.filter({ $0.glucose >= 70 && $0.glucose <= 140 })
            let normalReadings = normalArray.compactMap({ each in each.glucose as Int16 }).count
            let normalPercentage = Double(normalReadings) / Double(totalReadings) * 100
            // TIR
            let tir = 100 - (hypoPercentage + hyperPercentage)
            return (
                roundDouble(tir, 1),
                roundDouble(hypoPercentage, 1),
                roundDouble(hyperPercentage, 1),
                roundDouble(normalPercentage, 1)
            )
        }
    }

    private func glucoseStats(_ fetchedGlucose: [GlucoseStored])
        -> (ifcc: Double, ngsp: Double, average: Double, median: Double, sd: Double, cv: Double, readings: Double)
    {
        let glucose = fetchedGlucose
        // First date
        let last = glucose.last?.date ?? Date()
        // Last date (recent)
        let first = glucose.first?.date ?? Date()
        // Total time in days
        let numberOfDays = (first - last).timeInterval / 8.64E4
        let denominator = numberOfDays < 1 ? 1 : numberOfDays
        let justGlucoseArray = glucose.compactMap({ each in Int(each.glucose as Int16) })
        let sumReadings = justGlucoseArray.reduce(0, +)
        let countReadings = justGlucoseArray.count
        let glucoseAverage = Double(sumReadings) / Double(countReadings)
        let medianGlucose = medianCalculation(array: justGlucoseArray)
        var NGSPa1CStatisticValue = 0.0
        var IFCCa1CStatisticValue = 0.0

        NGSPa1CStatisticValue = (glucoseAverage + 46.7) / 28.7 // NGSP (%)
        IFCCa1CStatisticValue = 10.929 *
            (NGSPa1CStatisticValue - 2.152) // IFCC (mmol/mol)  A1C(mmol/mol) = 10.929 * (A1C(%) - 2.15)
        var sumOfSquares = 0.0

        for array in justGlucoseArray {
            sumOfSquares += pow(Double(array) - Double(glucoseAverage), 2)
        }
        var sd = 0.0
        var cv = 0.0
        // Avoid division by zero
        if glucoseAverage > 0 {
            sd = sqrt(sumOfSquares / Double(countReadings))
            cv = sd / Double(glucoseAverage) * 100
        }
        let conversionFactor = 0.0555
        let units = settingsManager.settings.units

        var output: (ifcc: Double, ngsp: Double, average: Double, median: Double, sd: Double, cv: Double, readings: Double)
        output = (
            ifcc: IFCCa1CStatisticValue,
            ngsp: NGSPa1CStatisticValue,
            average: glucoseAverage * (units == .mmolL ? conversionFactor : 1),
            median: medianGlucose * (units == .mmolL ? conversionFactor : 1),
            sd: sd * (units == .mmolL ? conversionFactor : 1), cv: cv,
            readings: Double(countReadings) / denominator
        )
        return output
    }

    private func loops(_ fetchedLoops: [LoopStatRecord]) -> Loops {
        let loops = fetchedLoops
        // First date
        let previous = loops.last?.end ?? Date()
        // Last date (recent)
        let current = loops.first?.start ?? Date()
        // Total time in days
        let totalTime = (current - previous).timeInterval / 8.64E4
        //
        let durationArray = loops.compactMap({ each in each.duration })
        let durationArrayCount = durationArray.count
        let durationAverage = durationArray.reduce(0, +) / Double(durationArrayCount) * 60
        let medianDuration = medianCalculationDouble(array: durationArray) * 60
        let max_duration = (durationArray.max() ?? 0) * 60
        let min_duration = (durationArray.min() ?? 0) * 60
        let successsNR = loops.compactMap({ each in each.loopStatus }).filter({ each in each!.contains("Success") }).count
        let errorNR = durationArrayCount - successsNR
        let total = Double(successsNR + errorNR) == 0 ? 1 : Double(successsNR + errorNR)
        let successRate: Double? = (Double(successsNR) / total) * 100
        let loopNr = totalTime <= 1 ? total : round(total / (totalTime != 0 ? totalTime : 1))
        let intervalArray = loops.compactMap({ each in each.interval as Double })
        let count = intervalArray.count != 0 ? intervalArray.count : 1
        let median_interval = medianCalculationDouble(array: intervalArray)
        let intervalAverage = intervalArray.reduce(0, +) / Double(count)
        let maximumInterval = intervalArray.max()
        let minimumInterval = intervalArray.min()
        //
        let output = Loops(
            loops: Int(loopNr),
            errors: errorNR,
            success_rate: roundDecimal(Decimal(successRate ?? 0), 1),
            avg_interval: roundDecimal(Decimal(intervalAverage), 1),
            median_interval: roundDecimal(Decimal(median_interval), 1),
            min_interval: roundDecimal(Decimal(minimumInterval ?? 0), 1),
            max_interval: roundDecimal(Decimal(maximumInterval ?? 0), 1),
            avg_duration: roundDecimal(Decimal(durationAverage), 1),
            median_duration: roundDecimal(Decimal(medianDuration), 1),
            min_duration: roundDecimal(Decimal(min_duration), 1),
            max_duration: roundDecimal(Decimal(max_duration), 1)
        )
        return output
    }

    // fetch glucose for time interval
    func fetchGlucose(predicate: NSPredicate, fetchLimit: Int? = nil, batchSize: Int? = nil) async throws -> [GlucoseStored] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: privateContext,
            predicate: predicate,
            key: "date",
            ascending: false,
            fetchLimit: fetchLimit,
            batchSize: batchSize
        )

        return try await privateContext.perform {
            guard let glucoseResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return glucoseResults
        }
    }

    private func lastLoopForStats() async -> Date? {
        let requestStats = StatsData.fetchRequest() as NSFetchRequest<StatsData>
        let sortStats = NSSortDescriptor(key: "lastrun", ascending: false)
        requestStats.sortDescriptors = [sortStats]
        requestStats.fetchLimit = 1

        return await privateContext.perform {
            do {
                return try self.privateContext.fetch(requestStats).first?.lastrun
            } catch {
                print(error.localizedDescription)
                return .distantPast
            }
        }
    }

    private func loopStats(oneDayGlucose: Double) async -> LoopCycles {
        let requestLSR = LoopStatRecord.fetchRequest() as NSFetchRequest<LoopStatRecord>
        requestLSR.predicate = NSPredicate(
            format: "interval > 0 AND start > %@",
            Date().addingTimeInterval(-24.hours.timeInterval) as NSDate
        )
        let sortLSR = NSSortDescriptor(key: "start", ascending: false)
        requestLSR.sortDescriptors = [sortLSR]

        return await privateContext.perform {
            do {
                let lsr = try self.privateContext.fetch(requestLSR)

                // Compute LoopStats for 24 hours
                let oneDayLoops = self.loops(lsr)

                return LoopCycles(
                    loops: oneDayLoops.loops,
                    errors: oneDayLoops.errors,
                    readings: Int(oneDayGlucose),
                    success_rate: oneDayLoops.success_rate,
                    avg_interval: oneDayLoops.avg_interval,
                    median_interval: oneDayLoops.median_interval,
                    min_interval: oneDayLoops.min_interval,
                    max_interval: oneDayLoops.max_interval,
                    avg_duration: oneDayLoops.avg_duration,
                    median_duration: oneDayLoops.median_duration,
                    min_duration: oneDayLoops.max_duration,
                    max_duration: oneDayLoops.max_duration
                )
            } catch {
                debugPrint(
                    "\(DebuggingIdentifiers.failed) \(#file) \(#function) Failed to get Loop statistics for Statistics Upload"
                )
                return LoopCycles(
                    loops: 0,
                    errors: 0,
                    readings: 0,
                    success_rate: 0,
                    avg_interval: 0,
                    median_interval: 0,
                    min_interval: 0,
                    max_interval: 0,
                    avg_duration: 0,
                    median_duration: 0,
                    min_duration: 0,
                    max_duration: 0
                )
            }
        }
    }

    private func glucoseForStats() async -> (
        oneDayGlucose: (ifcc: Double, ngsp: Double, average: Double, median: Double, sd: Double, cv: Double, readings: Double),
        eA1cDisplayUnit: EstimatedA1cDisplayUnit,
        numberofDays: Double,
        TimeInRange: TIRs,
        avg: Averages,
        hbs: Durations,
        variance: Variance
    )? {
        do {
            // Get the Glucose Values
            let glucose24h = try await fetchGlucose(predicate: NSPredicate.predicateForOneDayAgo, fetchLimit: 288, batchSize: 50)
            let glucoseOneWeek = try await fetchGlucose(
                predicate: NSPredicate.predicateForOneWeek,
                fetchLimit: 288 * 7,
                batchSize: 250
            )
            let glucoseOneMonth = try await fetchGlucose(
                predicate: NSPredicate.predicateForOneMonth,
                fetchLimit: 288 * 7 * 30,
                batchSize: 500
            )
            let glucoseThreeMonths = try await fetchGlucose(
                predicate: NSPredicate.predicateForThreeMonths,
                fetchLimit: 288 * 7 * 30 * 3,
                batchSize: 1000
            )

            return await privateContext.perform {
                let units = self.settingsManager.settings.units

                // First date
                let previous = glucoseThreeMonths.last?.date ?? Date()
                // Last date (recent)
                let current = glucoseThreeMonths.first?.date ?? Date()
                // Total time in days
                let numberOfDays = (current - previous).timeInterval / 8.64E4

                // Get glucose computations for every case
                let oneDayGlucose = self.glucoseStats(glucose24h)
                let sevenDaysGlucose = self.glucoseStats(glucoseOneWeek)
                let thirtyDaysGlucose = self.glucoseStats(glucoseOneMonth)
                let totalDaysGlucose = self.glucoseStats(glucoseThreeMonths)

                let median = Durations(
                    day: self.roundDecimal(Decimal(oneDayGlucose.median), 1),
                    week: self.roundDecimal(Decimal(sevenDaysGlucose.median), 1),
                    month: self.roundDecimal(Decimal(thirtyDaysGlucose.median), 1),
                    total: self.roundDecimal(Decimal(totalDaysGlucose.median), 1)
                )

                let eA1cDisplayUnit = self.settingsManager.settings.eA1cDisplayUnit

                let hbs = Durations(
                    day: eA1cDisplayUnit == .mmolMol ?
                        self.roundDecimal(Decimal(oneDayGlucose.ifcc), 1) :
                        self.roundDecimal(Decimal(oneDayGlucose.ngsp), 1),
                    week: eA1cDisplayUnit == .mmolMol ?
                        self.roundDecimal(Decimal(sevenDaysGlucose.ifcc), 1) :
                        self.roundDecimal(Decimal(sevenDaysGlucose.ngsp), 1),
                    month: eA1cDisplayUnit == .mmolMol ?
                        self.roundDecimal(Decimal(thirtyDaysGlucose.ifcc), 1) :
                        self.roundDecimal(Decimal(thirtyDaysGlucose.ngsp), 1),
                    total: eA1cDisplayUnit == .mmolMol ?
                        self.roundDecimal(Decimal(totalDaysGlucose.ifcc), 1) :
                        self.roundDecimal(Decimal(totalDaysGlucose.ngsp), 1)
                )

                var oneDay_: (TIR: Double, hypos: Double, hypers: Double, normal_: Double) = (0.0, 0.0, 0.0, 0.0)
                var sevenDays_: (TIR: Double, hypos: Double, hypers: Double, normal_: Double) = (0.0, 0.0, 0.0, 0.0)
                var thirtyDays_: (TIR: Double, hypos: Double, hypers: Double, normal_: Double) = (0.0, 0.0, 0.0, 0.0)
                var totalDays_: (TIR: Double, hypos: Double, hypers: Double, normal_: Double) = (0.0, 0.0, 0.0, 0.0)
                // Get TIR computations for every case
                oneDay_ = self.tir(glucose24h)
                sevenDays_ = self.tir(glucoseOneWeek)
                thirtyDays_ = self.tir(glucoseOneMonth)
                totalDays_ = self.tir(glucoseThreeMonths)

                let tir = Durations(
                    day: self.roundDecimal(Decimal(oneDay_.TIR), 1),
                    week: self.roundDecimal(Decimal(sevenDays_.TIR), 1),
                    month: self.roundDecimal(Decimal(thirtyDays_.TIR), 1),
                    total: self.roundDecimal(Decimal(totalDays_.TIR), 1)
                )
                let hypo = Durations(
                    day: Decimal(oneDay_.hypos),
                    week: Decimal(sevenDays_.hypos),
                    month: Decimal(thirtyDays_.hypos),
                    total: Decimal(totalDays_.hypos)
                )
                let hyper = Durations(
                    day: Decimal(oneDay_.hypers),
                    week: Decimal(sevenDays_.hypers),
                    month: Decimal(thirtyDays_.hypers),
                    total: Decimal(totalDays_.hypers)
                )
                let normal = Durations(
                    day: Decimal(oneDay_.normal_),
                    week: Decimal(sevenDays_.normal_),
                    month: Decimal(thirtyDays_.normal_),
                    total: Decimal(totalDays_.normal_)
                )
                let range = Threshold(
                    low: units == .mmolL ? self.roundDecimal(self.settingsManager.settings.low.asMmolL, 1) :
                        self.roundDecimal(self.settingsManager.settings.low, 0),
                    high: units == .mmolL ? self.roundDecimal(self.settingsManager.settings.high.asMmolL, 1) :
                        self.roundDecimal(self.settingsManager.settings.high, 0)
                )
                let TimeInRange = TIRs(
                    TIR: tir,
                    Hypos: hypo,
                    Hypers: hyper,
                    Threshold: range,
                    Euglycemic: normal
                )
                let avgs = Durations(
                    day: self.roundDecimal(Decimal(oneDayGlucose.average), 1),
                    week: self.roundDecimal(Decimal(sevenDaysGlucose.average), 1),
                    month: self.roundDecimal(Decimal(thirtyDaysGlucose.average), 1),
                    total: self.roundDecimal(Decimal(totalDaysGlucose.average), 1)
                )
                let avg = Averages(Average: avgs, Median: median)
                // Standard Deviations
                let standardDeviations = Durations(
                    day: self.roundDecimal(Decimal(oneDayGlucose.sd), 1),
                    week: self.roundDecimal(Decimal(sevenDaysGlucose.sd), 1),
                    month: self.roundDecimal(Decimal(thirtyDaysGlucose.sd), 1),
                    total: self.roundDecimal(Decimal(totalDaysGlucose.sd), 1)
                )
                // CV = standard deviation / sample mean x 100
                let cvs = Durations(
                    day: self.roundDecimal(Decimal(oneDayGlucose.cv), 1),
                    week: self.roundDecimal(Decimal(sevenDaysGlucose.cv), 1),
                    month: self.roundDecimal(Decimal(thirtyDaysGlucose.cv), 1),
                    total: self.roundDecimal(Decimal(totalDaysGlucose.cv), 1)
                )
                let variance = Variance(SD: standardDeviations, CV: cvs)

                return (oneDayGlucose, eA1cDisplayUnit, numberOfDays, TimeInRange, avg, hbs, variance)
            }
        } catch {
            debug(
                .apsManager,
                "\(DebuggingIdentifiers.failed) Error fetching glucose for stats: \(error)"
            )
            return nil
        }
    }

    private func loopStats(loopStatRecord: LoopStats) {
        privateContext.perform {
            let nLS = LoopStatRecord(context: self.privateContext)
            nLS.start = loopStatRecord.start
            nLS.end = loopStatRecord.end ?? Date()
            nLS.loopStatus = loopStatRecord.loopStatus
            nLS.duration = loopStatRecord.duration ?? 0.0
            nLS.interval = loopStatRecord.interval ?? 0.0

            do {
                guard self.privateContext.hasChanges else { return }
                try self.privateContext.save()
            } catch {
                print(error.localizedDescription)
            }
        }
    }

    private func processError(_ error: Error) {
        warning(.apsManager, "\(error)")
        lastError.send(error)
    }

    private func createBolusReporter() {
        bolusReporter = pumpManager?.createBolusProgressReporter(reportingOn: processQueue)
        bolusReporter?.addObserver(self)
    }

    private func clearBolusReporter() {
        bolusReporter?.removeObserver(self)
        bolusReporter = nil
        processQueue.asyncAfter(deadline: .now() + 0.5) {
            self.bolusProgress.send(nil)
        }
    }
}

private extension PumpManager {
    func enactTempBasal(unitsPerHour: Double, for duration: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.enactTempBasal(unitsPerHour: unitsPerHour, for: duration) { error in
                if let error = error {
                    debug(.apsManager, "Temp basal failed: \(unitsPerHour) for: \(duration)")
                    continuation.resume(throwing: error)
                } else {
                    debug(.apsManager, "Temp basal succeeded: \(unitsPerHour) for: \(duration)")
                    continuation.resume(returning: ())
                }
            }
        }
    }

    func enactBolus(units: Double, automatic: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let automaticValue = automatic ? BolusActivationType.automatic : BolusActivationType.manualRecommendationAccepted

            self.enactBolus(units: units, activationType: automaticValue) { error in
                if let error = error {
                    debug(.apsManager, "Bolus failed: \(units)")
                    continuation.resume(throwing: error)
                } else {
                    debug(.apsManager, "Bolus succeeded: \(units)")
                    continuation.resume(returning: ())
                }
            }
        }
    }

    func cancelBolus() async throws -> DoseEntry? {
        try await withCheckedThrowingContinuation { continuation in
            self.cancelBolus { result in
                switch result {
                case let .success(dose):
                    debug(.apsManager, "Cancel Bolus succeeded")
                    continuation.resume(returning: dose)
                case let .failure(error):
                    debug(.apsManager, "Cancel Bolus failed")
                    continuation.resume(throwing: APSError.pumpError(error))
                }
            }
        }
    }

    func suspendDelivery() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.suspendDelivery { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func resumeDelivery() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.resumeDelivery { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

extension BaseAPSManager: PumpManagerStatusObserver {
    func pumpManager(_: PumpManager, didUpdate status: PumpManagerStatus, oldStatus _: PumpManagerStatus) {
        let percent = Int((status.pumpBatteryChargeRemaining ?? 1) * 100)

        privateContext.perform {
            /// only update the last item with the current battery infos instead of saving a new one each time
            let fetchRequest: NSFetchRequest<OpenAPS_Battery> = OpenAPS_Battery.fetchRequest()
            fetchRequest.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            fetchRequest.predicate = NSPredicate.predicateFor30MinAgo
            fetchRequest.fetchLimit = 1

            do {
                let results = try self.privateContext.fetch(fetchRequest)
                let batteryToStore: OpenAPS_Battery

                if let existingBattery = results.first {
                    batteryToStore = existingBattery
                } else {
                    batteryToStore = OpenAPS_Battery(context: self.privateContext)
                    batteryToStore.id = UUID()
                }

                batteryToStore.date = Date()
                batteryToStore.percent = Double(percent)
                batteryToStore.voltage = nil
                batteryToStore.status = percent > 10 ? "normal" : "low"
                batteryToStore.display = status.pumpBatteryChargeRemaining != nil

                guard self.privateContext.hasChanges else { return }
                try self.privateContext.save()
            } catch {
                debug(.apsManager, "Failed to fetch or save battery: \(error)")
            }
        }
        // TODO: - remove this after ensuring that NS still gets the same infos from Core Data
        storage.save(status.pumpStatus, as: OpenAPS.Monitor.status)
    }
}

extension BaseAPSManager: DoseProgressObserver {
    func doseProgressReporterDidUpdate(_ doseProgressReporter: DoseProgressReporter) {
        bolusProgress.send(Decimal(doseProgressReporter.progress.percentComplete))
        if doseProgressReporter.progress.isComplete {
            clearBolusReporter()
        }
    }
}

extension PumpManagerStatus {
    var pumpStatus: PumpStatus {
        let bolusing = bolusState != .noBolus
        let suspended = basalDeliveryState?.isSuspended ?? true
        let type = suspended ? StatusType.suspended : (bolusing ? .bolusing : .normal)
        return PumpStatus(status: type, bolusing: bolusing, suspended: suspended, timestamp: Date())
    }
}
