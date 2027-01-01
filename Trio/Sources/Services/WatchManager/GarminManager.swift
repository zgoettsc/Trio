import Combine
import ConnectIQ
import CoreData
import Foundation
import Swinject

// MARK: - GarminManager Protocol

/// Manages Garmin devices, allowing the app to select devices, update a known device list,
/// and send watch-state data to connected Garmin watch apps.
protocol GarminManager {
    /// Prompts the user to select Garmin devices, returning the chosen devices in a publisher.
    /// - Returns: A publisher that eventually outputs an array of selected `IQDevice` objects.
    func selectDevices() -> AnyPublisher<[IQDevice], Never>

    /// Updates the currently tracked device list. This typically persists the device list and
    /// triggers re-registration for any relevant ConnectIQ events.
    /// - Parameter devices: The new array of `IQDevice` objects to track.
    func updateDeviceList(_ devices: [IQDevice])

    /// Takes raw JSON-encoded watch-state data and dispatches it to any connected watch apps.
    /// - Parameter data: The JSON-encoded data representing the watch state.
    func sendWatchStateData(_ data: Data)

    /// The devices currently known to the app. May be loaded from disk or user selection.
    var devices: [IQDevice] { get }

    /// Sends a test alert (level 1-3) to the Trio Log watch app. Display only.
    func sendTestAlert(level: Int)

    /// Offers a glucose alert to the Trio Log watch app. Returns false when no watch is
    /// registered, in which case nothing was sent. Display only.
    func sendAlert(kind: String, level: Int, text: String, id: String) -> Bool

    /// Saves rescue carbs exactly as the phone's Rescue sheet does (never counted, never dosed for).
    func storeRescueCarbs(grams: Int, at date: Date, source: String) async -> Bool

    /// Records a health log entry (alcohol, feeling ill). A record only.
    func logHealth(name: String, source: String, at date: Date)

    /// Records doses of items in the medication plan, one entry each. A record only.
    func logMeds(items: [String], source: String, at date: Date)

    /// Offers a medication reminder to the Trio Log watch app. Returns false when no watch is registered.
    func sendMedsPrompt(group: MedPlanGroup, remaining: [MedPlanItem], id: String) -> Bool

    /// The running override when it has no end time: its name and when it started.
    func openEndedOverride() async -> (name: String, started: Date)?

    /// Stops the running override, as cancelling it in the app does.
    func cancelActiveOverride() async -> (Bool, String)

    /// Records an "ate" label (size and speed, optionally backdated). A label only: no carbs
    /// are entered and nothing is dosed. Returns the text shown as confirmation.
    @discardableResult func logMealLabel(size: String, speed: String, minutesAgo: Int, source: String, id: String) -> String

    /// The same label at an explicit time (the treatment screen's entry time). `planId` names
    /// the meal plan made for it; `carbs` are carbs typed for the meal, used in place of the
    /// size's grams.
    @discardableResult func logMealLabel(
        size: String,
        speed: String,
        date: Date,
        source: String,
        id: String,
        planId: String?,
        carbs: Double?
    ) -> String

    /// Records a "didn't eat" label.
    func logDidNotEat(source: String, id: String)

    /// The label for a meal preset with today's portion ("smaller", "usual", "bigger"); the
    /// meal plan is made from the preset's own profile.
    @discardableResult func logPresetLabel(
        preset: MealPreset,
        portion: String,
        date: Date,
        source: String,
        id: String,
        planId: String
    ) -> String
}

extension GarminManager {
    /// A label with no plan id and no typed carbs.
    @discardableResult func logMealLabel(size: String, speed: String, date: Date, source: String, id: String) -> String {
        logMealLabel(size: size, speed: speed, date: date, source: source, id: id, planId: nil, carbs: nil)
    }
}

// MARK: - BaseGarminManager

/// Concrete implementation of `GarminManager` that handles:
///  - Device registration/unregistration with Garmin ConnectIQ
///  - Data persistence for selected devices
///  - Generating & sending watch-state updates (glucose, IOB, COB, etc.) to Garmin watch apps.
final class BaseGarminManager: NSObject, GarminManager, Injectable {
    // MARK: - Dependencies & Properties

    /// Observes system-wide notifications, including `.openFromGarminConnect`.
    @Injected() private var notificationCenter: NotificationCenter!

    /// Broadcaster used for publishing or subscribing to global events (e.g., unit changes).
    @Injected() private var broadcaster: Broadcaster!

    /// APSManager containing insulin pump logic, e.g., for making bolus requests, reading basal info, etc.
    @Injected() private var apsManager: APSManager!

    /// Manages local user settings, such as glucose units (mg/dL or mmol/L).
    @Injected() private var settingsManager: SettingsManager!

    /// Stores, retrieves, and updates glucose data in CoreData.
    @Injected() private var glucoseStorage: GlucoseStorage!

    /// Stores, retrieves, and updates insulin dose determinations in CoreData.
    @Injected() private var determinationStorage: DeterminationStorage!

    @Injected() private var iobService: IOBService!

    /// Persists the user's device list between app launches.
    @Persisted(key: "BaseGarminManager.persistedDevices") private var persistedDevices: [GarminDevice] = []

    /// Router for presenting alerts or navigation flows (injected via Swinject).
    private let router: Router

    /// Garmin ConnectIQ shared instance for watch interactions.
    private let connectIQ = ConnectIQ.sharedInstance()

    /// Keeps references to watch apps (both watchface & data field) for each registered device.
    private var watchApps: [IQApp] = []

    /// The Trio Log watch app (repository Garmin-Watch-Trio, folder TrioLog).
    /// Logging and labels only: nothing received from it doses insulin.
    static let companionAppUUID = UUID(uuidString: "B0029D6D-F178-4B8D-9A48-7CD23EBAE78D")

    /// Trio Log app instances, one per registered device. Kept apart from `watchApps`
    /// so the periodic watch-state broadcast is not pushed to an app that is usually closed.
    private var companionApps: [IQApp] = []

    /// Ids of watch log messages already handled (the watch resends if it hears nothing back).
    private var handledWatchLogIDs: [String] = []
    /// The meal offer waiting for the watch to confirm (stage 2). One at a time; expires after 10 minutes.
    var pendingMealOffer: MealOffer?
    /// The bolus check waiting for the watch to confirm. One at a time; expires after 10 minutes.
    var pendingBolusCheck: BolusCheckOffer?
    /// What was last sent to the watch as its settings, and when.
    var lastWatchCfg = ""
    var lastWatchCfgAt = Date.distantPast

    /// Resolver kept for services that are looked up only when a watch log arrives.
    private let serviceResolver: Resolver

    /// A set of Combine cancellables for managing the lifecycle of various subscriptions.
    private var cancellables = Set<AnyCancellable>()

    /// Holds a promise used when the user is selecting devices (via `showDeviceSelection()`).
    private var deviceSelectionPromise: Future<[IQDevice], Never>.Promise?

    /// Subject for debouncing watch state updates
    private let watchStateSubject = PassthroughSubject<Data, Never>()

    /// Current glucose units, either mg/dL or mmol/L, read from user settings.
    private var units: GlucoseUnits = .mgdL

    // MARK: - Debug Logging

    /// Enable/disable watch state preparation and throttling logs:
    /// - Glucose/IOB received, waiting for determination
    /// - Determination arrived, cancelled timer
    /// - Preparing/Prepared watch state, Skipping - data unchanged
    /// - Settings throttle timer started/running/fired
    private let debugWatchState = true

    /// Enable/disable watch status and communication logs:
    /// - Device status changes (connected, notConnected, etc.)
    /// - Registered watchface/datafield
    /// - Sending to / Successfully sent
    /// - Watchface/datafield config changed
    private let debugGarminEnabled = true

    /// Helper method for conditional watch status/comms logging.
    /// Logs messages only if debugGarminEnabled is true.
    /// - Parameter message: The debug message to log.
    private func debugGarmin(_ message: String) {
        guard debugGarminEnabled else { return }
        debug(.watchManager, message)
    }

    // MARK: - Device Ready State (SDK 1.8+)

    /// Tracks which devices have completed characteristic discovery and are ready for communication.
    /// In SDK 1.8+, `deviceStatusChanged: connected` does NOT mean the device is ready.
    /// We must wait for `deviceCharacteristicsDiscovered:` before sending messages.
    private var readyDevices: Set<UUID> = []

    // MARK: - Deduplication

    /// Hash of the last data a watch app actually acknowledged.
    /// Set only when a send succeeds, so data that never arrived is sent again.
    private var lastSentDataHash: Int?

    /// Hash of the most recent data handed to `broadcastWatchStateData`.
    /// A delayed retry is dropped if newer data has been broadcast since.
    private var latestBroadcastHash: Int?

    /// Hash of last prepared data to skip redundant preparation
    private var lastPreparedDataHash: Int?
    private var lastPreparedWatchState: [GarminWatchState]?

    // MARK: - Glucose/Determination Coordination

    /// Delay before sending glucose if determination hasn't arrived (seconds)
    /// Based on log analysis: avg delay ~5s, max ~11s with new timer coordination
    private let glucoseFallbackDelay: TimeInterval = 10

    /// Pending glucose fallback task - cancelled if determination arrives first
    private var pendingGlucoseFallback: DispatchWorkItem?

    /// Queue for glucose fallback timer
    private let timerQueue = DispatchQueue(label: "BaseGarminManager.timerQueue", qos: .utility)

    // MARK: - Settings Change Throttle

    /// Track previous Garmin settings to detect what specifically changed
    private var previousGarminSettings = GarminWatchSettings()

    /// Pending settings update task - waits for user to finish making changes
    private var pendingSettingsUpdate: DispatchWorkItem?

    /// Latest settings data to send when throttle timer fires
    private var pendingSettingsData: Data?

    /// How long to wait for additional settings changes before sending (seconds)
    private let settingsThrottleDuration: TimeInterval = 10

    // MARK: - CoreData & Subscriptions

    /// Queue for handling Core Data change notifications
    private let queue = DispatchQueue(label: "BaseGarminManager.queue", qos: .utility)

    /// Publishes any changed CoreData objects that match our filters (e.g., OrefDetermination, GlucoseStored).
    private var coreDataPublisher: AnyPublisher<Set<NSManagedObjectID>, Never>?

    /// Additional local subscriptions (separate from `cancellables`) for CoreData events.
    private var subscriptions = Set<AnyCancellable>()

    /// Represents the context for background tasks in CoreData.
    let backgroundContext = CoreDataStack.shared.newTaskContext()

    /// Represents the main (view) context for CoreData, typically used on the main thread.
    let viewContext = CoreDataStack.shared.persistentContainer.viewContext

    /// Array of Garmin `IQDevice` objects currently tracked.
    /// Changing this property triggers re-registration and updates persisted devices.
    private(set) var devices: [IQDevice] = [] {
        didSet {
            // Persist newly updated device list
            persistedDevices = devices.map(GarminDevice.init)
            // Re-register for events, app messages, etc.
            registerDevices(devices)
        }
    }

    // MARK: - Initialization

    /// Creates a new `BaseGarminManager`, injecting required services, restoring any persisted devices,
    /// and setting up watchers for data changes (e.g., glucose updates).
    /// - Parameter resolver: Swinject resolver for injecting dependencies like the Router.
    init(resolver: Resolver) {
        router = resolver.resolve(Router.self)!
        serviceResolver = resolver
        super.init()
        injectServices(resolver)
        // Stage 3: a released later portion of a confirmed slow meal is entered here as carbs.
        MealPlanShadow.shared.releaseHandler = { [weak self] planId, number, count, grams, pendingAfter in
            self?.enterMealPortion(planId: planId, number: number, of: count, grams: grams, pendingAfter: pendingAfter)
        }

        // A meal bolus held until glucose rises is given here.
        HeldBolusStore.shared.lowAlertProvider = { [weak self] in
            self?.serviceResolver.resolve(UserNotificationsManager.self)?.lowAlertActive ?? true
        }
        HeldBolusStore.shared.releaseHandler = { [weak self] held, units in
            self?.giveHeldBolus(held, units: units)
        }

        // Unified meal plan: what the calculator calls for now, the low alert level, and its notices.
        PlanStore.shared.lowAlertLevelProvider = { [weak self] in
            self?.serviceResolver.resolve(UserNotificationsManager.self)?.lowAlertLevel ?? 0
        }
        PlanStore.shared.lowHoldWorthyProvider = { [weak self] in
            self?.serviceResolver.resolve(UserNotificationsManager.self)?.lowHoldWorthy ?? false
        }
        PlanStore.shared.calledForProvider = { [weak self] in
            guard let self, let calculator = self.serviceResolver.resolve(BolusCalculationManager.self) else { return nil }
            // The bolus screen's own calculator with no new carbs: carbs on board, glucose, trend and
            // insulin on board at the bolus percentage, within max bolus and Max IOB.
            let result = await calculator.handleBolusCalculation(
                carbs: 0,
                useFattyMealCorrection: false,
                useSuperBolus: false,
                lastLoopDate: self.apsManager.lastLoopDate,
                minPredBG: nil,
                simulatedCOB: nil,
                isBackdated: false
            )
            return (
                calledFor: Double(truncating: result.insulinCalculated as NSNumber),
                iob: -Double(truncating: result.iobInsulinReduction as NSNumber)
            )
        }
        PlanStore.shared.noticeHandler = { [weak self] _, text, failure in
            AlertStatusStore.shared.noteActivity(text)
            DispatchQueue.main.async {
                guard let self else { return }
                _ = self.sendAlert(kind: "meal", level: failure ? 2 : 1, text: text, id: UUID().uuidString)
                self.serviceResolver.resolve(UserNotificationsManager.self)?.postHeldBolusNotice(text)
            }
        }

        connectIQ?.initialize(withUrlScheme: "Trio", uiOverrideDelegate: self)

        restoreDevices()

        subscribeToOpenFromGarminConnect()
        subscribeToWatchState()

        units = settingsManager.settings.units
        previousGarminSettings = settingsManager.settings.garminSettings

        broadcaster.register(SettingsObserver.self, observer: self)

        coreDataPublisher =
            changedObjectsOnManagedObjectContextDidSavePublisher()
                .receive(on: queue)
                .share()
                .eraseToAnyPublisher()

        // Glucose updates - start 20s fallback timer
        // When loop is working: determination arrives within ~5s, cancels timer, sends complete data
        // When loop is slow/failing: timer fires after 20s, sends glucose with stale loop data
        // This ensures watch gets fresh glucose even if loop doesn't complete
        glucoseStorage.updatePublisher
            .receive(on: DispatchQueue.global(qos: .background))
            .sink { [weak self] _ in
                self?.handleGlucoseUpdate()
            }
            .store(in: &subscriptions)

        // IOB updates - also wait for determination like glucose does
        iobService.iobPublisher
            .receive(on: DispatchQueue.global(qos: .background))
            .sink { [weak self] _ in
                self?.handleIOBUpdate()
            }
            .store(in: &subscriptions)

        registerHandlers()
    }

    // MARK: - Settings Helpers

    /// Returns the currently configured Garmin watchface from settings
    private var currentWatchface: GarminWatchface {
        settingsManager.settings.garminSettings.watchface
    }

    /// Returns the currently configured Garmin datafield from settings
    private var currentDatafield: GarminDatafield {
        settingsManager.settings.garminSettings.datafield
    }

    /// Returns whether watchface data transmission is enabled in settings
    private var isWatchfaceDataEnabled: Bool {
        settingsManager.settings.garminSettings.isWatchfaceDataEnabled
    }

    /// SwissAlpine watchface uses historical glucose data (24 entries)
    /// Trio watchface only uses current reading
    private var needsHistoricalGlucoseData: Bool {
        currentWatchface == .swissalpine
    }

    /// Returns the display name for an app UUID (watchface or datafield).
    /// Use this for routine log messages where UUID adds noise.
    private func appDisplayName(for uuid: UUID) -> String {
        if uuid == currentWatchface.watchfaceUUID {
            return "watchface:\(currentWatchface.displayName)"
        } else if uuid == currentDatafield.datafieldUUID {
            return "datafield:\(currentDatafield.displayName)"
        } else {
            return "unknown app"
        }
    }

    /// Returns the detailed display name including UUID for an app.
    /// Use this for registration/connection messages and error scenarios where UUID identification is valuable.
    /// This helps with debugging when multiple versions/distributions exist (local, test, live builds).
    private func appDetailedName(for uuid: UUID) -> String {
        if uuid == currentWatchface.watchfaceUUID {
            return "watchface:\(currentWatchface.displayName) (\(uuid.uuidString))"
        } else if uuid == currentDatafield.datafieldUUID {
            return "datafield:\(currentDatafield.displayName) (\(uuid.uuidString))"
        } else {
            return "unknown app (\(uuid.uuidString))"
        }
    }

    // MARK: - Internal Setup / Handlers

    /// Sets up handlers for OrefDetermination and GlucoseStored entity changes in CoreData.
    /// When these change, we re-compute the Garmin watch state and send updates to the watch.
    private func registerHandlers() {
        // OrefDetermination changes - debounce at CoreData level
        coreDataPublisher?
            .filteredByEntityName("OrefDetermination")
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.triggerWatchStateUpdate(triggeredBy: "Determination")
            }
            .store(in: &subscriptions)

        // GlucoseStored changes - catches single glucose inserts that updatePublisher misses
        // (updatePublisher only fires for batch inserts, not single glucose readings)
        // Debounce at subscriber level to collapse multiple rapid CoreData notifications into one
        coreDataPublisher?
            .filteredByEntityName("GlucoseStored")
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleGlucoseUpdate()
            }
            .store(in: &subscriptions)
    }

    /// Handles glucose updates with delayed fallback
    /// Waits up to 10 seconds for determination to arrive before sending glucose-only update
    /// This ensures we send complete data when loop is working, but still update watch if loop is slow/failing
    private func handleGlucoseUpdate() {
        guard !devices.isEmpty else { return }

        // Cancel any existing fallback timer
        pendingGlucoseFallback?.cancel()

        // Create new fallback task
        let fallback = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            Task {
                do {
                    if self.debugWatchState {
                        debug(
                            .watchManager,
                            "Garmin: Glucose fallback timer fired (no determination in \(Int(self.glucoseFallbackDelay))s)"
                        )
                    }

                    let watchState = try await self.setupGarminWatchState(triggeredBy: "Glucose")
                    let watchStateData = try JSONEncoder().encode(watchState)
                    self.watchStateSubject.send(watchStateData)
                } catch {
                    debug(.watchManager, "Garmin: Error in glucose fallback: \(error)")
                }
            }
        }

        pendingGlucoseFallback = fallback
        timerQueue.asyncAfter(deadline: .now() + glucoseFallbackDelay, execute: fallback)

        if debugWatchState {
            debug(.watchManager, "Garmin: Glucose received - waiting \(Int(glucoseFallbackDelay))s for determination")
        }
    }

    /// Handles IOB updates with delayed fallback
    /// Also waits up to 10 seconds for determination to arrive, restarting the shared timer
    /// This prevents IOB changes from triggering premature watch updates before determination arrives
    private func handleIOBUpdate() {
        guard !devices.isEmpty else { return }

        // Cancel any existing fallback timer (restart the 20s window)
        pendingGlucoseFallback?.cancel()

        // Create new fallback task
        let fallback = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            Task {
                do {
                    if self.debugWatchState {
                        debug(
                            .watchManager,
                            "Garmin: IOB fallback timer fired (no determination in \(Int(self.glucoseFallbackDelay))s)"
                        )
                    }

                    let watchState = try await self.setupGarminWatchState(triggeredBy: "IOB")
                    let watchStateData = try JSONEncoder().encode(watchState)
                    self.watchStateSubject.send(watchStateData)
                } catch {
                    debug(.watchManager, "Garmin: Error in IOB fallback: \(error)")
                }
            }
        }

        pendingGlucoseFallback = fallback
        timerQueue.asyncAfter(deadline: .now() + glucoseFallbackDelay, execute: fallback)

        if debugWatchState {
            debug(.watchManager, "Garmin: IOB received - waiting \(Int(glucoseFallbackDelay))s for determination")
        }
    }

    /// Triggers watch state preparation and sends to debounce subject
    /// If triggered by Determination, cancels pending glucose fallback timer
    private func triggerWatchStateUpdate(triggeredBy trigger: String) {
        guard !devices.isEmpty else { return }

        // If determination arrived, cancel the glucose fallback timer
        // Determination includes both fresh glucose and loop data
        if trigger == "Determination" {
            if pendingGlucoseFallback != nil {
                pendingGlucoseFallback?.cancel()
                pendingGlucoseFallback = nil
                if debugWatchState {
                    debug(.watchManager, "Garmin: Determination arrived - cancelled glucose fallback timer")
                }
            }
        }

        Task {
            do {
                let watchState = try await setupGarminWatchState(triggeredBy: trigger)
                let watchStateData = try JSONEncoder().encode(watchState)
                watchStateSubject.send(watchStateData)
            } catch {
                debug(.watchManager, "Garmin: Error preparing watch state (\(trigger)): \(error)")
            }
        }
    }

    /// Sends settings update with throttle - waits for user to finish making changes
    /// If timer already running, just updates data without rescheduling
    /// When timer fires, sends the latest collected data
    private func sendSettingsUpdateThrottled() {
        guard !devices.isEmpty else { return }

        // If timer already scheduled, just log and return - data will be fresh when timer fires
        if pendingSettingsUpdate != nil {
            if debugWatchState {
                debug(.watchManager, "Garmin: Settings throttle timer running, waiting for more changes")
            }
            return
        }

        // Create new throttled task
        let throttledTask = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            if self.debugWatchState {
                debug(.watchManager, "Garmin: Settings throttle timer fired - sending update")
            }

            Task {
                do {
                    let watchState = try await self.setupGarminWatchState(triggeredBy: "Settings")
                    let watchStateData = try JSONEncoder().encode(watchState)
                    self.watchStateSubject.send(watchStateData)
                } catch {
                    debug(.watchManager, "Garmin: Error preparing settings watch state: \(error)")
                }
            }

            // Clean up
            self.pendingSettingsUpdate = nil
            self.pendingSettingsData = nil
        }

        pendingSettingsUpdate = throttledTask
        timerQueue.asyncAfter(deadline: .now() + settingsThrottleDuration, execute: throttledTask)

        if debugWatchState {
            debug(.watchManager, "Garmin: Settings throttle timer started (\(Int(settingsThrottleDuration))s)")
        }
    }

    // MARK: - CoreData Fetch Methods

    /// Fetches recent glucose readings from CoreData, up to specified limit.
    /// - Parameter limit: Maximum number of glucose entries to fetch (default: 2)
    /// - Returns: An array of `NSManagedObjectID`s for glucose readings.
    private func fetchGlucose(limit: Int = 2) async throws -> [NSManagedObjectID] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: backgroundContext,
            predicate: NSPredicate.glucose,
            key: "date",
            ascending: false,
            fetchLimit: limit
        )

        return try await backgroundContext.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return fetchedResults.map(\.objectID)
        }
    }

    /// Fetches the most recent temporary basal rate from CoreData pump history.
    /// - Returns: An array containing the NSManagedObjectID of the latest temp basal event, if any.
    private func fetchTempBasals() async throws -> [NSManagedObjectID] {
        let tempBasalPredicate = NSPredicate(format: "tempBasal != nil")
        let compoundPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate.pumpHistoryLast24h,
            tempBasalPredicate
        ])

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: backgroundContext,
            predicate: compoundPredicate,
            key: "timestamp",
            ascending: false,
            fetchLimit: 1
        )

        return try await backgroundContext.perform {
            guard let pumpEvents = results as? [PumpEventStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return pumpEvents.map(\.objectID)
        }
    }

    /// Fetches all determinations from the last 30 minutes (no fetch limit).
    /// Returns them sorted newest first, allowing us to find both enacted and suggested determinations.
    /// - Returns: An array of `NSManagedObjectID`s for all determinations in the 30-minute window.
    private func fetchDeterminations30Min() async throws -> [NSManagedObjectID] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: OrefDetermination.self,
            onContext: backgroundContext,
            predicate: NSPredicate.predicateFor30MinAgoForDetermination,
            key: "deliverAt",
            ascending: false,
            fetchLimit: 0 // No limit - get all determinations in 30min window
        )

        return try await backgroundContext.perform {
            guard let fetchedResults = results as? [OrefDetermination] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return fetchedResults.map(\.objectID)
        }
    }

    // MARK: - Watch State Setup

    /// Builds an array of GarminWatchState objects containing current glucose, trend, loop data, and historical readings.
    /// Historical data is included for watchfaces that support it (e.g., SwissAlpine).
    /// - Parameter triggeredBy: A string describing what triggered this update (for debugging/logging).
    /// - Returns: An array of `GarminWatchState` objects with the latest watch data.
    func setupGarminWatchState(triggeredBy: String = #function) async throws -> [GarminWatchState] {
        // Skip if no devices connected
        guard !devices.isEmpty else {
            return []
        }

        if debugWatchState {
            debug(.watchManager, "Garmin: Preparing watch state [Trigger: \(triggeredBy)]")
        }

        // Fetch glucose - SwissAlpine needs 24, Trio needs 2 (for delta calculation)
        let glucoseLimit = needsHistoricalGlucoseData ? 24 : 2
        let glucoseIds = try await fetchGlucose(limit: glucoseLimit)

        // Fetch all determinations from last 30 minutes (no limit)
        // This ensures we get both enacted and suggested determinations
        let allDeterminationIds = try await fetchDeterminations30Min()

        let tempBasalIds = try await fetchTempBasals()

        // Extract all needed values from self before entering perform block (Sendable compliance)
        let unitsValue = units
        let iobValue = formatIOB(iobService.currentIOB ?? Decimal(0))
        let basalProfile = settingsManager.preferences.basalProfile as? [BasalProfileEntry] ?? []
        let displayPrimaryChoice = settingsManager.settings.garminSettings.primaryAttributeChoice.rawValue
        let displaySecondaryChoice = settingsManager.settings.garminSettings.secondaryAttributeChoice.rawValue
        let needsHistoricalData = needsHistoricalGlucoseData
        let shouldDebug = debugWatchState
        let previousHash = lastPreparedDataHash
        let previousWatchState = lastPreparedWatchState

        // Capture context locally for use in perform block
        let context = backgroundContext

        let watchStates = await context.perform {
            // Fetch Core Data objects inside perform block
            let glucoseObjects = glucoseIds.compactMap { context.object(with: $0) as? GlucoseStored }
            let allDeterminationObjects = allDeterminationIds.compactMap { context.object(with: $0) as? OrefDetermination }
            let tempBasalObjects = tempBasalIds.compactMap { context.object(with: $0) as? PumpEventStored }
            var watchStates: [GarminWatchState] = []

            let unitsHint = unitsValue == .mgdL ? "mgdl" : "mmol"

            // Find enacted determination for timestamp (when loop actually ran)
            // If no enacted determination exists in last 30 min, use a synthetic timestamp
            // of "31 minutes ago" so watchface can distinguish between:
            //   - nil = no data received yet (watch startup)
            //   - 31+ min old = loop is stale
            let enactedDetermination = allDeterminationObjects.first(where: { $0.enacted })
            let enactedTimestamp: Date = enactedDetermination?.timestamp ?? Date().addingTimeInterval(-31 * 60)

            // Extract data values from most recent determination (enacted or suggested)
            // Suggested sets provide latest calculations even if loop hasn't run yet
            var cobValue: Double?
            var sensRatioValue: Double?
            var isfValue: Int16?
            var eventualBGValue: Int16?

            if let latestDetermination = allDeterminationObjects.first {
                cobValue = Double(latestDetermination.cob)

                if let ratio = latestDetermination.sensitivityRatio {
                    sensRatioValue = Double(truncating: ratio)
                }

                if let isf = latestDetermination.insulinSensitivity {
                    isfValue = Int16(truncating: isf)
                }

                if let eventualBG = latestDetermination.eventualBG {
                    eventualBGValue = Int16(truncating: eventualBG)
                }
            }

            // TBR from temp basal or profile
            var tbrValue: Double?
            if let firstTempBasal = tempBasalObjects.first,
               let tempBasalData = firstTempBasal.tempBasal,
               let tempRate = tempBasalData.rate
            {
                tbrValue = Double(truncating: tempRate)
            } else {
                // Fall back to scheduled basal from profile
                if !basalProfile.isEmpty {
                    let now = Date()
                    let calendar = Calendar.current
                    let currentTimeMinutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)

                    for entry in basalProfile.reversed() {
                        if entry.minutes <= currentTimeMinutes {
                            tbrValue = Double(entry.rate)
                            break
                        }
                    }
                }
            }

            // Process glucose readings
            let entriesToSend = needsHistoricalData ? glucoseObjects.count : 1

            for (index, glucose) in glucoseObjects.enumerated() {
                guard index < entriesToSend else { break }

                let glucoseValue = glucose.glucose

                var watchState = GarminWatchState()

                // Loop timestamp: Only use enacted determination timestamp (never glucose timestamp)
                // This shows when the loop actually executed, not when glucose was received
                if index == 0 {
                    watchState.date = UInt64(enactedTimestamp.timeIntervalSince1970 * 1000)
                } else {
                    watchState.date = glucose.date.map { UInt64($0.timeIntervalSince1970 * 1000) }
                }

                watchState.sgv = glucoseValue

                // Only add extended data for first entry
                if index == 0 {
                    watchState.direction = glucose.direction ?? "--"

                    // Delta calculation
                    if glucoseObjects.count > 1 {
                        watchState.delta = glucose.glucose - glucoseObjects[1].glucose
                    } else {
                        watchState.delta = 0
                    }

                    // Glucose timestamp: Used by watchface to determine if glucose is fresh
                    // Enables green coloring when: enacted loop is 6+ min old but glucose is <10 min old
                    watchState.glucoseDate = glucose.date.map { UInt64($0.timeIntervalSince1970 * 1000) }

                    watchState.units_hint = unitsHint
                    watchState.iob = iobValue
                    watchState.cob = cobValue
                    watchState.tbr = tbrValue
                    watchState.isf = isfValue
                    watchState.eventualBG = eventualBGValue
                    // Custom faces show "POD" when the pod's hard stop falls in tonight's night hours.
                    watchState.podChange = self.podChangeDue() ? true : nil
                    watchState.sensRatio = sensRatioValue
                    watchState.displayPrimaryAttributeChoice = displayPrimaryChoice
                    watchState.displaySecondaryAttributeChoice = displaySecondaryChoice
                }

                watchStates.append(watchState)
            }

            // Deduplicate: Check if data is unchanged from last preparation
            let currentHash = watchStates.hashValue
            if currentHash == previousHash {
                if shouldDebug {
                    debug(.watchManager, "Garmin: Skipping - data unchanged")
                }
                return previousWatchState ?? watchStates
            }

            if shouldDebug {
                let iobFormatted = String(format: "%.1f", watchStates.first?.iob ?? 0)
                let cobFormatted = String(format: "%.0f", watchStates.first?.cob ?? 0)
                let tbrFormatted = String(format: "%.2f", watchStates.first?.tbr ?? 0)
                let sensRatioFormatted = String(format: "%.2f", watchStates.first?.sensRatio ?? 0)
                debug(
                    .watchManager,
                    "Garmin: Prepared \(watchStates.count) entries - sgv: \(watchStates.first?.sgv ?? 0), iob: \(iobFormatted), cob: \(cobFormatted), tbr: \(tbrFormatted), eventualBG: \(watchStates.first?.eventualBG ?? 0), sensRatio: \(sensRatioFormatted)"
                )
            }

            return watchStates
        }

        // Cache for deduplication (outside perform block)
        lastPreparedDataHash = watchStates.hashValue
        lastPreparedWatchState = watchStates

        return watchStates
    }

    /// Formats IOB (Insulin On Board) value with 1 decimal precision for display.
    /// Prevents small values from rounding to zero by enforcing a minimum magnitude of 0.1.
    /// - Parameter value: The IOB value to format.
    /// - Returns: The formatted IOB value as a Double with 1 decimal place.
    private func formatIOB(_ value: Decimal) -> Double {
        let doubleValue = NSDecimalNumber(decimal: value).doubleValue
        if doubleValue.magnitude < 0.1, doubleValue != 0 {
            return doubleValue > 0 ? 0.1 : -0.1
        }
        return (doubleValue * 10).rounded() / 10
    }

    // MARK: - Device & App Registration

    /// Registers the given devices for ConnectIQ events (device status changes) and watch app messages.
    /// It also creates and registers watch apps (watchface + data field) for each device.
    /// - Parameter devices: The devices to register.
    private func registerDevices(_ devices: [IQDevice]) {
        watchApps.removeAll()
        companionApps.removeAll()

        // Reset broadcast hash so newly registered apps receive data
        // Without this, hash deduplication could skip sending to new apps if data unchanged
        lastSentDataHash = nil

        // Note: Do NOT clear readyDevices here. The device ready state is based on BLE
        // characteristic discovery, which only happens on new connections. Re-registering
        // for app messages doesn't affect the underlying BLE connection state.

        for device in devices {
            connectIQ?.register(forDeviceEvents: device, delegate: self)

            // Register watchface if enabled
            if isWatchfaceDataEnabled,
               let watchfaceUUID = currentWatchface.watchfaceUUID,
               let watchfaceApp = IQApp(uuid: watchfaceUUID, store: UUID(), device: device)
            {
                debugGarmin("Garmin: Registered \(appDetailedName(for: watchfaceUUID))")
                watchApps.append(watchfaceApp)
                connectIQ?.register(forAppMessages: watchfaceApp, delegate: self)
            } else if !isWatchfaceDataEnabled {
                debugGarmin("Garmin: Watchface data disabled - skipping watchface registration")
            }

            // Always register datafield (if configured)
            if let datafieldUUID = currentDatafield.datafieldUUID,
               let datafieldApp = IQApp(uuid: datafieldUUID, store: UUID(), device: device)
            {
                debugGarmin("Garmin: Registered \(appDetailedName(for: datafieldUUID))")
                watchApps.append(datafieldApp)
                connectIQ?.register(forAppMessages: datafieldApp, delegate: self)
            }

            // Trio Log watch app: listen for its messages. Not added to `watchApps`.
            if let companionUUID = BaseGarminManager.companionAppUUID,
               let companionApp = IQApp(uuid: companionUUID, store: UUID(), device: device)
            {
                debugGarmin("Garmin: Registered Trio Log app (\(companionUUID.uuidString))")
                companionApps.append(companionApp)
                connectIQ?.register(forAppMessages: companionApp, delegate: self)
            }
        }
    }

    /// Restores previously persisted devices from local storage into `devices`.
    private func restoreDevices() {
        devices = persistedDevices.map(\.iqDevice)
    }

    // MARK: - Simulator Support

    #if targetEnvironment(simulator)
        /// Mock IQDevice class for simulator testing
        /// Minimal implementation just for testing - no actual Garmin functionality
        class MockIQDevice: IQDevice {
            private let _uuid: UUID
            private let _friendlyName: String
            private let _modelName: String

            override var uuid: UUID { _uuid }
            override var friendlyName: String { _friendlyName }
            override var modelName: String { _modelName }
            var status: IQDeviceStatus { .connected }

            init(uuid: UUID, friendlyName: String, modelName: String) {
                _uuid = uuid
                _friendlyName = friendlyName
                _modelName = modelName
                super.init()
            }

            @available(*, unavailable) required init?(coder _: NSCoder) {
                fatalError("init(coder:) not implemented for mock device")
            }

            /// Shared simulated device UUID for consistency across the app
            static let simulatedUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")
                ?? UUID()

            /// Creates the standard simulated Enduro 3 device
            static func createSimulated() -> MockIQDevice {
                MockIQDevice(
                    uuid: simulatedUUID,
                    friendlyName: "Enduro 3 Sim",
                    modelName: "Enduro 3"
                )
            }
        }
    #endif

    // MARK: - Combine Subscriptions

    /// Subscribes to the `.openFromGarminConnect` notification, parsing devices from the given URL
    /// and updating the device list accordingly.
    private func subscribeToOpenFromGarminConnect() {
        notificationCenter
            .publisher(for: .openFromGarminConnect)
            .sink { [weak self] notification in
                guard let self = self, let url = notification.object as? URL else { return }
                self.parseDevices(for: url)
            }
            .store(in: &cancellables)
    }

    /// Subscribes to watch state updates with debouncing
    private func subscribeToWatchState() {
        watchStateSubject
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] data in
                self?.broadcastWatchStateData(data)
            }
            .store(in: &cancellables)
    }

    // MARK: - Parsing & Broadcasting

    /// Parses devices from a Garmin Connect URL and updates our `devices` property.
    /// - Parameter url: The URL provided by Garmin Connect containing device selection info.
    private func parseDevices(for url: URL) {
        let parsed = connectIQ?.parseDeviceSelectionResponse(from: url) as? [IQDevice]
        devices = parsed ?? []
        deviceSelectionPromise?(.success(devices))
        deviceSelectionPromise = nil
    }

    /// Broadcasts watch state data to all registered apps
    private func broadcastWatchStateData(_ data: Data) {
        // Deduplicate: Use stable content-based hash (sorted JSON bytes)
        let currentHash: Int
        if let sortedData = try? JSONSerialization.data(
            withJSONObject: JSONSerialization.jsonObject(with: data, options: []),
            options: [.sortedKeys]
        ) {
            currentHash = sortedData.base64EncodedString().hashValue
        } else {
            currentHash = data.count // Fallback
        }

        if currentHash == lastSentDataHash {
            if debugWatchState {
                debug(.watchManager, "Garmin: Skipping broadcast - data unchanged")
            }
            return
        }

        guard let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []) else {
            debug(.watchManager, "Garmin: Invalid JSON for watch-state data")
            return
        }

        latestBroadcastHash = currentHash

        watchApps.forEach { app in
            guard let appUUID = app.uuid else {
                debug(.watchManager, "Garmin: Skipping app with undefined UUID")
                return
            }
            let appName = self.appDisplayName(for: appUUID)

            // Check if device is ready (SDK 1.8+ requirement)
            guard let device = app.device, readyDevices.contains(device.uuid) else {
                debugGarmin("Garmin: Skipping \(appName) - device not ready")
                return
            }

            connectIQ?.getAppStatus(app) { [weak self] status in
                // Only a definite "not installed" stops the send. No answer
                // (nil) is treated as unknown: try anyway and let the send
                // result decide.
                if status?.isInstalled == false {
                    debug(.watchManager, "Garmin: App not installed: \(appName)")
                    return
                }
                self?.debugGarmin("Garmin: Sending to \(appName)")
                self?.sendMessage(jsonObject as Any, to: app, appName: appName, dataHash: currentHash)
            }
        }

        // The hash is recorded as sent in sendMessage, only once a watch app
        // has acknowledged it. Recording it here marked data as sent even
        // when the device was not ready or every attempt failed, and the
        // next identical payload was then skipped as "unchanged".
    }

    // MARK: - GarminManager Conformance

    /// Prompts the user to select one or more Garmin devices, returning a publisher that emits
    /// the final array of selected devices once the user finishes selection.
    /// - Returns: An `AnyPublisher` emitting `[IQDevice]` on success, or empty array on error/timeout.
    func selectDevices() -> AnyPublisher<[IQDevice], Never> {
        Future { [weak self] promise in
            guard let self = self else {
                promise(.success([]))
                return
            }
            self.deviceSelectionPromise = promise
            self.connectIQ?.showDeviceSelection()
        }
        .timeout(.seconds(120), scheduler: DispatchQueue.main)
        .replaceEmpty(with: [])
        .eraseToAnyPublisher()
    }

    /// Updates the manager's list of devices, typically after user selection or manual changes.
    /// - Parameter devices: The new array of `IQDevice` objects to track.
    func updateDeviceList(_ devices: [IQDevice]) {
        self.devices = devices
    }

    /// Sends the given watch state data to the debounce subject for eventual broadcast.
    /// - Parameter data: JSON-encoded data representing the latest watch state.
    func sendWatchStateData(_ data: Data) {
        watchStateSubject.send(data)
    }

    // MARK: - Helper: Sending Messages

    /// Delays before each retry of a failed send, in seconds.
    private static let sendRetryDelays: [Double] = [2, 10, 30]

    /// Sends a message to a given IQApp.
    /// A failed send is retried after 2, 10 and 30 seconds, unless newer data
    /// has been broadcast in the meantime. The data is recorded as sent only
    /// when the watch acknowledges it.
    /// - Parameters:
    ///   - msg: The data to send to the watch app.
    ///   - app: The `IQApp` instance representing the watchface or data field.
    ///   - appName: The display name of the app for logging.
    ///   - dataHash: Hash of the broadcast this message belongs to, if any.
    ///   - attempt: 0 for the first try, then the retry number.
    private func sendMessage(_ msg: Any, to app: IQApp, appName: String, dataHash: Int? = nil, attempt: Int = 0) {
        connectIQ?.sendMessage(
            msg,
            to: app,
            progress: { _, _ in },
            completion: { [weak self] result in
                switch result {
                case .success:
                    debug(.watchManager, "Garmin: Successfully sent to \(appName)")
                    if let dataHash = dataHash {
                        DispatchQueue.main.async {
                            self?.lastSentDataHash = dataHash
                        }
                    }
                default:
                    let delays = BaseGarminManager.sendRetryDelays
                    guard attempt < delays.count else {
                        debug(.watchManager, "Garmin: FAILED to send to \(appName) (all retries failed)")
                        return
                    }
                    let delay = delays[attempt]
                    debug(.watchManager, "Garmin: FAILED to send to \(appName) - retry \(attempt + 1) in \(Int(delay))s")
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        guard let self = self else { return }
                        // Newer data has been broadcast since: let that one through instead.
                        if let dataHash = dataHash, dataHash != self.latestBroadcastHash {
                            self.debugGarmin("Garmin: Dropping retry to \(appName) - newer data pending")
                            return
                        }
                        self.debugGarmin("Garmin: Retrying send to \(appName)")
                        self.sendMessage(msg, to: app, appName: appName, dataHash: dataHash, attempt: attempt + 1)
                    }
                }
            }
        )
    }
}

// MARK: - Extensions

extension BaseGarminManager: IQUIOverrideDelegate, IQDeviceEventDelegate, IQAppMessageDelegate {
    // MARK: - IQUIOverrideDelegate

    /// Called if the Garmin Connect Mobile app is not installed or otherwise not available.
    /// Typically, you would show an alert or prompt the user to install the app from the store.
    func needsToInstallConnectMobile() {
        debug(.apsManager, "Garmin is not available")
        let messageCont = MessageContent(
            content: "The app Garmin Connect must be installed to use Trio.\nGo to the App Store to download it.",
            type: .warning,
            subtype: .misc,
            title: "Garmin is not available"
        )
        router.alertMessage.send(messageCont)
    }

    // MARK: - IQDeviceEventDelegate

    /// Called whenever the status of a registered Garmin device changes (e.g., connected, not found, etc.).
    /// Note: In SDK 1.8+, `connected` does NOT mean ready for communication.
    /// Wait for `deviceCharacteristicsDiscovered:` before sending messages.
    /// - Parameters:
    ///   - device: The device whose status has changed.
    ///   - status: The new status for the device.
    func deviceStatusChanged(_ device: IQDevice, status: IQDeviceStatus) {
        // Always log connection state changes - critical for diagnosing SDK issues
        switch status {
        case .invalidDevice:
            debug(.watchManager, "Garmin: Device status -> invalidDevice")
            readyDevices.remove(device.uuid)
        case .bluetoothNotReady:
            debug(.watchManager, "Garmin: Device status -> bluetoothNotReady")
            readyDevices.remove(device.uuid)
        case .notFound:
            debug(.watchManager, "Garmin: Device status -> notFound")
            readyDevices.remove(device.uuid)
        case .notConnected:
            debug(.watchManager, "Garmin: Device status -> notConnected")
            readyDevices.remove(device.uuid)
        case .connected:
            debug(.watchManager, "Garmin: Device status -> connected (waiting for characteristics)")
            // Safety net: if the characteristics callback never arrives after a
            // reconnect, the device would stay "not ready" and every send would
            // be skipped until the app restarts. After 15 s, if it is still
            // connected, treat it as ready; a premature send only fails and retries.
            let deviceUUID: UUID = device.uuid
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self = self else { return }
                guard !self.readyDevices.contains(deviceUUID) else { return }
                guard self.connectIQ?.getDeviceStatus(device) == .connected else { return }
                debug(.watchManager, "Garmin: No characteristics callback after 15s - treating device as ready")
                self.readyDevices.insert(deviceUUID)
                self.lastSentDataHash = nil
                self.triggerWatchStateUpdate(triggeredBy: "DeviceReadyFallback")
            }
        @unknown default:
            debug(.watchManager, "Garmin: Device status -> unknown(\(status.rawValue))")
        }
    }

    /// Called when device characteristics are discovered and the device is ready for communication.
    /// This is required in SDK 1.8+ - sending before this callback may fail.
    /// - Parameter device: The device whose characteristics have been discovered.
    func deviceCharacteristicsDiscovered(_ device: IQDevice) {
        debug(.watchManager, "Garmin: Device characteristics discovered - ready for communication")
        readyDevices.insert(device.uuid)

        // Whatever was "sent" before the reconnect may not have arrived:
        // forget it so the current data goes out again.
        lastSentDataHash = nil

        // Trigger a data send now that device is ready
        // This ensures newly connected devices get data promptly
        triggerWatchStateUpdate(triggeredBy: "DeviceReady")
    }

    // MARK: - IQAppMessageDelegate

    /// Called when a message arrives from a Garmin watch app (watchface or data field).
    /// If the watch requests a "status" update, we call `setupGarminWatchState()` asynchronously
    /// and re-send the watch state data.
    /// - Parameters:
    ///   - message: The message content from the watch app.
    ///   - app: The watch app sending the message.
    func receivedMessage(_ message: Any, from app: IQApp) {
        guard let appUUID = app.uuid else {
            debug(.watchManager, "Garmin: Received message from app with undefined UUID - ignoring")
            return
        }
        // The Trio Log watch app has its own handler (logging and labels only).
        if appUUID == BaseGarminManager.companionAppUUID {
            handleCompanionMessage(message, from: app)
            return
        }

        let appName = appDisplayName(for: appUUID)
        debugGarmin("Garmin: Received message '\(message)' from \(appName)")

        // If watch requests status update, send current data via unified path
        guard let statusString = message as? String, statusString == "status" else {
            return
        }

        // Use triggerWatchStateUpdate for consistent deduplication and debouncing
        // This prevents double sends when watchface request coincides with determination
        triggerWatchStateUpdate(triggeredBy: "WatchRequest")
    }
}

extension BaseGarminManager: SettingsObserver {
    /// Called whenever TrioSettings changes (e.g., user toggles mg/dL vs. mmol/L, watchface selection, etc.).
    /// Compares previous vs current settings to determine what changed and responds appropriately.
    /// - Parameter _: The updated TrioSettings instance.
    func settingsDidChange(_: TrioSettings) {
        let currentGarminSettings = settingsManager.settings.garminSettings
        let currentUnits = settingsManager.settings.units

        // Detect what specifically changed
        let unitsChanged = currentUnits != units
        let watchfaceChanged = currentGarminSettings.watchface != previousGarminSettings.watchface
        let datafieldChanged = currentGarminSettings.datafield != previousGarminSettings.datafield
        let watchfaceDataEnabledChanged = currentGarminSettings.isWatchfaceDataEnabled != previousGarminSettings
            .isWatchfaceDataEnabled
        let displayAttributesChanged = currentGarminSettings.primaryAttributeChoice != previousGarminSettings
            .primaryAttributeChoice ||
            currentGarminSettings.secondaryAttributeChoice != previousGarminSettings.secondaryAttributeChoice

        // Update stored values
        units = currentUnits

        // Re-register devices only if watchface/datafield configuration changed
        if watchfaceChanged || datafieldChanged || watchfaceDataEnabledChanged {
            debugGarmin("Garmin: Watchface/datafield config changed - re-registering devices")
            if !devices.isEmpty {
                registerDevices(devices)
            }
        }

        // Send update for settings that affect displayed data
        // Watchface/datafield changes only need re-registration, not data update
        // Disabling watchface data doesn't need an update (nothing to send to)
        let watchfaceDataJustEnabled = watchfaceDataEnabledChanged && currentGarminSettings.isWatchfaceDataEnabled

        if watchfaceDataJustEnabled {
            // Send immediately when watchface data is enabled - user wants to see data now
            if debugWatchState {
                debug(.watchManager, "Garmin: Watchface data enabled - sending update immediately")
            }
            triggerWatchStateUpdate(triggeredBy: "Settings")
        } else if unitsChanged || displayAttributesChanged {
            // Throttle other settings changes in case user makes multiple changes
            if debugWatchState {
                debug(.watchManager, "Garmin: Settings changed - scheduling throttled update")
            }
            sendSettingsUpdateThrottled()
        }

        // Store current Garmin settings for next comparison
        previousGarminSettings = currentGarminSettings
    }
}

// MARK: - Trio Log watch app (logging and labels only)

/// Messages from the Trio Log watch app. Nothing here delivers insulin or enters
/// carbs that the loop counts:
/// - "status": reply with the current watch state, to that app only
/// - rescue: saved through the existing rescue-carbs path (excluded from oref)
/// - ate / noteat: telemetry labels only
/// - ping: reply at once (link check)
extension BaseGarminManager {
    private static let companionName = "Trio Log"
    private static let allowedRescueGrams = [10, 15, 20, 30]
    private static let allowedMealSizes = ["small", "medium", "large"]
    private static let allowedMealSpeeds = ["fast", "normal", "slow"]

    private func handleCompanionMessage(_ message: Any, from app: IQApp) {
        let name = BaseGarminManager.companionName

        if let text = message as? String {
            if text == "status" {
                sendCurrentState(to: app)
            }
            return
        }

        guard let dict = message as? [String: Any], let type = dict["type"] as? String else {
            debug(.watchManager, "Garmin: Trio Log sent an unrecognised message")
            return
        }
        let id = (dict["id"] as? String) ?? ""

        if type == "ping" {
            sendMessage(["pong": id], to: app, appName: name)
            return
        }

        if type == "alertSeen" {
            let how = (dict["how"] as? String) ?? ""
            let where_ = how == "open" ? "app was open" : "opened later"
            WatchAlertTestStatus.shared.set("Seen on the watch (\(where_)) at \(WatchAlertTestStatus.clock())")
            debug(.watchManager, "Garmin: Trio Log alert seen (\(how))")
            if how == "open" {
                // The watch showed it straight away: the phone notification is not needed.
                serviceResolver.resolve(UserNotificationsManager.self)?.watchSawAlert(id: id)
            }
            return
        }

        // "Did you eat?" was skipped on the watch: no label, but worth counting.
        if type == "riseSkip" {
            logWatchTelemetry(kind: .glucoseAlertSnoozed, payload: ["type": .string("riseSkipped")], at: Date())
            return
        }

        // Graph page on the watch: the last 3 hours of glucose, oldest first, 0 where missing.
        if type == "history" {
            Task { [weak self] in
                guard let self else { return }
                let values = await self.recentGlucoseSlots()
                DispatchQueue.main.async {
                    self.sendMessage(["history": values] as [String: Any], to: app, appName: name)
                }
            }
            return
        }

        // Overrides from the watch. Starting or stopping an override changes insulin delivery;
        // the watch requires a 3-second hold before it sends either request, only presets that
        // already exist in Trio can be started, and nothing is assumed until this reply arrives.
        if ["overrides", "overrideOn", "overrideOff"].contains(type) {
            let presetName = (dict["name"] as? String) ?? ""
            Task { [weak self] in
                guard let self else { return }
                var ok = true
                var text = ""
                if type == "overrideOn" {
                    (ok, text) = await self.startOverridePreset(named: presetName)
                } else if type == "overrideOff" {
                    (ok, text) = await self.cancelActiveOverride()
                }
                var reply: [String: Any] = [
                    "overrides": await self.overridePresetList(),
                    "override": await self.activeOverrideName()
                ]
                if !id.isEmpty {
                    reply["ack"] = id
                    reply["ok"] = ok
                    reply["text"] = text
                }
                DispatchQueue.main.async {
                    self.sendMessage(reply, to: app, appName: name)
                }
            }
            return
        }

        // Alerts page on the watch: status, acknowledge, snooze, settings. None of this doses.
        if ["alerts", "alertAck", "alertSnooze", "alertSettings"].contains(type) {
            guard let notifications = serviceResolver.resolve(UserNotificationsManager.self) else { return }
            let kind = (dict["kind"] as? String) ?? ""
            Task { @MainActor [weak self] in
                var text = ""
                switch type {
                case "alertAck":
                    if kind == "low" {
                        await notifications.acknowledgeLow(holdMinutes: nil, source: "watch")
                        text = "Low acknowledged"
                    } else {
                        text = "OK"
                    }
                case "alertSnooze":
                    let minutes = (dict["minutes"] as? NSNumber)?.intValue ?? 0
                    if kind == "high" {
                        let step = (dict["step"] as? NSNumber)?.intValue
                        await notifications.applyHighSnooze(for: TimeInterval(max(minutes, 0) * 60), step: step)
                        text = minutes > 0 ? "Highs quiet \(minutes / 60) h" : "High snooze off"
                    } else if kind == "low" {
                        await notifications.acknowledgeLow(holdMinutes: minutes, source: "watchSnooze")
                        text = "Low quiet \(min(max(minutes, 1), LowAlertConfig.maxSnoozeMinutes)) min"
                    }
                case "alertSettings":
                    notifications.applyAlertSettings(dict)
                    text = "Settings saved"
                default:
                    break
                }
                var reply: [String: Any] = ["alerts": notifications.alertSnapshot()]
                // Small extras for the main screen: the active override and the pod-change flag.
                if let self {
                    reply["override"] = await self.activeOverrideName()
                    reply["pod"] = self.podChangeDue()
                }
                if !id.isEmpty {
                    reply["ack"] = id
                    reply["ok"] = true
                    reply["text"] = text
                }
                self?.sendMessage(reply, to: app, appName: name)
            }
            return
        }

        // Health log on the watch: today's medications and the other buttons. Nothing here doses.
        if type == "logItems" || type == "meds" {
            let reply: [String: Any] = ["meds": MedStore.watchPayload(now: Date()), "logItems": HealthLogConfig.buttons]
            sendMessage(reply, to: app, appName: name)
            // The copy on the phone can be a few minutes behind Z-Score. Read the newest one now
            // and send the list again if it is different, so a button added a moment ago shows
            // up while the menu is still open.
            let before = (UserDefaults.standard.string(forKey: MedStore.planKey) ?? "") + HealthLogConfig.buttons.joined(separator: ",")
            Task { [weak self] in
                await AlgorithmTelemetryFirestoreUploader.shared.syncHealth(keychain: BaseKeychain(), force: true)
                let after = (UserDefaults.standard.string(forKey: MedStore.planKey) ?? "") + HealthLogConfig.buttons.joined(separator: ",")
                guard after != before else { return }
                let fresh: [String: Any] = ["meds": MedStore.watchPayload(now: Date()), "logItems": HealthLogConfig.buttons]
                self?.sendMessage(fresh, to: app, appName: name)
            }
            return
        }

        // Snooze a medication reminder to an hour chosen on the watch (a later hour today).
        if type == "medSnooze" {
            let group = (dict["group"] as? String) ?? ""
            let hour = (dict["hour"] as? NSNumber)?.intValue ?? -1
            let now = Date()
            if !group.isEmpty, MedStore.snoozeHours(now: now).contains(hour),
               let until = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: now)
            {
                MedStore.snooze(group, until: until, now: now)
                sendMessage(["ack": id, "ok": true, "text": "Snoozed to \(MedStore.hourText(hour))"] as [String: Any], to: app, appName: name)
            } else {
                sendMessage(["ack": id, "ok": false, "text": "Could not snooze"] as [String: Any], to: app, appName: name)
            }
            return
        }

        // The watch resends if it hears nothing back: answer again, log once.
        if !id.isEmpty, handledWatchLogIDs.contains(id) {
            sendMessage(["ack": id, "ok": true, "text": "Already logged"] as [String: Any], to: app, appName: name)
            return
        }

        // Use the watch's time for the event if it is plausible, otherwise now.
        var eventDate = Date()
        if let ts = (dict["ts"] as? NSNumber)?.doubleValue, ts > 0,
           abs(Date().timeIntervalSince1970 - ts) < 600
        {
            eventDate = Date(timeIntervalSince1970: ts)
        }

        switch type {
        case "rescue":
            // A starred rescue preset: the watch names it, the grams and the name are Trio's own.
            var presetName: String?
            var grams = (dict["grams"] as? NSNumber)?.intValue ?? 0
            if let wanted = dict["preset"] as? String, !wanted.isEmpty {
                guard let preset = settingsManager.settings.rescuePresets
                    .first(where: { $0.onWatch && $0.id.uuidString.hasPrefix(wanted) })
                else {
                    sendMessage(["ack": id, "ok": false, "text": "Rescue not found in Trio"] as [String: Any], to: app, appName: name)
                    return
                }
                presetName = preset.name
                // Half, one, one and a half or two of the item (2026-12-14); the watch sends halves.
                let halves = (dict["halves"] as? NSNumber)?.intValue ?? 2
                guard (1 ... 4).contains(halves) else {
                    sendMessage(["ack": id, "ok": false, "text": "Amount not accepted"] as [String: Any], to: app, appName: name)
                    return
                }
                let exact = NSDecimalNumber(decimal: preset.carbs * Decimal(halves) / 2).doubleValue
                grams = Int(exact.rounded())
            }
            guard presetName != nil ? (1 ... 120).contains(grams) : BaseGarminManager.allowedRescueGrams.contains(grams) else {
                sendMessage(["ack": id, "ok": false, "text": "Amount not accepted"] as [String: Any], to: app, appName: name)
                return
            }
            rememberWatchLog(id)
            debug(.watchManager, "Garmin: Trio Log rescue \(grams) g \(presetName ?? "")")
            Task { [weak self] in
                guard let self = self else { return }
                let stored = await self.storeRescueCarbs(grams: grams, at: eventDate, source: "watch", presetName: presetName)
                let text = stored ? "Logged \(grams) g rescue" : "Trio could not save it"
                DispatchQueue.main.async {
                    self.sendMessage(["ack": id, "ok": stored, "text": text] as [String: Any], to: app, appName: name)
                }
            }

        case "ate":
            let size = (dict["size"] as? String) ?? ""
            let speed = (dict["speed"] as? String) ?? ""
            guard BaseGarminManager.allowedMealSizes.contains(size),
                  BaseGarminManager.allowedMealSpeeds.contains(speed)
            else {
                sendMessage(["ack": id, "ok": false, "text": "Label not accepted"] as [String: Any], to: app, appName: name)
                return
            }
            // "Ate 30 minutes ago": the watch sends how long ago; only the offered choices count.
            var minutesAgo = (dict["ago"] as? NSNumber)?.intValue ?? 0
            if !BaseGarminManager.allowedMinutesAgo.contains(minutesAgo) { minutesAgo = 0 }
            rememberWatchLog(id)
            // "Change the meal" on the watch: the label it replaces is taken back first, as long
            // as nothing was entered for it.
            if let replaced = dict["replaces"] as? String, !replaced.isEmpty,
               let old = pendingMealOffer, old.planId == replaced
            {
                pendingMealOffer = nil
                WatchLabelStore.shared.remove(id: old.labelId)
                MealPlanShadow.shared.remove(replaced)
                logWatchTelemetry(kind: .watchAteLabelRemoved, payload: ["planId": .string(replaced)], at: Date())
            }
            let planId = UUID().uuidString
            let text = logMealLabel(
                size: size, speed: speed,
                date: Date().addingTimeInterval(TimeInterval(-minutesAgo * 60)),
                source: "watch", id: id, planId: planId, carbs: nil
            )
            // Stage 2 (off unless switched on): also offer the carbs and the bolus calculator's
            // amount. Nothing is entered or dosed until the watch confirms.
            guard MealPlanConfig.suggestEnabled else {
                sendMessage(["ack": id, "ok": true, "text": text] as [String: Any], to: app, appName: name)
                return
            }
            Task { [weak self] in
                guard let self = self else { return }
                let offer = await self.makeMealOffer(
                    planId: planId, size: size, speed: speed, minutesAgo: minutesAgo, labelId: id
                )
                DispatchQueue.main.async {
                    self.sendMessage(
                        ["ack": id, "ok": true, "text": text, "meal": offer] as [String: Any], to: app, appName: name
                    )
                }
            }

        case "ateMeal":
            // A starred meal preset picked on the watch, with today's portion. Like "ate":
            // the label is saved and Trio answers with what it offers; nothing is entered
            // until the watch confirms.
            let portion = (dict["portion"] as? String) ?? "usual"
            guard MealPresetConfig.enabled, MealPlanConfig.suggestEnabled,
                  let preset = MealPresetStore.shared.find((dict["meal"] as? String) ?? ""),
                  MealPresetConfig.portionsAllowed.contains(portion)
            else {
                sendMessage(["ack": id, "ok": false, "text": "Meal not accepted"] as [String: Any], to: app, appName: name)
                return
            }
            var minutesAgo = (dict["ago"] as? NSNumber)?.intValue ?? 0
            if !BaseGarminManager.allowedMinutesAgo.contains(minutesAgo) { minutesAgo = 0 }
            rememberWatchLog(id)
            if let replaced = dict["replaces"] as? String, !replaced.isEmpty,
               let old = pendingMealOffer, old.planId == replaced
            {
                pendingMealOffer = nil
                WatchLabelStore.shared.remove(id: old.labelId)
                MealPlanShadow.shared.remove(replaced)
                logWatchTelemetry(kind: .watchAteLabelRemoved, payload: ["planId": .string(replaced)], at: Date())
            }
            let planId = UUID().uuidString
            let text = logPresetLabel(
                preset: preset, portion: portion,
                date: Date().addingTimeInterval(TimeInterval(-minutesAgo * 60)),
                source: "watch", id: id, planId: planId
            )
            Task { [weak self] in
                guard let self = self else { return }
                let offer = await self.makeMealOffer(
                    planId: planId, size: preset.sizeTag, speed: preset.speedTag, minutesAgo: minutesAgo,
                    labelId: id, preset: preset, portion: portion
                )
                DispatchQueue.main.async {
                    self.sendMessage(
                        ["ack": id, "ok": true, "text": text, "meal": offer] as [String: Any], to: app, appName: name
                    )
                }
            }

        case "mealBolus", "mealCarbs":
            // Confirmed on the watch with the 3-second hold. Only the offer Trio made counts:
            // the amounts are Trio's own, never numbers sent by the watch.
            let plan = (dict["plan"] as? String) ?? ""
            guard MealPlanConfig.suggestEnabled, let offer = pendingMealOffer, offer.planId == plan,
                  Date().timeIntervalSince(offer.made) <= 10 * 60
            else {
                sendMessage(["ack": id, "ok": false, "text": "Offer expired. Use Trio."] as [String: Any], to: app, appName: name)
                return
            }
            rememberWatchLog(id)
            pendingMealOffer = nil
            let withBolus = type == "mealBolus" && offer.units > 0
            Task { [weak self] in
                guard let self = self else { return }
                let result = await self.confirmMeal(offer, bolus: withBolus)
                DispatchQueue.main.async {
                    self.sendMessage(["ack": id, "ok": result.ok, "text": result.text] as [String: Any], to: app, appName: name)
                }
            }

        case "bolusCheck":
            // "Is a bolus recommended right now?" Answers with the calculator's amount for no new
            // carbs; nothing is given until the watch confirms with the 3-second hold.
            guard BolusCheckConfig.enabled else {
                sendMessage(["ack": id, "ok": false, "text": "Bolus check is off in Trio"] as [String: Any], to: app, appName: name)
                return
            }
            rememberWatchLog(id)
            Task { [weak self] in
                guard let self = self else { return }
                let check = await self.makeBolusCheck()
                DispatchQueue.main.async {
                    self.sendMessage(["ack": id, "ok": true, "text": check.text, "check": check.reply] as [String: Any], to: app, appName: name)
                }
            }

        case "checkBolus":
            let plan = (dict["plan"] as? String) ?? ""
            guard BolusCheckConfig.enabled, let offer = pendingBolusCheck, offer.id == plan, offer.units > 0,
                  Date().timeIntervalSince(offer.made) <= 10 * 60
            else {
                sendMessage(["ack": id, "ok": false, "text": "Check expired. Check again."] as [String: Any], to: app, appName: name)
                return
            }
            rememberWatchLog(id)
            pendingBolusCheck = nil
            Task { [weak self] in
                guard let self = self else { return }
                let result = await self.giveCheckedBolus(offer)
                DispatchQueue.main.async {
                    self.sendMessage(["ack": id, "ok": result.ok, "text": result.text] as [String: Any], to: app, appName: name)
                }
            }

        case "ateUndo":
            // BACK on the watch's offer screen: the meal is taken back, as long as nothing was
            // entered for it.
            let plan = (dict["plan"] as? String) ?? ""
            rememberWatchLog(id)
            guard let old = pendingMealOffer, old.planId == plan else {
                sendMessage(["ack": id, "ok": true, "text": "Nothing entered"] as [String: Any], to: app, appName: name)
                return
            }
            pendingMealOffer = nil
            WatchLabelStore.shared.remove(id: old.labelId)
            MealPlanShadow.shared.remove(plan)
            logWatchTelemetry(kind: .watchAteLabelRemoved, payload: ["planId": .string(plan)], at: Date())
            sendMessage(["ack": id, "ok": true, "text": "Meal removed"] as [String: Any], to: app, appName: name)

        case "mealCancel":
            rememberWatchLog(id)
            let cancelled = cancelPendingMealPortions(source: "watch")
            sendMessage(
                ["ack": id, "ok": true, "text": cancelled ? "Later carbs cancelled" : "Nothing was pending"] as [String: Any],
                to: app, appName: name
            )

        case "healthLog":
            let wanted = (dict["name"] as? String) ?? ""
            guard !wanted.isEmpty, HealthLogConfig.buttons.contains(wanted) else {
                sendMessage(["ack": id, "ok": false, "text": "Not in Trio's list"] as [String: Any], to: app, appName: name)
                return
            }
            rememberWatchLog(id)
            logHealth(name: wanted, source: "watch", at: eventDate)
            sendMessage(["ack": id, "ok": true, "text": "Logged: \(wanted)"] as [String: Any], to: app, appName: name)

        case "medLog":
            // Doses from the watch: only items that are in the plan count.
            let known = Set((MedStore.plan?.items ?? []).map(\.id))
            let wanted = ((dict["items"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { known.contains($0) }
            guard !wanted.isEmpty else {
                sendMessage(["ack": id, "ok": false, "text": "Nothing to log"] as [String: Any], to: app, appName: name)
                return
            }
            rememberWatchLog(id)
            logMeds(items: wanted, source: "watch", at: eventDate)
            if let group = dict["group"] as? String, !group.isEmpty {
                MedStore.noteAnswered(group, now: Date())
            }
            sendMessage(["ack": id, "ok": true, "text": "Logged \(wanted.count)"] as [String: Any], to: app, appName: name)

        case "noteat":
            rememberWatchLog(id)
            logDidNotEat(source: "watch", id: id)
            sendMessage(["ack": id, "ok": true, "text": "Logged: didn't eat"] as [String: Any], to: app, appName: name)

        default:
            sendMessage(["ack": id, "ok": false, "text": "Not understood"] as [String: Any], to: app, appName: name)
        }
    }

    /// A health log entry: one telemetry event. A record only.
    func logHealth(name: String, source: String, at date: Date) {
        logWatchTelemetry(kind: .healthLog, payload: ["name": .string(name), "source": .string(source)], at: date)
        if source == "watch" {
            AlertStatusStore.shared.noteActivity("Watch: \(name)")
        }
        debug(.watchManager, "Garmin: health log \(name) (\(source))")
    }

    /// Doses of items in the medication plan: remembered for today (so the reminder for them
    /// stays quiet) and written as one telemetry event each, which is how Z-Score learns of them.
    func logMeds(items: [String], source: String, at date: Date) {
        guard let plan = MedStore.plan else { return }
        let fresh = items.filter { MedStore.takenAt($0, on: date) == nil }
        MedStore.log(items: fresh, at: date)
        for id in fresh {
            guard let item = plan.items.first(where: { $0.id == id }) else { continue }
            logWatchTelemetry(
                kind: .healthLog,
                payload: ["name": .string("Took \(item.name)"), "item": .string(id), "source": .string(source)],
                at: date
            )
        }
        if source == "watch", !fresh.isEmpty {
            AlertStatusStore.shared.noteActivity("Watch: logged \(fresh.count) medication\(fresh.count == 1 ? "" : "s")")
        }
    }

    /// The medication reminder for the watch: the group, and the items still to take.
    func sendMedsPrompt(group: MedPlanGroup, remaining: [MedPlanItem], id: String) -> Bool {
        let apps = companionApps
        guard !apps.isEmpty else { return false }
        let msg: [String: Any] = [
            "type": "alert",
            "kind": "meds",
            "level": 1,
            "vibe": WatchVibeConfig.pattern(level: 1),
            "text": group.name,
            "id": id,
            "ts": Int(Date().timeIntervalSince1970),
            "group": group.id,
            "items": remaining.map { ["id": $0.id, "name": $0.name, "dose": $0.dose ?? ""] },
            "hours": MedStore.snoozeHours(now: Date())
        ]
        for app in apps {
            connectIQ?.sendMessage(msg, to: app, progress: { _, _ in }, completion: { _ in })
        }
        return true
    }

    private func rememberWatchLog(_ id: String) {
        guard !id.isEmpty else { return }
        handledWatchLogIDs.append(id)
        if handledWatchLogIDs.count > 50 {
            handledWatchLogIDs.removeFirst(handledWatchLogIDs.count - 50)
        }
    }

    /// Saves rescue carbs exactly as the phone's Rescue sheet does: flagged
    /// `isRescueCarbs`, which keeps them out of oref's carb data, so they are
    /// neither counted nor dosed for.
    func storeRescueCarbs(grams: Int, at date: Date, source: String) async -> Bool {
        await storeRescueCarbs(grams: grams, at: date, source: source, presetName: nil)
    }

    /// The same with the name of a rescue preset (a starred one picked on the watch).
    func storeRescueCarbs(grams: Int, at date: Date, source: String, presetName: String?) async -> Bool {
        guard let carbsStorage = serviceResolver.resolve(CarbsStorage.self) else {
            debug(.watchManager, "Garmin: Trio Log rescue not saved - carbs storage unavailable")
            return false
        }
        let entry = CarbsEntry(
            id: UUID().uuidString,
            createdAt: date,
            actualDate: date,
            carbs: Decimal(grams),
            fat: nil,
            protein: nil,
            note: "Rescue (\(source))",
            enteredBy: CarbsEntry.rescueCarbs,
            isFPU: false,
            fpuID: nil,
            isRescueCarbs: true,
            rescuePresetName: presetName,
            tagIDs: nil
        )
        do {
            try await carbsStorage.storeCarbs([entry], areFetchedFromRemote: false)
        } catch {
            debug(.watchManager, "Garmin: Trio Log rescue not saved - \(error.localizedDescription)")
            return false
        }
        logWatchTelemetry(
            kind: .rescueCarbsLogged,
            payload: [
                "carbs": .double(Double(grams)),
                "presetName": presetName.map { AlgorithmTelemetryJSONValue.string($0) } ?? .null,
                "custom": .bool(presetName == nil),
                "source": .string(source)
            ],
            at: date
        )
        // Logging a rescue acknowledges a low alert in progress.
        Foundation.NotificationCenter.default.post(name: .trioRescueCarbsLogged, object: nil)
        if source == "watch" {
            AlertStatusStore.shared.noteActivity("Watch: rescue \(grams) g" + (presetName.map { " (\($0))" } ?? ""))
        }
        return true
    }

    /// Writes one telemetry event for a watch log, with the latest glucose for context.
    private func logWatchTelemetry(
        kind: AlgorithmTelemetryEventKind,
        payload: [String: AlgorithmTelemetryJSONValue],
        at date: Date
    ) {
        var payload = payload
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        ctx.performAndWait {
            let req = GlucoseStored.fetchRequest()
            req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            req.fetchLimit = 1
            if let latest = (try? ctx.fetch(req))?.first {
                payload["bgAtLog"] = .double(Double(latest.glucose))
            }
        }
        serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: kind,
            timestamp: date,
            windowId: nil,
            payload: payload
        ))
    }

    /// The watch's saved meals: starred first (most used on top), then the other meals eaten in
    /// the last 7 days, newest first. At most the number the watch takes.
    static func watchMeals() -> [MealPreset] {
        let starred = MealPresetStore.shared.starred
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let recent = MealPresetStore.shared.presets
            .filter { !$0.starred && ($0.useLog?.last?.date ?? .distantPast) >= weekAgo }
            .sorted { ($0.useLog?.last?.date ?? .distantPast) > ($1.useLog?.last?.date ?? .distantPast) }
        return Array((starred + recent).prefix(MealPresetConfig.maxStarred))
    }

    /// Sends the current watch state to one app (the Trio Log status screen).
    private func sendCurrentState(to app: IQApp) {
        Task { [weak self] in
            guard let self = self else { return }
            guard let states = try? await self.setupGarminWatchState(triggeredBy: "TrioLog"),
                  let data = try? JSONEncoder().encode(states),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [])
            else { return }
            DispatchQueue.main.async {
                self.sendMessage(json, to: app, appName: BaseGarminManager.companionName)
                // With the numbers goes how the watch should confirm, and the slow-meal carbs
                // still to come (the watch shows "Cancel later carbs" only when there are some).
                let pending = MealPlanShadow.shared.pending()
                // Starred meal presets, most used first: [short id, name, what it enters]. Empty
                // when presets are switched off, which takes them off the watch.
                let meals: [[String]] = MealPresetConfig.enabled
                    ? BaseGarminManager.watchMeals().map { preset -> [String] in
                        let split = MealPlanPolicy.split(preset: preset, portion: "usual", MealPlanConfig.current)
                        let later = Int(split.later.reduce(0) { $0 + $1.grams }.rounded())
                        var detail = "\(Int(split.now)) g" + (later > 0 ? " now, \(later) g later" : "")
                        if preset.allStrategies.count > 1 { detail += " · " + preset.currentLetter }
                        return [preset.shortId, String(preset.name.prefix(22)), detail]
                    }
                    : []
                // Starred rescue presets, in the order of the settings list: [short id, name, grams, "fast" or ""].
                // The watch puts the fast ones first when glucose is under 80, the others first when it is not.
                let rescues: [[String]] = self.settingsManager.settings.rescuePresets.filter(\.onWatch).prefix(8).map { preset -> [String] in
                    [String(preset.id.uuidString.prefix(8)), String(preset.name.prefix(22)), "\(NSDecimalNumber(decimal: preset.carbs).intValue) g", preset.isFast ? "fast" : ""]
                }
                let cfg: [String: Any] = [
                    "confirm": WatchConfirmConfig.message,
                    "later": pending.live > 0 ? Int(pending.grams.rounded()) : 0,
                    "meals": meals,
                    "rescues": rescues
                ]
                // Only when it changed, or every ten minutes, to keep the link quiet.
                let stamp = "\(WatchConfirmConfig.message) \(cfg["later"] ?? 0) \(meals) \(rescues)"
                if stamp != self.lastWatchCfg || Date().timeIntervalSince(self.lastWatchCfgAt) > 600 {
                    self.lastWatchCfg = stamp
                    self.lastWatchCfgAt = Date()
                    self.sendMessage(["cfg": cfg] as [String: Any], to: app, appName: BaseGarminManager.companionName)
                }
            }
        }
    }
}

/// How anything that enters carbs or insulin is confirmed on the Trio Log watch app:
/// holding START for a number of seconds, or pressing it two or three times.
enum WatchConfirmConfig {
    static let modeKey = "WatchConfirm.mode"
    static let holdTenthsKey = "WatchConfirm.holdTenths"
    static let modeDefault = "hold"
    static let holdTenthsDefault = 30

    static var mode: String {
        let saved = UserDefaults.standard.string(forKey: modeKey) ?? modeDefault
        return ["hold", "tap2", "tap3"].contains(saved) ? saved : modeDefault
    }

    static var holdTenths: Int {
        min(max(UserDefaults.standard.object(forKey: holdTenthsKey) as? Int ?? holdTenthsDefault, 10), 50)
    }

    /// ["hold", tenths of a second] or ["tap", presses]
    static var message: [Any] {
        switch mode {
        case "tap2": return ["tap", 2]
        case "tap3": return ["tap", 3]
        default: return ["hold", holdTenths]
        }
    }
}


// MARK: - Alert test for the Trio Log watch app

/// Last result of an alert test, shown on the Garmin settings screen.
final class WatchAlertTestStatus: ObservableObject {
    static let shared = WatchAlertTestStatus()
    @Published private(set) var text: String = "No test sent yet"

    func set(_ newText: String) {
        DispatchQueue.main.async { self.text = newText }
    }

    static func clock() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }
}

// MARK: - Bolus check from the watch (behind its own switch)

/// Settings for "Bolus check" on the watch. Off unless switched on.
enum BolusCheckConfig {
    static let enabledKey = "BolusCheck.enabled"
    static let gapMinutesKey = "BolusCheck.gapMinutes"
    static let floorKey = "BolusCheck.floor"
    static let lastGivenKey = "BolusCheck.lastGiven"
    static let gapMinutesDefault = 10
    static let floorDefault = 85

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var gapMinutes: Int {
        min(max(UserDefaults.standard.object(forKey: gapMinutesKey) as? Int ?? gapMinutesDefault, 0), 60)
    }

    static var floor: Int {
        min(max(UserDefaults.standard.object(forKey: floorKey) as? Int ?? floorDefault, 70), 150)
    }
}

/// What Trio recommended at one bolus check. Kept on the phone; the watch sends back only the id.
struct BolusCheckOffer {
    let id: String
    let units: Double
    let made: Date
}

extension BaseGarminManager {
    /// The bolus calculator's recommendation with no new carbs: what the bolus screen shows when
    /// it is opened and nothing is typed. Refused on old data, under the floor, and too soon
    /// after the last bolus given this way.
    func makeBolusCheck() async -> (text: String, reply: [String: Any]) {
        let now = Date()
        var reply: [String: Any] = ["plan": "", "units": 0.0]
        func refuse(_ why: String) -> (text: String, reply: [String: Any]) {
            pendingBolusCheck = nil
            reply["why"] = why
            logBolusCheck(units: 0, given: false, note: why, bg: reply["bg"] as? Double)
            return (why, reply)
        }

        // The latest reading and how old it is.
        var glucose: Double?
        var readingDate: Date?
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        ctx.performAndWait {
            let req = GlucoseStored.fetchRequest()
            req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            req.fetchLimit = 1
            if let latest = (try? ctx.fetch(req))?.first {
                glucose = Double(latest.glucose)
                readingDate = latest.date
            }
        }
        guard let bg = glucose, let readAt = readingDate, now.timeIntervalSince(readAt) <= 10 * 60 else {
            return refuse("No reading in the last 10 min")
        }
        reply["bg"] = bg
        guard now.timeIntervalSince(apsManager.lastLoopDate) <= 15 * 60 else {
            return refuse("Loop has not run for 15 min")
        }
        guard bg >= Double(BolusCheckConfig.floor) else {
            return refuse("Glucose under \(BolusCheckConfig.floor)")
        }
        let last = UserDefaults.standard.double(forKey: BolusCheckConfig.lastGivenKey)
        let wait = Double(BolusCheckConfig.gapMinutes) * 60 - (now.timeIntervalSince1970 - last)
        guard last <= 0 || wait <= 0 else {
            return refuse("Wait \(Int((wait / 60).rounded(.up))) min after the last one")
        }
        guard let calculator = serviceResolver.resolve(BolusCalculationManager.self) else {
            return refuse("Trio could not calculate")
        }

        // The same steps as the bolus screen: a forecast with no new carbs, then the calculator.
        let forecast = await apsManager.simulateDetermineBasal(
            simulatedCarbsAmount: 0,
            simulatedBolusAmount: 0,
            simulatedCarbsDate: now
        )
        let result = await calculator.handleBolusCalculation(
            carbs: 0,
            useFattyMealCorrection: false,
            useSuperBolus: false,
            lastLoopDate: apsManager.lastLoopDate,
            minPredBG: forecast?.minPredBGFromReason,
            simulatedCOB: nil,
            isBackdated: false
        )
        // Bolus check subtracts insulin that is still waiting for a meal (unified meal plan).
        let stillWaiting = Decimal(PlanStore.shared.waitingUnits)
        let units = max(0, NSDecimalNumber(decimal: apsManager.roundBolus(amount: max(0, result.insulinCalculated - stillWaiting))).doubleValue)
        let iob = -NSDecimalNumber(decimal: result.iobInsulinReduction).doubleValue
        let cob = NSDecimalNumber(decimal: result.wholeCob).doubleValue
        reply["iob"] = (iob * 100).rounded() / 100
        reply["cob"] = cob.rounded()
        reply["units"] = units
        guard units > 0 else {
            pendingBolusCheck = nil
            logBolusCheck(units: 0, given: false, note: "nothing recommended", bg: bg, iob: iob, cob: cob)
            return ("Nothing recommended", reply)
        }
        let id = UUID().uuidString
        pendingBolusCheck = BolusCheckOffer(id: id, units: units, made: now)
        reply["plan"] = id
        logBolusCheck(units: units, given: false, note: "offered", bg: bg, iob: iob, cob: cob)
        return ("Recommended \(units) U", reply)
    }

    /// Gives the amount Trio offered at the check.
    func giveCheckedBolus(_ offer: BolusCheckOffer) async -> (ok: Bool, text: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: BolusCheckConfig.lastGivenKey)
        let outcome: (Bool, String) = await withCheckedContinuation { continuation in
            Task {
                var answered = false
                await self.apsManager.enactBolus(amount: offer.units, isSMB: false) { success, message in
                    guard !answered else { return }
                    answered = true
                    continuation.resume(returning: (success, message))
                }
            }
        }
        logBolusCheck(units: offer.units, given: outcome.0, note: outcome.0 ? "given" : "failed: \(outcome.1)", bg: nil)
        AlertStatusStore.shared.noteActivity("Watch: bolus check, \(offer.units) U \(outcome.0 ? "given" : "failed")")
        return outcome.0 ? (true, "Bolus \(offer.units) U") : (false, "Bolus failed: \(outcome.1)")
    }

    private func logBolusCheck(units: Double, given: Bool, note: String, bg: Double?, iob: Double? = nil, cob: Double? = nil) {
        var payload: [String: AlgorithmTelemetryJSONValue] = [
            "units": .double(units),
            "given": .bool(given),
            "note": .string(note),
            "source": .string("watch")
        ]
        if let bg { payload["bg"] = .double(bg) }
        if let iob { payload["iob"] = .double(iob) }
        if let cob { payload["cob"] = .double(cob) }
        serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .watchBolusCheck,
            timestamp: Date(),
            windowId: nil,
            payload: payload
        ))
    }
}

// MARK: - Meal label to carbs and bolus (stages 2 and 3, each behind its own switch)

/// What Trio offered for one Ate label. Kept on the phone; the watch only sends back the plan id.
struct MealOffer {
    let planId: String
    let size: String
    let speed: String
    let carbsNow: Double
    let carbsLater: Double
    let units: Double
    let made: Date
    /// When the meal was eaten (now, or up to an hour back): the time on the carb entry.
    let mealDate: Date
    /// The id of the label on Trio's chart, so the label can be taken back if the meal is changed.
    let labelId: String
    /// From a meal preset: its id and the name to put on the carb entry.
    var presetId: String?
    var presetName: String?
}

extension BaseGarminManager {
    /// Carbs for the label and the bolus the calculator recommends for the carbs counted now,
    /// worked out the way the bolus screen does it: a forecast with those carbs at the meal's
    /// time gives the lowest predicted glucose and, for a meal eaten earlier, the carbs still
    /// on board; the calculator then doses for what is left, not for the full amount.
    func makeMealOffer(
        planId: String,
        size: String,
        speed: String,
        minutesAgo: Int,
        labelId: String,
        preset: MealPreset? = nil,
        portion: String = "usual"
    ) async -> [String: Any] {
        // Unified meal plan: a size picked on the watch is entered as typed, all now, with nothing added
        // (the older slow split added 50% to the later half). A saved meal keeps its own later carbs.
        let split = preset.map { MealPlanPolicy.split(preset: $0, portion: portion, MealPlanConfig.current) }
            ?? MealPlanPolicy.split(size: size, speed: PlanConfig.enabled ? "normal" : speed, MealPlanConfig.current)
        let later = split.later.reduce(0.0) { $0 + $1.grams }
        let made = Date()
        let mealDate = made.addingTimeInterval(TimeInterval(-minutesAgo * 60))
        let backdated = minutesAgo > 0
        var units = 0.0
        if let calculator = serviceResolver.resolve(BolusCalculationManager.self) {
            let forecast = await apsManager.simulateDetermineBasal(
                simulatedCarbsAmount: Decimal(split.now),
                simulatedBolusAmount: 0,
                simulatedCarbsDate: mealDate
            )
            var simulatedCOB: Int16?
            if let cob = forecast?.cob {
                simulatedCOB = Int16(truncating: NSDecimalNumber(decimal: cob))
            }
            // A meal eaten earlier needs the forecast: without it no bolus is offered.
            if !backdated || simulatedCOB != nil {
                let result = await calculator.handleBolusCalculation(
                    carbs: Decimal(split.now),
                    useFattyMealCorrection: false,
                    useSuperBolus: false,
                    lastLoopDate: apsManager.lastLoopDate,
                    minPredBG: forecast?.minPredBGFromReason,
                    simulatedCOB: simulatedCOB,
                    isBackdated: backdated
                )
                // Rounded to what the pump can deliver and never above the max bolus setting.
                // Unified meal plan: insulin still waiting for an earlier meal is not offered again.
                let waitingUnits = Decimal(PlanStore.shared.waitingUnits)
                units = max(0, NSDecimalNumber(decimal: apsManager.roundBolus(amount: max(0, result.insulinCalculated - waitingUnits))).doubleValue)
            }
        }
        // Unified meal plan: a saved meal's later carbs are always part of the offer; the older
        // switch for entering later portions no longer decides it.
        let autoLater = (PlanConfig.enabled || MealPlanConfig.autoEnabled) && later > 0
        pendingMealOffer = MealOffer(
            planId: planId, size: size, speed: speed, carbsNow: split.now,
            carbsLater: autoLater ? later : 0, units: units, made: made, mealDate: mealDate, labelId: labelId,
            presetId: preset?.id,
            presetName: preset.map { $0.name + (portion == "usual" ? "" : " (\(portion))") }
        )
        var answer: [String: Any] = [
            "plan": planId,
            "carbs": Int(split.now.rounded()),
            "later": autoLater ? Int(later.rounded()) : 0,
            "units": units
        ]
        if let preset {
            // For the watch's dose screen: the name, and when the later carbs begin.
            answer["name"] = String(preset.name.prefix(22))
            answer["used"] = (preset.allStrategies.count > 1 ? preset.currentLetter + " · " : "") + preset.usedText
            if autoLater, let first = split.later.first {
                let formatter = DateFormatter()
                formatter.timeStyle = .short
                answer["from"] = formatter.string(from: mealDate.addingTimeInterval(Double(first.minutes) * 60))
            }
        }
        return answer
    }

    /// The size the record keeps for a preset's portion, so everything that reads labels still works.
    static func presetSize(_ portion: String) -> String {
        portion == "smaller" ? "small" : (portion == "bigger" ? "large" : "medium")
    }

    /// The label for a meal preset: like an Ate label, with the preset and today's portion.
    @discardableResult func logPresetLabel(
        preset: MealPreset,
        portion: String,
        date: Date,
        source: String,
        id: String,
        planId: String
    ) -> String {
        let minutesAgo = max(0, Int((Date().timeIntervalSince(date) / 60).rounded()))
        // The meal's own tags, so the record counts it as what it is (pad Thai: large, slow).
        let speed = preset.speedTag
        logWatchTelemetry(kind: .watchAteLabel, payload: [
            "size": .string(preset.sizeTag),
            "speed": .string(speed),
            "minutesAgo": .double(Double(minutesAgo)),
            "source": .string(source),
            "planId": .string(planId),
            "presetId": .string(preset.id),
            "preset": .string(preset.name),
            "strategy": .string(preset.currentLetter),
            "portion": .string(portion)
        ], at: date)
        WatchLabelStore.shared.add(id: id, date: date, text: String(preset.name.prefix(40)), planId: planId)
        let what = preset.name + (portion == "usual" ? "" : ", \(portion)")
        if source == "watch" {
            AlertStatusStore.shared.noteActivity(minutesAgo > 0 ? "Watch: \(what), \(minutesAgo) min ago" : "Watch: \(what)")
        }
        return minutesAgo > 0 ? "Logged: \(what), \(minutesAgo) min ago" : "Logged: \(what)"
    }

    /// Enters the carbs counted now and, if asked, gives the offered bolus. With stage 3 on,
    /// a slow meal's later portions become real when released.
    func confirmMeal(_ offer: MealOffer, bolus: Bool) async -> (ok: Bool, text: String) {
        guard let carbsStorage = serviceResolver.resolve(CarbsStorage.self) else {
            return (false, "Trio could not save it")
        }
        let now = Date()
        let entry = CarbsEntry(
            id: UUID().uuidString,
            createdAt: now,
            actualDate: offer.mealDate,
            carbs: Decimal(offer.carbsNow),
            fat: nil,
            protein: nil,
            note: offer.presetName ?? "Ate label: \(offer.size), \(offer.speed)",
            enteredBy: CarbsEntry.local,
            isFPU: false,
            fpuID: nil,
            isRescueCarbs: false,
            rescuePresetName: nil,
            tagIDs: nil
        )
        // Unified meal plan: the same rules as the phone. The plan is made BEFORE the carbs are saved,
        // so a bolus that waits switches automatic boluses off before the loop sees the carbs. With no
        // fresh reading the bolus waits (it used to be given blind).
        var planWaitsOnWatch = false
        if PlanConfig.enabled {
            let planSettings = PlanConfig.settings
            let switches = PlanConfig.switches(at: now)
            let preset = offer.presetId.flatMap { MealPresetStore.shared.find($0) }
            let seen = PlanStore.shared.trendNow(planSettings, now: now)
            let why: String? = bolus && offer.units > 0
                ? PlanEngine.waitReason(
                    trend: seen.trend, fresh: seen.fresh, paused: PlanStore.shared.paused,
                    mealSaysWait: preset?.hold == true, on: switches.wait, planSettings
                )
                : nil
            planWaitsOnWatch = why != nil
            let long = preset?.longMeal ?? false
            let gap = Double(preset?.portionMinutes ?? Int(planSettings.defaultGapMinutes))
            let portions = offer.carbsLater >= 1 && switches.later
                ? PlanEngine.portions(
                    later: offer.carbsLater, count: max(1, preset?.portions ?? planSettings.defaultPortions),
                    firstAfterMinutes: Double(preset?.laterStart ?? Int(planSettings.defaultGapMinutes)), gapMinutes: gap,
                    from: offer.mealDate, long: long, planSettings
                )
                : []
            if planWaitsOnWatch || !portions.isEmpty {
                let plan = PlanEngine.makePlan(
                    id: offer.planId, name: offer.presetName ?? "\(offer.size) meal", loggedAt: now, mealAt: offer.mealDate,
                    typedCarbs: offer.carbsNow + offer.carbsLater, nowCarbs: offer.carbsNow, long: long,
                    startBG: seen.fresh ? seen.trend?.bg : nil, bolusUnits: bolus ? offer.units : 0, waits: planWaitsOnWatch,
                    waitWhy: why ?? "", waitedForFall: why?.contains("falling") == true, portions: portions, gapMinutes: gap,
                    switches: switches, planSettings
                )
                PlanStore.shared.add(plan, planSettings)
                serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
                    kind: .plan, timestamp: now, windowId: nil,
                    payload: [
                        "action": .string("logged"), "plan": .string(plan.id), "meal": .string(plan.name),
                        "typedCarbs": .double(plan.typedCarbs), "nowCarbs": .double(plan.nowCarbs),
                        "laterCarbs": .double(plan.laterPlanned), "portions": .double(Double(plan.portions.count)),
                        "long": .bool(plan.long), "bolus": .double(plan.bolusUnits), "waits": .bool(planWaitsOnWatch),
                        "why": .string(why ?? ""), "ateAt": .double(offer.mealDate.timeIntervalSince1970),
                        "arm": .string(switches.arm), "source": .string("watch")
                    ]
                ))
            }
        }
        do {
            try await carbsStorage.storeCarbs([entry], areFetchedFromRemote: false)
        } catch {
            debug(.watchManager, "Garmin: meal carbs not saved - \(error.localizedDescription)")
            // The plan made a moment ago has no carbs behind it: end it.
            if PlanConfig.enabled { PlanStore.shared.mutate { PlanEngine.cancel(&$0, plan: offer.planId, at: Date()) } }
            return (false, "Trio could not save the carbs")
        }
        let live = !PlanConfig.enabled && MealPlanConfig.autoEnabled && offer.carbsLater > 0
        if live { MealPlanShadow.shared.markLive(offer.planId) }
        // How often a preset was used is shown beside its name.
        if let presetId = offer.presetId, let preset = MealPresetStore.shared.find(presetId) {
            MealPresetStore.shared.noteUse(presetId, use: MealUse(
                date: offer.mealDate, strategy: preset.currentLetter, carbsNow: offer.carbsNow, carbsLater: offer.carbsLater,
                units: bolus ? offer.units : 0, source: "watch", ratio: RatioAt.value(offer.mealDate)
            ))
        }
        serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .mealPlanConfirmed,
            timestamp: now,
            windowId: nil,
            payload: [
                "planId": .string(offer.planId),
                "size": .string(offer.size),
                "speed": .string(offer.speed),
                "carbs": .double(offer.carbsNow),
                "units": .double(bolus ? offer.units : 0),
                "offeredUnits": .double(offer.units),
                "bolus": .bool(bolus),
                "laterLive": .bool(live),
                "carbsLater": .double(offer.carbsLater),
                "source": .string("watch"),
                "preset": offer.presetName.map { AlgorithmTelemetryJSONValue.string($0) } ?? .null
            ]
        ))
        let grams = Int(offer.carbsNow.rounded())
        AlertStatusStore.shared.noteActivity(
            bolus ? "Watch: \(grams) g and \(offer.units) U" : "Watch: \(grams) g, no bolus"
        )
        guard bolus else { return (true, "\(grams) g entered, no bolus") }

        // Unified meal plan: the bolus is on the waiting list (made above); nothing is given now.
        if planWaitsOnWatch {
            AlertStatusStore.shared.noteActivity("Watch: \(grams) g, \(offer.units) U waits for the rise")
            return (true, "\(grams) g, \(offer.units) U waits for the rise")
        }

        // Staged hold (2026-12-12): a meal bolus confirmed on the watch waits for the rise by the
        // same rule as on the bolus screen. Only with a reading from the last ten minutes;
        // without one it is given as before.
        if !PlanConfig.enabled, HeldBolusConfig.enabled, HeldBolusConfig.onWatch, offer.units > 0,
           let seen = HeldBolusStore.shared.latest(), Date().timeIntervalSince(seen.at) <= 10 * 60
        {
            let preset = offer.presetId.flatMap { MealPresetStore.shared.find($0) }
            let slow = (preset?.speedTag ?? offer.speed) == "slow"
            let why = HeldBolusConfig.armReason(bg: seen.bg, change15: seen.change15 ?? 0, iob: seen.iob ?? 0, slow: slow)
            let telemetry = serviceResolver.resolve(AlgorithmTelemetryManager.self)
            let meal = offer.presetName ?? offer.size
            if (why != nil && !HeldBolusConfig.offDay()) || preset?.hold == true {
                for event in HeldBolusStore.shared.hold(
                    units: offer.units, startBG: seen.bg, meal: meal, staged: true, slow: slow,
                    why: why ?? "the meal's strategy holds"
                ) {
                    telemetry?.logEvent(event)
                }
                AlertStatusStore.shared.noteActivity("Watch: \(grams) g, \(offer.units) U held until glucose rises")
                return (true, "\(grams) g, \(offer.units) U held for the rise")
            } else if let why {
                telemetry?.logEvent(HeldBolusStore.shared.notHeld(
                    units: offer.units, startBG: seen.bg, meal: meal, why: why, because: "even date (comparison)"
                ))
            }
        }

        let outcome: (Bool, String) = await withCheckedContinuation { continuation in
            Task {
                var answered = false
                await self.apsManager.enactBolus(amount: offer.units, isSMB: false) { success, message in
                    guard !answered else { return }
                    answered = true
                    continuation.resume(returning: (success, message))
                }
            }
        }
        debug(.watchManager, "Garmin: meal bolus \(offer.units) U from the watch: \(outcome.0 ? "sent" : "failed")")
        return outcome.0
            ? (true, "\(grams) g, bolus \(offer.units) U")
            : (false, "Carbs entered. Bolus failed: \(outcome.1)")
    }

    /// Stage 3: called by the meal plan when a later portion of a confirmed slow meal is released.
    /// Enters it as ordinary carbs; the loop then doses for it as for any carbs.
    func enterMealPortion(planId: String, number: Int, of count: Int, grams: Double, pendingAfter: Double) {
        guard MealPlanConfig.autoEnabled, settingsManager.settings.closedLoop else { return }
        Task { [weak self] in
            guard let self = self, let carbsStorage = self.serviceResolver.resolve(CarbsStorage.self) else { return }
            let now = Date()
            let entry = CarbsEntry(
                id: UUID().uuidString,
                createdAt: now,
                actualDate: now,
                carbs: Decimal(grams),
                fat: nil,
                protein: nil,
                note: "Slow meal: later portion \(number) of \(count)",
                enteredBy: CarbsEntry.local,
                isFPU: false,
                fpuID: nil,
                isRescueCarbs: false,
                rescuePresetName: nil,
                tagIDs: nil
            )
            do {
                try await carbsStorage.storeCarbs([entry], areFetchedFromRemote: false)
            } catch {
                debug(.watchManager, "Garmin: later portion not saved - \(error.localizedDescription)")
                return
            }
            let amount = grams == grams.rounded() ? "\(Int(grams))" : String(format: "%.1f", grams)
            let rest = pendingAfter > 0 ? "\(Int(pendingAfter.rounded())) g still to come" : "that was the last"
            let text = "Slow meal: \(amount) g entered, \(rest)"
            AlertStatusStore.shared.noteActivity(text)
            guard MealPlanConfig.portionNotice else { return }
            DispatchQueue.main.async {
                _ = self.sendAlert(kind: "meal", level: 1, text: text, id: UUID().uuidString)
                self.serviceResolver.resolve(UserNotificationsManager.self)?.postMealPortionNotice(text)
            }
        }
    }

    /// Cancels the later portions still to come. True if there were any.
    /// Gives a held meal bolus now that glucose is rising above its line. `units` is already the
    /// lesser of what he approved and what is needed now; the pump's maximum bolus still applies.
    /// Not given with the loop open or the switch off.
    func giveHeldBolus(_ held: HeldBolusStore.Held, units: Double) {
        guard HeldBolusConfig.enabled, settingsManager.settings.closedLoop, units > 0 else {
            logHeldBolus(held, action: "dropped", note: "loop open or switched off")
            return
        }
        let limit = held.part == "second" ? held.second : held.first
        let amount = min(units, limit > 0 ? limit : held.units, Double(truncating: settingsManager.pumpSettings.maxBolus as NSNumber))
        let which = held.part == "first" ? " (first part)" : (held.part == "second" ? " (second part)" : "")
        Task {
            var answered = false
            await self.apsManager.enactBolus(amount: amount, isSMB: false) { success, message in
                guard !answered else { return }
                answered = true
                let shown = String(format: "%.2f", amount)
                let text = success
                    ? "Held bolus\(which): \(shown) U given, glucose rising"
                    : "Held bolus NOT given: \(message)"
                self.logHeldBolus(held, action: success ? "given" : "failed", note: success ? "" : message, units: amount)
                AlertStatusStore.shared.noteActivity(text)
                // A dose he already approved is given quietly unless he asked to be told.
                // One that failed is always said: insulin he was counting on did not go.
                guard !success || HeldBolusConfig.notice else { return }
                DispatchQueue.main.async {
                    _ = self.sendAlert(kind: "meal", level: 1, text: text, id: UUID().uuidString)
                    self.serviceResolver.resolve(UserNotificationsManager.self)?.postHeldBolusNotice(text)
                }
            }
        }
    }

    private func logHeldBolus(_ held: HeldBolusStore.Held, action: String, note: String, units: Double? = nil) {
        serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .heldBolus, timestamp: Date(), windowId: nil,
            payload: [
                "id": .string(held.id), "action": .string(action), "units": .double(held.units),
                "given": units.map { AlgorithmTelemetryJSONValue.double($0) } ?? .null, "note": .string(note), "meal": .string(held.meal),
                "part": .string(held.part), "staged": .bool(true)
            ]
        ))
    }

    /// Cancels a held meal bolus by hand. Nothing is given.
    @discardableResult func cancelHeldBolus(source: String) -> Bool {
        guard let event = HeldBolusStore.shared.cancel(source: source) else { return false }
        serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(event)
        return true
    }

    @discardableResult func cancelPendingMealPortions(source: String) -> Bool {
        guard let event = MealPlanShadow.shared.cancelPending(source: source) else { return false }
        serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(event)
        AlertStatusStore.shared.noteActivity("Later meal carbs cancelled")
        return true
    }
}

/// How the Trio Log watch app buzzes for an alert: the same number of buzzes at one strength
/// for every level, each buzz longer as the level goes up. Sent with each alert; a watch app
/// that does not know the field uses its own pattern.
enum WatchVibeConfig {
    static let countKey = "WatchVibe.count"
    static let strengthKey = "WatchVibe.strength"
    static let shortKey = "WatchVibe.shortMs"
    static let mediumKey = "WatchVibe.mediumMs"
    static let longKey = "WatchVibe.longMs"

    static let countDefault = 5
    static let strengthDefault = 100
    static let shortDefault = 200
    static let mediumDefault = 500
    static let longDefault = 900

    private static func read(_ key: String, _ fallback: Int, _ low: Int, _ high: Int) -> Int {
        min(max(UserDefaults.standard.object(forKey: key) as? Int ?? fallback, low), high)
    }

    /// [buzzes, strength in percent, milliseconds per buzz]
    static func pattern(level: Int) -> [Int] {
        let length: Int
        switch level {
        case ...1: length = read(shortKey, shortDefault, 100, 1500)
        case 2: length = read(mediumKey, mediumDefault, 100, 1500)
        default: length = read(longKey, longDefault, 100, 1500)
        }
        return [read(countKey, countDefault, 1, 10), read(strengthKey, strengthDefault, 10, 100), length]
    }
}

extension BaseGarminManager {
    /// Sends a test alert to the Trio Log watch app. Display only: used to find out
    /// how alerts behave on the watch with the app open and closed.
    static let allowedMinutesAgo: Set<Int> = [0, 15, 30, 45, 60]

    @discardableResult func logMealLabel(size: String, speed: String, minutesAgo: Int, source: String, id: String) -> String {
        logMealLabel(
            size: size,
            speed: speed,
            date: Date().addingTimeInterval(TimeInterval(-minutesAgo * 60)),
            source: source,
            id: id
        )
    }

    @discardableResult func logMealLabel(
        size: String,
        speed: String,
        date: Date,
        source: String,
        id: String,
        planId: String?,
        carbs: Double?
    ) -> String {
        let minutesAgo = max(0, Int((Date().timeIntervalSince(date) / 60).rounded()))
        debug(.watchManager, "Garmin: label ate \(size) \(speed), \(minutesAgo) min ago (\(source))")
        var labelPayload: [String: AlgorithmTelemetryJSONValue] = [
            "size": .string(size),
            "speed": .string(speed),
            "minutesAgo": .double(Double(minutesAgo)),
            "source": .string(source)
        ]
        if let planId { labelPayload["planId"] = .string(planId) }
        if let carbs, carbs > 0 { labelPayload["carbs"] = .double(carbs) }
        logWatchTelemetry(kind: .watchAteLabel, payload: labelPayload, at: date)
        WatchLabelStore.shared.add(id: id, date: date, text: "\(size.prefix(1).uppercased()) \(speed)", planId: planId)
        if source == "watch" {
            AlertStatusStore.shared.noteActivity(
                minutesAgo > 0 ? "Watch: ate \(size), \(speed), \(minutesAgo) min ago" : "Watch: ate \(size), \(speed)"
            )
        }
        return minutesAgo > 0
            ? "Logged: ate \(size), \(speed), \(minutesAgo) min ago"
            : "Logged: ate \(size), \(speed)"
    }

    func logDidNotEat(source: String, id: String) {
        debug(.watchManager, "Garmin: label did not eat (\(source))")
        logWatchTelemetry(kind: .watchNotEatLabel, payload: ["source": .string(source)], at: Date())
        WatchLabelStore.shared.add(id: id, date: Date(), text: "no food")
        if source == "watch" {
            AlertStatusStore.shared.noteActivity("Watch: didn't eat")
        }
    }

    func sendAlert(kind: String, level: Int, text: String, id: String) -> Bool {
        let apps = companionApps
        guard !apps.isEmpty else { return false }
        var msg: [String: Any] = [
            "type": "alert",
            "kind": kind,
            "level": min(max(level, 1), 3),
            // A meal notice is news, not an alarm: two light, short buzzes, unlike any glucose alert.
            "vibe": kind == "meal" ? [2, 60, 150] : WatchVibeConfig.pattern(level: level),
            "text": text,
            "id": id,
            "ts": Int(Date().timeIntervalSince1970)
        ]
        // The reading the alert is about goes with it. The watch's own numbers are from the
        // reading before (they are sent after the loop has run), so without this the alert
        // screen showed a glucose and a change that did not match the alert.
        let ctx = CoreDataStack.shared.persistentContainer.viewContext
        ctx.performAndWait {
            let req = GlucoseStored.fetchRequest()
            req.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            req.fetchLimit = 2
            guard let rows = try? ctx.fetch(req), let latest = rows.first, let at = latest.date,
                  Date().timeIntervalSince(at) <= 10 * 60 else { return }
            msg["sgv"] = Int(latest.glucose)
            if let direction = latest.direction { msg["direction"] = direction }
            if rows.count > 1, let before = rows[1].date, at.timeIntervalSince(before) <= 7 * 60 {
                msg["delta"] = Int(latest.glucose) - Int(rows[1].glucose)
            }
        }
        // Sent once, without the retries used for glucose data: a late alert is worse than
        // none, and the phone notification follows by itself if the watch does not answer.
        for app in apps {
            connectIQ?.sendMessage(msg, to: app, progress: { _, _ in }, completion: { result in
                if case .success = result {
                    debug(.watchManager, "Garmin: alert delivered to Trio Log")
                } else {
                    debug(.watchManager, "Garmin: alert NOT delivered to Trio Log (code \(result.rawValue))")
                }
            })
        }
        return true
    }

    func sendTestAlert(level: Int) {
        let lvl = min(max(level, 1), 3)
        let texts = [1: "Test: heads up", 2: "Test: recommend eating", 3: "Test: eat now"]
        let apps = companionApps
        guard !apps.isEmpty else {
            WatchAlertTestStatus.shared.set("No Garmin device registered")
            return
        }
        let msg: [String: Any] = [
            "type": "alert",
            "level": lvl,
            "vibe": WatchVibeConfig.pattern(level: lvl),
            "text": texts[lvl] ?? "Test",
            "id": UUID().uuidString
        ]
        WatchAlertTestStatus.shared.set("Level \(lvl): sending at \(WatchAlertTestStatus.clock())")
        for app in apps {
            connectIQ?.sendMessage(
                msg,
                to: app,
                progress: { _, _ in },
                completion: { result in
                    switch result {
                    case .success:
                        WatchAlertTestStatus.shared
                            .set("Level \(lvl): delivered to the watch at \(WatchAlertTestStatus.clock())")
                    default:
                        WatchAlertTestStatus.shared
                            .set("Level \(lvl): NOT delivered (code \(result.rawValue)) at \(WatchAlertTestStatus.clock())")
                    }
                }
            )
        }
    }
}

// MARK: - Watch labels shown on the main chart

/// One label logged from the Trio Log watch app.
struct WatchLabel: Codable, Identifiable, Equatable {
    let id: String
    let date: Date
    /// Short text for the chart, e.g. "S fast", "L slow", "no food".
    let text: String
    /// The meal plan made for this label, when there is one.
    var planId: String?
}

/// Keeps the last 48 hours of watch labels for the main chart, saved in
/// UserDefaults so they survive an app restart. Display only: telemetry
/// remains the long-term record.
final class WatchLabelStore: ObservableObject {
    static let shared = WatchLabelStore()

    @Published private(set) var labels: [WatchLabel] = []

    private let defaultsKey = "WatchLabelStore.labels"
    private let keepSeconds: TimeInterval = 48 * 3600

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([WatchLabel].self, from: data)
        {
            let cutoff = Date().addingTimeInterval(-keepSeconds)
            labels = saved.filter { $0.date >= cutoff }
        }
    }

    func remove(id: String) {
        guard !id.isEmpty else { return }
        DispatchQueue.main.async {
            let updated = self.labels.filter { $0.id != id }
            self.labels = updated
            if let data = try? JSONEncoder().encode(updated) {
                UserDefaults.standard.set(data, forKey: self.defaultsKey)
            }
        }
    }

    /// Deletes a label by hand (History, Meals): it leaves the chart, its plan is dropped if
    /// nothing of it is being entered, and the record notes the removal so Z-Score ignores it.
    /// Carbs or insulin entered for the meal are separate entries and are not touched.
    func delete(_ label: WatchLabel) {
        remove(id: label.id)
        var payload: [String: AlgorithmTelemetryJSONValue] = ["labelAt": .double(label.date.timeIntervalSince1970)]
        if let plan = label.planId {
            payload["planId"] = .string(plan)
            MealPlanShadow.shared.remove(plan)
        }
        TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .watchAteLabelRemoved,
            timestamp: Date(),
            windowId: nil,
            payload: payload
        ))
    }

    /// Moves a label to the time the meal was really eaten (History, Meals). Only the marker
    /// moves; carbs and insulin are their own entries. The record notes the move so Z-Score
    /// shows the label at its new time.
    func move(_ label: WatchLabel, to date: Date) {
        change(label, date: date, text: nil)
    }

    /// The label being edited in History (set by a tap on the label or on its carb row).
    @Published var editing: WatchLabel?

    /// The label for a carb entry made with it: same moment, within two seconds.
    func label(forCarbsAt date: Date?) -> WatchLabel? {
        guard let date else { return nil }
        return labels.first { abs($0.date.timeIntervalSince(date)) <= 2 }
    }

    /// Changes a label's time, its text (the meal it was), or both.
    func change(_ label: WatchLabel, date: Date, text: String?) {
        let moved = abs(date.timeIntervalSince(label.date)) >= 30
        let newText = text ?? label.text
        guard moved || newText != label.text else { return }
        DispatchQueue.main.async {
            var updated = self.labels.filter { $0.id != label.id }
            updated.append(WatchLabel(id: label.id, date: moved ? date : label.date, text: newText, planId: label.planId))
            self.labels = updated
            if let data = try? JSONEncoder().encode(updated) {
                UserDefaults.standard.set(data, forKey: self.defaultsKey)
            }
        }
        guard moved else { return }
        self.logMove(label, to: date)
    }

    private func logMove(_ label: WatchLabel, to date: Date) {
        var payload: [String: AlgorithmTelemetryJSONValue] = [
            "labelAt": .double(label.date.timeIntervalSince1970),
            "movedTo": .double(date.timeIntervalSince1970)
        ]
        if let plan = label.planId { payload["planId"] = .string(plan) }
        TrioApp.resolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .watchAteLabelMoved,
            timestamp: Date(),
            windowId: nil,
            payload: payload
        ))
    }

    func add(id: String, date: Date, text: String, planId: String? = nil) {
        let label = WatchLabel(id: id.isEmpty ? UUID().uuidString : id, date: date, text: text, planId: planId)
        DispatchQueue.main.async {
            let cutoff = Date().addingTimeInterval(-self.keepSeconds)
            var updated = self.labels.filter { $0.date >= cutoff && $0.id != label.id }
            updated.append(label)
            self.labels = updated
            if let data = try? JSONEncoder().encode(updated) {
                UserDefaults.standard.set(data, forKey: self.defaultsKey)
            }
        }
    }
}

// MARK: - Extras for the Trio Log watch app: overrides, pod flag, glucose history

extension BaseGarminManager {
    /// True from the moment the pod's own beeps start (its expiry reminder, or a low reservoir),
    /// and from noon before a night in which the pod reaches its hard stop.
    func podChangeDue() -> Bool {
        if PodAlertInfo.podBeeping(expiresAt: apsManager.pumpExpiresAtDate.value) { return true }
        guard let plan = PodChangePolicy.plan(expiresAt: apsManager.pumpExpiresAtDate.value, night: NightConfig.current)
        else { return false }
        return plan.isDue(at: Date())
    }

    /// Glucose for the last 3 hours in 5-minute slots, oldest first; 0 where there is no reading.
    func recentGlucoseSlots() async -> [Int] {
        let context = CoreDataStack.shared.newTaskContext()
        let now = Date()
        return await context.perform {
            let request = GlucoseStored.fetchRequest()
            request.predicate = NSPredicate(format: "date >= %@", now.addingTimeInterval(-185 * 60) as NSDate)
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            let rows = (try? context.fetch(request)) ?? []
            var slots = [Int](repeating: 0, count: 36)
            for row in rows {
                guard let date = row.date else { continue }
                let minutesAgo = now.timeIntervalSince(date) / 60
                let index = 35 - Int((minutesAgo / 5).rounded())
                if index >= 0, index < 36 {
                    slots[index] = Int(row.glucose)
                }
            }
            return slots
        }
    }

    /// The override presets that exist in Trio, for the watch's list.
    func overridePresetList() async -> [[String: Any]] {
        guard let storage = serviceResolver.resolve(OverrideStorage.self),
              let ids = try? await storage.fetchForOverridePresets()
        else { return [] }
        let context = CoreDataStack.shared.newTaskContext()
        return await context.perform {
            var list: [[String: Any]] = []
            for id in ids {
                guard let preset = try? context.existingObject(with: id) as? OverrideStored else { continue }
                let name = (preset.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                var entry: [String: Any] = [
                    "name": name,
                    "pct": Int(preset.percentage.rounded()),
                    "on": preset.enabled,
                    "minutes": preset.indefinite ? 0 : (preset.duration?.intValue ?? 0)
                ]
                if let target = preset.target?.intValue, target > 0 {
                    entry["target"] = target
                }
                list.append(entry)
            }
            return list
        }
    }

    /// Name of the override that is running now, or "" when none is.
    func activeOverrideName() async -> String {
        guard let storage = serviceResolver.resolve(OverrideStorage.self),
              let activeID = try? await storage.fetchLatestActiveOverride()
        else { return "" }
        let context = CoreDataStack.shared.newTaskContext()
        return await context.perform {
            guard let active = try? context.existingObject(with: activeID) as? OverrideStored, active.enabled else { return "" }
            let name = (active.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Override" : name
        }
    }

    /// The running override when it has no end time: its name and when it started.
    func openEndedOverride() async -> (name: String, started: Date)? {
        guard let storage = serviceResolver.resolve(OverrideStorage.self),
              let activeID = (try? await storage.fetchLatestActiveOverride()) ?? nil
        else { return nil }
        let context = CoreDataStack.shared.newTaskContext()
        return await context.perform {
            guard let active = try? context.existingObject(with: activeID) as? OverrideStored,
                  active.enabled, active.indefinite, let started = active.date
            else { return nil }
            let name = (active.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (name: name.isEmpty ? "Override" : name, started: started)
        }
    }

    /// Starts an existing preset, stopping any override that is running. Same steps as the
    /// Apple Watch path in `AppleWatchManager.handleActivateOverride`.
    func startOverridePreset(named presetName: String) async -> (Bool, String) {
        guard let storage = serviceResolver.resolve(OverrideStorage.self),
              let presetIDs = try? await storage.fetchForOverridePresets()
        else { return (false, "Trio could not load overrides") }
        let activeID = (try? await storage.fetchLatestActiveOverride()) ?? nil
        let context = CoreDataStack.shared.newTaskContext()

        let result: (Bool, String) = await context.perform {
            var match: OverrideStored?
            for id in presetIDs {
                guard let preset = try? context.existingObject(with: id) as? OverrideStored else { continue }
                if preset.name?.trimmingCharacters(in: .whitespacesAndNewlines) == presetName {
                    match = preset
                    break
                }
            }
            guard let presetToStart = match else {
                return (false, "Preset not found")
            }
            if let activeID, let active = try? context.existingObject(with: activeID) as? OverrideStored {
                active.enabled = false
            }
            presetToStart.enabled = true
            presetToStart.date = Date()
            do {
                guard context.hasChanges else { return (false, "Nothing changed") }
                try context.save()
                return (true, "Started \(presetName)")
            } catch {
                return (false, "Trio could not start it")
            }
        }
        if result.0 {
            Foundation.NotificationCenter.default.post(name: .didUpdateOverrideConfiguration, object: nil)
            logWatchOverride(action: "start", name: presetName)
            AlertStatusStore.shared.noteActivity("Watch: started override \(presetName)")
        }
        debug(.watchManager, "Garmin: Trio Log override start \"\(presetName)\": \(result.1)")
        return result
    }

    /// Stops the override that is running. Same steps as `AppleWatchManager.handleCancelOverride`.
    func cancelActiveOverride() async -> (Bool, String) {
        guard let storage = serviceResolver.resolve(OverrideStorage.self) else {
            return (false, "Trio could not load overrides")
        }
        guard let activeID = (try? await storage.fetchLatestActiveOverride()) ?? nil else {
            return (false, "No override is running")
        }
        let context = CoreDataStack.shared.newTaskContext()
        let result: (Bool, String) = await context.perform {
            guard let active = try? context.existingObject(with: activeID) as? OverrideStored else {
                return (false, "No override is running")
            }
            active.enabled = false
            do {
                guard context.hasChanges else { return (false, "No override is running") }
                try context.save()
                return (true, "Override stopped")
            } catch {
                return (false, "Trio could not stop it")
            }
        }
        if result.0 {
            Foundation.NotificationCenter.default.post(name: .didUpdateOverrideConfiguration, object: nil)
            logWatchOverride(action: "cancel", name: "")
            AlertStatusStore.shared.noteActivity("Watch: cancelled override")
        }
        debug(.watchManager, "Garmin: Trio Log override stop: \(result.1)")
        return result
    }

    /// Notes that the request came from the watch. The start or cancel itself is logged by
    /// the telemetry manager's own override tracking, so this uses a separate kind.
    private func logWatchOverride(action: String, name: String) {
        serviceResolver.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .watchOverrideRequest,
            timestamp: Date(),
            windowId: nil,
            payload: ["action": .string(action), "name": .string(name), "source": .string("watch")]
        ))
    }
}
