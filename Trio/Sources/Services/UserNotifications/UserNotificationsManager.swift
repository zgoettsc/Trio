import AudioToolbox
import Combine
import CoreData
import Foundation
import LoopKit
import SwiftUI
import Swinject
import UIKit
import UserNotifications

protocol UserNotificationsManager {
    /// Tells the phone that a later portion of a slow meal was entered as carbs.
    func postMealPortionNotice(_ text: String)
    /// A held meal bolus was given, or could not be.
    func postHeldBolusNotice(_ text: String)
    func getNotificationSettings(completionHandler: @escaping (UNNotificationSettings) -> Void)
    func requestNotificationPermissions(completion: @escaping (Bool) -> Void)
    @MainActor func applySnooze(for duration: TimeInterval) async
    /// Quiets high alerts only, for exactly `duration`. Low alerts are not affected.
    /// A duration of 0 ends the quiet period. `step` is the rise that still alerts
    /// during this snooze: nil uses the setting, 0 switches step alerts off for this snooze.
    @MainActor func applyHighSnooze(for duration: TimeInterval, step: Int?) async
    /// Until when high alerts are quiet (in the past when they are not).
    var highAlertQuietUntil: Date { get }
    /// True while a low is in progress under the three-level low alerts.
    var lowAlertActive: Bool { get }
    /// The level (1 to 3) of the low in progress, 0 when there is none.
    var lowAlertLevel: Int { get }
    /// True only while a low alert rests on a real reading, not a projection.
    /// This, not the level, is what holds a meal bolus.
    var lowHoldWorthy: Bool { get }
    /// Marks the current low as acknowledged and starts the hold-off. `holdMinutes` nil uses the
    /// setting; it is capped at 30 minutes. A further fall still alerts.
    @MainActor func acknowledgeLow(holdMinutes: Int?, source: String) async
    /// The Trio Log watch app showed the alert with this id: the phone notification is not needed.
    func watchSawAlert(id: String)
    /// Current alert status and settings, for the watch app's alerts page.
    func alertSnapshot() -> [String: Any]
    /// Changes alert settings from the watch. Unknown keys and out-of-range values are ignored.
    func applyAlertSettings(_ values: [String: Any])
}

enum GlucoseSourceKey: String {
    case transmitterBattery
    case nightscoutPing
    case description
}

enum NotificationAction: String {
    static let key = "action"

    case snooze
    case pumpConfig
    /// Opens the treatment screen, where a meal can be labelled by size and speed.
    case ate
    case none
}

protocol BolusFailureObserver {
    func bolusDidFail()
}

protocol alertMessageNotificationObserver {
    func alertMessageNotification(_ message: MessageContent)
}

protocol pumpNotificationObserver {
    func pumpNotification(alert: AlertEntry)
    func pumpRemoveNotification()
}

// MARK: - SnoozeObserver Protocol

protocol SnoozeObserver {
    @MainActor func snoozeDidChange(_ untilDate: Date)
}

final class BaseUserNotificationsManager: NSObject, UserNotificationsManager, Injectable {
    enum Identifier: String {
        case glucoseNotification = "Trio.glucoseNotification"
        case carbsRequiredNotification = "Trio.carbsRequiredNotification"
        case noLoopFirstNotification = "Trio.noLoopFirstNotification"
        case noLoopSecondNotification = "Trio.noLoopSecondNotification"
        case bolusFailedNotification = "Trio.bolusFailedNotification"
        case pumpNotification = "Trio.pumpNotification"
        case alertMessageNotification = "Trio.alertMessageNotification"
    }

    @Injected() var alertPermissionsChecker: AlertPermissionsChecker!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var apsManager: APSManager!
    @Injected() private var router: Router!

    @Injected(as: FetchGlucoseManager.self) private var sourceInfoProvider: SourceInfoProvider!

    @Persisted(key: "UserNotificationsManager.snoozeUntilDate") private var snoozeUntilDate: Date = .distantPast
    // The glucose notification observers below (Core Data saves and the storage publisher) can fire for the same
    // reading, so we persist the last alert token to avoid enqueueing identical high/low notifications multiple times.
    @Persisted(key: "UserNotificationsManager.lastGlucoseAlertToken") private var lastGlucoseAlertToken: String = ""
    // One high is one episode: see HighAlertPolicy at the end of this file.
    @Persisted(key: "UserNotificationsManager.highAlertState") private var highAlertState = HighAlertState()
    // One low is one episode too: see LowAlertPolicy at the end of this file.
    @Persisted(key: "UserNotificationsManager.lowAlertState") private var lowAlertState = LowAlertState()
    @Persisted(key: "UserNotificationsManager.riseCheckLastAsk") private var riseCheckLastAsk: Date = .distantPast
    /// When rescue carbs were last logged, from any source.
    @Persisted(key: "UserNotificationsManager.lastRescueDate") private var lastRescueDate: Date = .distantPast
    private var serviceResolver: Resolver?
    /// Id of the alert last offered to the watch; its phone notification is pending for a few seconds.
    private var pendingWatchAlertID: String?
    /// Identifier of that pending phone notification (differs for the pod reminder).
    private var pendingWatchAlertIdentifier = Identifier.glucoseNotification.rawValue
    private var alertObservers: [NSObjectProtocol] = []

    var highAlertQuietUntil: Date { highAlertState.quietUntil }
    var lowAlertActive: Bool { LowAlertConfig.current.levelsEnabled && lowAlertState.active }
    var lowAlertLevel: Int { lowAlertActive ? lowAlertState.level : 0 }
    /// True only while a low has actually been seen, not merely predicted. This, not the alert
    /// level, decides whether meal insulin is held.
    var lowHoldWorthy: Bool { lowAlertActive && (lowAlertState.holdWorthy ?? false) }

    private let notificationCenter = UNUserNotificationCenter.current()
    private var lifetime = Lifetime()

    private let viewContext = CoreDataStack.shared.persistentContainer.viewContext
    private let backgroundContext = CoreDataStack.shared.newTaskContext()

    // Queue for handling Core Data change notifications
    private let queue = DispatchQueue(label: "BaseUserNotificationsManager.queue", qos: .userInitiated)
    private var coreDataPublisher: AnyPublisher<Set<NSManagedObjectID>, Never>?
    private var subscriptions = Set<AnyCancellable>()

    let firstInterval = 20 // min
    let secondInterval = 40 // min

    init(resolver: Resolver) {
        super.init()
        notificationCenter.delegate = self
        serviceResolver = resolver
        injectServices(resolver)

        coreDataPublisher =
            changedObjectsOnManagedObjectContextDidSavePublisher()
                .receive(on: queue)
                .share()
                .eraseToAnyPublisher()

        broadcaster.register(DeterminationObserver.self, observer: self)
        broadcaster.register(BolusFailureObserver.self, observer: self)
        broadcaster.register(pumpNotificationObserver.self, observer: self)
        broadcaster.register(alertMessageNotificationObserver.self, observer: self)
//        requestNotificationPermissionsIfNeeded()
        Task {
            await sendGlucoseNotification()
        }
        configureNotificationCategories()
        registerHandlers()
        registerSubscribers()
        registerAlertObservers()
        AlertSounds.install()
        subscribeOnLoop()
    }

    private func configureNotificationCategories() {
        notificationCenter.getNotificationCategories { [weak self] existingCategories in
            guard let self else { return }

            let glucoseCategory = NotificationCategoryFactory.createGlucoseCategory()

            var categories = existingCategories
            categories.update(with: glucoseCategory)
            categories.update(with: NotificationCategoryFactory.createHighAlertCategory())
            categories.update(with: NotificationCategoryFactory.createLowAlertCategory())
            categories.update(with: NotificationCategoryFactory.createRiseCheckCategory())
            categories.update(with: NotificationCategoryFactory.createMedsCategory())
            categories.update(with: NotificationCategoryFactory.createOverrideReminderCategory())
            // UNUserNotificationCenter methods should be called on main thread
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.notificationCenter.setNotificationCategories(categories)
            }
        }
    }

    private func subscribeOnLoop() {
        apsManager.lastLoopDateSubject
            .sink { [weak self] date in
                self?.scheduleMissingLoopNotifiactions(date: date)
            }
            .store(in: &lifetime)
    }

    private func registerHandlers() {
        // Due to the Batch insert this only is used for observing Deletion of Glucose entries
        coreDataPublisher?.filteredByEntityName("GlucoseStored").sink { [weak self] _ in
            guard let self = self else { return }
            Task {
                await self.sendGlucoseNotification()
            }
        }.store(in: &subscriptions)
    }

    private func registerSubscribers() {
        glucoseStorage.updatePublisher
            .receive(on: DispatchQueue.global(qos: .background))
            .sink { [weak self] _ in
                guard let self = self else { return }
                Task {
                    await self.sendGlucoseNotification()
                }
            }
            .store(in: &subscriptions)
    }

    private func addAppBadge(glucose: Int?) {
        guard let glucose = glucose, settingsManager.settings.glucoseBadge else {
            DispatchQueue.main.async {
                self.notificationCenter.setBadgeCount(0) { error in
                    guard let error else {
                        return
                    }
                    print(error)
                }
            }
            return
        }

        let badge: Int
        if settingsManager.settings.units == .mmolL {
            badge = Int(round(Double((glucose * 10).asMmolL)))
        } else {
            badge = glucose
        }

        DispatchQueue.main.async {
            self.notificationCenter.setBadgeCount(badge) { error in
                guard let error else {
                    return
                }
                print(error)
            }
        }
    }

    private func notifyCarbsRequired(_ carbs: Int) {
        // The three-level low alerts replace the carbs-required notification.
        guard !LowAlertConfig.current.levelsEnabled else { return }
        guard Decimal(carbs) >= settingsManager.settings.carbsRequiredThreshold,
              settingsManager.settings.showCarbsRequiredBadge, settingsManager.settings.notificationsCarb else { return }

        var titles: [String] = []

        let content = UNMutableNotificationContent()

        if snoozeUntilDate > Date() {
            return
        }
        content.sound = .default

        titles.append(String(format: String(localized: "Carbs required: %d g", comment: "Carbs required"), carbs))

        content.title = titles.joined(separator: " ")
        content.body = String(
            format: String(
                localized:
                "To prevent LOW required %d g of carbs",
                comment: "To prevent LOW required %d g of carbs"
            ),
            carbs
        )
        addRequest(identifier: .carbsRequiredNotification, content: content, deleteOld: true, messageSubtype: .carb)
    }

    private func scheduleMissingLoopNotifiactions(date _: Date) {
        let title = String(localized: "Trio Not Active", comment: "Trio Not Active")
        let body = String(localized: "Last loop was more than %d min ago", comment: "Last loop was more than %d min ago")

        let firstContent = UNMutableNotificationContent()
        firstContent.title = title
        firstContent.body = String(format: body, firstInterval)
        firstContent.sound = .default

        let secondContent = UNMutableNotificationContent()
        secondContent.title = title
        secondContent.body = String(format: body, secondInterval)
        secondContent.sound = .default

        let firstTrigger = UNTimeIntervalNotificationTrigger(timeInterval: 60 * TimeInterval(firstInterval), repeats: false)
        let secondTrigger = UNTimeIntervalNotificationTrigger(timeInterval: 60 * TimeInterval(secondInterval), repeats: false)

        addRequest(
            identifier: .noLoopFirstNotification,
            content: firstContent,
            deleteOld: true,
            trigger: firstTrigger,
            messageType: .error,
            messageSubtype: .algorithm
        )
        addRequest(
            identifier: .noLoopSecondNotification,
            content: secondContent,
            deleteOld: true,
            trigger: secondTrigger,
            messageType: .error,
            messageSubtype: .algorithm
        )
    }

    private func notifyBolusFailure() {
        let title = String(localized: "Bolus failed", comment: "Bolus failed")
        let body = String(
            localized:
            "Bolus failed or inaccurate. Check pump history before repeating.",
            comment: "Bolus failed or inaccurate. Check pump history before repeating."
        )
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        addRequest(
            identifier: .noLoopFirstNotification,
            content: content,
            deleteOld: true,
            trigger: nil,
            messageType: .error,
            messageSubtype: .pump
        )
    }

    private func fetchGlucoseIDs() async throws -> [NSManagedObjectID] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: backgroundContext,
            predicate: NSPredicate.predicateFor20MinAgo,
            key: "date",
            ascending: false,
            fetchLimit: 3
        )

        return try await backgroundContext.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedResults.map(\.objectID)
        }
    }

    @MainActor private func sendGlucoseNotification() async {
        do {
            addAppBadge(glucose: nil)
            let glucoseIDs = try await fetchGlucoseIDs()
            let glucoseObjects = try glucoseIDs.compactMap { id in
                try viewContext.existingObject(with: id) as? GlucoseStored
            }

            if glucoseStorage.alarm == .none {
                lastGlucoseAlertToken = ""
            }

            guard let lastReading = glucoseObjects.first?.glucose,
                  let secondLastReading = glucoseObjects.dropFirst().first?.glucose,
                  let lastDirection = glucoseObjects.first?.directionEnum?.symbol else { return }

            addAppBadge(glucose: (glucoseObjects.first?.glucose).map { Int($0) })

            var titles: [String] = []
            var notificationAlarm = false
            var messageType = MessageType.info

            let now = Date()
            let token = alertToken(from: glucoseObjects.first)
            let currentAlarm = glucoseStorage.alarm
            let night = NightConfig.current.isNight(now)

            remindPodChangeIfNeeded(now: now)
            remindMedicationsIfNeeded(now: now)
            await remindOverrideStillOnIfNeeded(now: now)
            await checkUnexplainedHigh(now: now, glucose: Int(lastReading))

            // High alerts: one alert when a high starts, then again only on a
            // further step up or after the repeat time (each can be switched
            // off). Evaluated on every reading so the end of a high is seen too.
            let highConfig = HighAlertConfig.current
            let isFalling = glucoseObjects.count >= 3 && glucoseObjects[0].glucose <= glucoseObjects[2].glucose - 6
            var highState = highAlertState
            let highReason = HighAlertPolicy.evaluate(
                state: &highState,
                config: highConfig,
                value: Int(lastReading),
                isHigh: currentAlarm == .high,
                falling: isFalling,
                night: night,
                now: now
            )
            if highState != highAlertState {
                highAlertState = highState
            }
            publishAlertStatus()

            // Low alerts in three levels. They replace Trio's alert-on-every-reading
            // low alarm; "below the low limit" is one of the level 2 triggers, so no
            // reading under the limit goes unalerted.
            let lowConfig = LowAlertConfig.current
            let readings = await recentLowReadings(latest: Int(lastReading))
            if lowConfig.levelsEnabled {
                let lowLine = NSDecimalNumber(decimal: settingsManager.settings.lowGlucose).intValue
                var lowState = lowAlertState
                let evaluated = LowAlertPolicy.evaluate(
                    state: &lowState,
                    config: lowConfig,
                    readings: readings,
                    lowLine: lowLine,
                    night: night,
                    token: token,
                    now: now
                )
                // Carbs already on board: a rescue or an "ate" label in the last hold-off
                // period means a low that starts (or steps up) now is already being treated.
                // It is announced once, as acknowledged, and then only a further fall or no
                // recovery by the end of the hold-off alerts, as after any acknowledgement.
                var decision = evaluated
                if let first = decision, lowState.active, !lowState.acknowledged,
                   first.reason != .stillFalling, first.reason != .notRecovering,
                   let carbsAt = recentCarbsDate(withinMinutes: lowConfig.holdMinutes, now: now)
                {
                    lowState.acknowledged = true
                    lowState.ackValue = lowState.lastValue
                    lowState.quietUntil = carbsAt.addingTimeInterval(TimeInterval(lowConfig.holdMinutes * 60))
                    lowState.holdWorthy = true
                    decision = LowAlertDecision(level: first.level, reason: .carbsOnBoard, carbsAt: carbsAt)
                }
                if lowState != lowAlertState {
                    lowAlertState = lowState
                }
                publishAlertStatus()
                if let decision {
                    let line = glucoseText(
                        glucoseValue: Int(lastReading),
                        delta: Int(lastReading - secondLastReading),
                        direction: lastDirection
                    ) + infoBody()
                    postLowAlert(decision, glucoseLine: line, value: Int(lastReading), state: lowState, config: lowConfig)
                    return
                }
                if currentAlarm == .low {
                    // A low the levels already know about, with nothing new to say.
                    return
                }
            }

            // "Did you eat?" on a fast rise that nothing explains. A label request only:
            // it never doses. Skipped when a high alert is going out for this reading.
            if highReason == nil, let prompt = await riseCheckDue(readings: readings, night: night, now: now) {
                let line = glucoseText(
                    glucoseValue: Int(lastReading),
                    delta: Int(lastReading - secondLastReading),
                    direction: lastDirection
                )
                postRiseCheck(prompt, glucoseLine: line, value: Int(lastReading))
                return
            }

            if currentAlarm == .high, highReason == nil {
                // Known high, nothing new to say: stay quiet.
                return
            }

            switch currentAlarm {
            case .none:
                titles.append(String(localized: "Glucose", comment: "Glucose"))
            case .low:
                titles.append(String(localized: "LOWALERT!", comment: "LOWALERT!"))
                messageType = MessageType.warning
                notificationAlarm = true
            case .high:
                titles.append(String(localized: "HIGHALERT!", comment: "HIGHALERT!"))
                messageType = MessageType.warning
                notificationAlarm = true
            }

            let delta = glucoseObjects.count >= 2 ? lastReading - secondLastReading : nil
            let body = glucoseText(
                glucoseValue: Int(lastReading),
                delta: Int(delta ?? 0),
                direction: lastDirection
            ) + infoBody()

            // The general snooze covers low alerts and ordinary glucose
            // notifications. High alerts have their own quiet period above.
            if snoozeUntilDate > Date(), highReason == nil {
                titles.append(String(localized: "(Snoozed)", comment: "(Snoozed)"))
                notificationAlarm = false
            } else {
                if token == "unknown" {
                    warning(.service, "Missing glucose token fields; skipping notification to avoid re-alerting")
                    return
                }
                if notificationAlarm, token == lastGlucoseAlertToken {
                    return
                }
                titles.append(body)
                let content = UNMutableNotificationContent()
                content.title = titles.joined(separator: " ")
                content.body = body
                if let highReason {
                    content.body = body + "\n" + highReason.text(config: highConfig)
                    content.userInfo[HighAlertPolicy.kindKey] = HighAlertPolicy.kindHigh
                }

                if notificationAlarm {
                    content.sound = .default
                    content.userInfo[NotificationAction.key] = NotificationAction.snooze.rawValue
                    content.categoryIdentifier = NotificationCategoryIdentifier.trioAlert.rawValue
                }

                if notificationAlarm, let reason = highReason {
                    content.sound = AlertSounds.sound(named: AlertSounds.high)
                    content.categoryIdentifier = NotificationCategoryIdentifier.trioHighAlert.rawValue
                    deliverGlucoseAlert(
                        content: content,
                        kind: HighAlertPolicy.kindHigh,
                        level: reason == .step ? 2 : 1,
                        watchText: "High \(Int(lastReading)): " + reason.shortText(config: highConfig)
                    )
                } else if notificationAlarm {
                    // The original low alarm (three levels switched off): also offered to the
                    // watch app first, like every other alert.
                    deliverGlucoseAlert(
                        content: content,
                        kind: LowAlertPolicy.kindLow,
                        level: 2,
                        watchText: "Low \(Int(lastReading))"
                    )
                } else {
                    addRequest(
                        identifier: .glucoseNotification,
                        content: content,
                        deleteOld: true,
                        messageType: messageType,
                        messageSubtype: .glucose,
                        action: NotificationAction.snooze
                    )
                }
                if notificationAlarm {
                    lastGlucoseAlertToken = token
                    logAlertTelemetry(kind: .glucoseAlertSent, payload: [
                        "type": .string(highReason != nil ? "high" : "low"),
                        "reason": .string(highReason?.rawValue ?? "low"),
                        "bg": .double(Double(lastReading)),
                        "quietUntil": highReason != nil
                            ? AlgorithmTelemetryJSONValue.double(highState.quietUntil.timeIntervalSince1970)
                            : AlgorithmTelemetryJSONValue.null
                    ])
                }
            }
        } catch {
            debugPrint(
                "\(DebuggingIdentifiers.failed) \(#file) \(#function) Failed to send glucose notification with error: \(error)"
            )
        }
    }

    private func alertToken(from glucose: GlucoseStored?) -> String {
        if let id = glucose?.id?.uuidString { return id }

        if let date = glucose?.date {
            let roundedMinute = Int((date.timeIntervalSince1970 / 60).rounded())
            return "date-\(roundedMinute)"
        }

        // Stable fallback for Core Data objects:
        if let glucose, !glucose.objectID.isTemporaryID {
            return "objectID-\(glucose.objectID.uriRepresentation().absoluteString)"
        }

        // Stable “unknown” fallback: prevents repeated alarms when identifiers are missing
        return "unknown"
    }

    private func glucoseText(glucoseValue: Int, delta: Int?, direction: String?) -> String {
        let units = settingsManager.settings.units
        let glucoseText = glucoseFormatter
            .string(from: Double(
                units == .mmolL ? glucoseValue
                    .asMmolL : Decimal(glucoseValue)
            ) as NSNumber)! + " " + String(localized: "\(units.rawValue)", comment: "units")
        let directionText = direction ?? "↔︎"
        let deltaText = delta
            .map {
                self.deltaFormatter
                    .string(from: Double(
                        units == .mmolL ? $0
                            .asMmolL : Decimal($0)
                    ) as NSNumber)!
            } ?? "--"

        return glucoseText + " " + directionText + " " + deltaText
    }

    private func infoBody() -> String {
        var body = ""

        if settingsManager.settings.addSourceInfoToGlucoseNotifications,
           let info = sourceInfoProvider.sourceInfo()
        {
            // Description
            if let description = info[GlucoseSourceKey.description.rawValue] as? String {
                body.append("\n" + description)
            }

            // NS ping
            if let ping = info[GlucoseSourceKey.nightscoutPing.rawValue] as? TimeInterval {
                body.append(
                    "\n"
                        + String(
                            format: String(localized: "Nightscout ping: %d ms", comment: "Nightscout ping"),
                            Int(ping * 1000)
                        )
                )
            }

            // Transmitter battery
            if let transmitterBattery = info[GlucoseSourceKey.transmitterBattery.rawValue] as? Int {
                body.append(
                    "\n"
                        + String(
                            format: String(localized: "Transmitter: %@%%", comment: "Transmitter: %@%%"),
                            "\(transmitterBattery)"
                        )
                )
            }
        }
        return body
    }

    func getNotificationSettings(completionHandler: @escaping (UNNotificationSettings) -> Void) {
        notificationCenter.getNotificationSettings { settings in
            DispatchQueue.main.async {
                completionHandler(settings)
            }
        }
    }

    func requestNotificationPermissions(completion: @escaping (Bool) -> Void) {
        debug(.service, "requestNotificationPermissions")
        notificationCenter.requestAuthorization(options: [.badge, .sound, .alert]) { granted, error in
            if granted {
                debug(.service, "requestNotificationPermissions was granted")
                DispatchQueue.main.async {
                    completion(granted)
                }
            } else {
                warning(.service, "requestNotificationPermissions failed", error: error)
            }
        }
    }

    @MainActor func applySnooze(for duration: TimeInterval) async {
        let untilDate = duration > 0 ? Date().addingTimeInterval(duration) : .distantPast
        snoozeUntilDate = untilDate
        lastGlucoseAlertToken = ""
        // removeGlucoseNotifications() is safe to call here since we're @MainActor
        removeGlucoseNotifications()
        logAlertTelemetry(kind: .glucoseAlertSnoozed, payload: [
            "type": .string("general"),
            "minutes": .double(duration / 60),
            "until": .double(untilDate.timeIntervalSince1970)
        ])

        // Notify observers that snooze was applied
        broadcaster.notify(SnoozeObserver.self, on: .main) { (observer: SnoozeObserver) in
            observer.snoozeDidChange(untilDate)
        }
    }

    @MainActor func applyHighSnooze(for duration: TimeInterval, step: Int?) async {
        var state = highAlertState
        let until: Date = duration > 0 ? Date().addingTimeInterval(duration) : .distantPast
        state.quietUntil = until
        state.snoozeUntil = until
        state.snoozeStep = duration > 0 ? step : nil
        highAlertState = state
        publishAlertStatus()
        removeGlucoseNotifications()
        logAlertTelemetry(kind: .glucoseAlertSnoozed, payload: [
            "type": .string("high"),
            "minutes": .double(duration / 60),
            "until": .double(until.timeIntervalSince1970),
            "step": step.map { AlgorithmTelemetryJSONValue.double(Double($0)) } ?? AlgorithmTelemetryJSONValue.null
        ])
    }

    @MainActor func acknowledgeLow(holdMinutes: Int?, source: String) async {
        var state = lowAlertState
        guard LowAlertConfig.current.levelsEnabled, state.active else { return }
        // Opening Trio only counts while an alert is still waiting for an answer.
        if source == "openedTrio", state.acknowledged { return }
        let minutes = min(max(holdMinutes ?? LowAlertConfig.current.holdMinutes, 1), LowAlertConfig.maxSnoozeMinutes)
        LowAlertPolicy.acknowledge(state: &state, holdMinutes: minutes, now: Date(), afterCarbs: source == "rescue")
        lowAlertState = state
        publishAlertStatus()
        removeGlucoseNotifications()
        logAlertTelemetry(kind: .glucoseAlertSnoozed, payload: [
            "type": .string("low"),
            "source": .string(source),
            "minutes": .double(Double(minutes)),
            "until": .double(state.quietUntil.timeIntervalSince1970),
            "bg": .double(Double(state.lastValue))
        ])
    }

    /// When the pod's hard stop (expiry plus the 8-hour grace period) falls in tonight's
    /// night hours: remind at noon, at 6 pm and an hour before night starts. Each once per pod.
    private func remindPodChangeIfNeeded(now: Date) {
        guard PodChangePolicy.remindersEnabled,
              let plan = PodChangePolicy.plan(expiresAt: apsManager.pumpExpiresAtDate.value, night: NightConfig.current)
        else { return }
        let stage = plan.stage(at: now)
        guard stage > 0 else { return }
        // Once per stage per pod: the stored value is "<hard stop>-<last stage reminded>".
        // The pod's reported expiry moves by a few seconds from one reading to the next, so the
        // same pod is any hard stop within half an hour of the stored one. (2026-12-01: an exact
        // match let the same stage be sent again and again.)
        let podID = String(Int(plan.hardStop.timeIntervalSince1970))
        let last = (UserDefaults.standard.string(forKey: PodChangePolicy.lastReminderKey) ?? "").split(separator: "-")
        if last.count == 2, let stored = Double(String(last[0])),
           abs(stored - plan.hardStop.timeIntervalSince1970) < 1800, (Int(last[1]) ?? 0) >= stage
        {
            return
        }
        UserDefaults.standard.set("\(podID)-\(stage)", forKey: PodChangePolicy.lastReminderKey)

        let formatter = DateFormatter()
        formatter.timeStyle = .short
        let content = UNMutableNotificationContent()
        content.title = "Change pod before bed"
        content.body = "This pod stops delivering at \(formatter.string(from: plan.hardStop)), during your night hours."
        content.sound = .default
        // Offered to the watch app first, like the glucose alerts; the phone notification
        // follows a few seconds later if the watch does not show it.
        var trigger: UNNotificationTrigger?
        if AlertDeliveryConfig.watchFirst, let garmin = serviceResolver?.resolve(GarminManager.self) {
            let alertID = UUID().uuidString
            if garmin.sendAlert(kind: "pod", level: 1, text: "Change pod before bed", id: alertID) {
                pendingWatchAlertID = alertID
                pendingWatchAlertIdentifier = Identifier.pumpNotification.rawValue + content.title
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: AlertDeliveryConfig.watchWait, repeats: false)
            }
        }
        addRequest(
            identifier: .pumpNotification,
            content: content,
            deleteOld: true,
            trigger: trigger,
            messageType: .warning,
            messageSubtype: .pump
        )
        logAlertTelemetry(kind: .glucoseAlertSent, payload: [
            "type": .string("podChange"),
            "stage": .double(Double(stage)),
            "hardStop": .double(plan.hardStop.timeIntervalSince1970)
        ])
    }

    /// "Still on?": when an override with no end time has run for the hours set, one prompt per
    /// override, on the watch first and then the phone. The phone notification has a "Turn it off"
    /// button and the watch asks for its usual 3-second hold; nothing is cancelled unless he does it.
    private func remindOverrideStillOnIfNeeded(now: Date) async {
        // Never a prompt at night. Instead an override that is clearly no longer needed is ended.
        if NightConfig.current.isNight(now) {
            if OverrideNightEndConfig.enabled { await endLongOverrideAtNight(now: now) }
            return
        }
        guard OverrideReminderConfig.enabled, let garmin = serviceResolver?.resolve(GarminManager.self),
              let running = await garmin.openEndedOverride()
        else { return }
        let hours = OverrideReminderConfig.hours
        // Two reasons to ask: it has run for the hours set, or a workout recorded while it was
        // on is over and glucose has turned upward. Either way one prompt per override.
        let afterWorkout = WorkoutEndStore.shared.question(now: now, overrideStarted: running.started)
        guard afterWorkout != nil || now.timeIntervalSince(running.started) >= Double(hours) * 3600 else { return }
        let stamp = running.started.timeIntervalSince1970
        guard abs(UserDefaults.standard.double(forKey: OverrideReminderConfig.lastStartKey) - stamp) > 1 else { return }
        UserDefaults.standard.set(stamp, forKey: OverrideReminderConfig.lastStartKey)

        let content = UNMutableNotificationContent()
        content.title = "\(running.name) still on?"
        content.body = afterWorkout
            ?? "This override has run for \(hours) hours and has no end time. Turn it off if you no longer need it."
        content.sound = .default
        content.categoryIdentifier = NotificationCategoryIdentifier.trioOverrideReminder.rawValue
        var trigger: UNNotificationTrigger?
        if AlertDeliveryConfig.watchFirst {
            let alertID = UUID().uuidString
            if garmin.sendAlert(kind: "override", level: 1, text: content.title, id: alertID) {
                pendingWatchAlertID = alertID
                pendingWatchAlertIdentifier = Identifier.alertMessageNotification.rawValue + content.body
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: AlertDeliveryConfig.watchWait, repeats: false)
            }
        }
        addRequest(
            identifier: .alertMessageNotification,
            content: content,
            deleteOld: true,
            trigger: trigger,
            messageType: .info,
            messageSubtype: .misc
        )
        logAlertTelemetry(kind: .glucoseAlertSent, payload: [
            "type": .string("overrideStillOn"),
            "why": .string(afterWorkout != nil ? "workoutEnded" : "hours"),
            "name": .string(running.name),
            "hours": .double(Double(hours))
        ])
    }

    /// At night an override with no end time is ended, without a sound, once it has run for the
    /// hours set and glucose has been above the floor and inside the band for the minutes set.
    private func endLongOverrideAtNight(now: Date) async {
        guard let garmin = serviceResolver?.resolve(GarminManager.self),
              let running = await garmin.openEndedOverride()
        else { return }
        let hours = OverrideNightEndConfig.hours
        guard now.timeIntervalSince(running.started) >= Double(hours) * 3600 else { return }

        let minutes = OverrideNightEndConfig.minutes
        let context = backgroundContext
        let values: [Int] = await context.perform {
            let request = GlucoseStored.fetchRequest()
            request.predicate = NSPredicate(format: "date >= %@", now.addingTimeInterval(-Double(minutes) * 60) as NSDate)
            let rows = (try? context.fetch(request)) ?? []
            return rows.map { Int($0.glucose) }
        }
        // A reading every 5 minutes; up to three may be missing.
        guard values.count >= max(minutes / 5 - 3, 6), let lowest = values.min(), let highest = values.max(),
              lowest > OverrideNightEndConfig.floor, highest - lowest <= OverrideNightEndConfig.band
        else { return }

        guard let storage = serviceResolver?.resolve(OverrideStorage.self),
              let activeID = (try? await storage.fetchLatestActiveOverride()) ?? nil
        else { return }
        let taskContext = CoreDataStack.shared.newTaskContext()
        let ended: Bool = await taskContext.perform {
            guard let active = try? taskContext.existingObject(with: activeID) as? OverrideStored,
                  active.enabled, active.indefinite
            else { return false }
            active.enabled = false
            do {
                try taskContext.save()
                return true
            } catch {
                return false
            }
        }
        guard ended else { return }
        Foundation.NotificationCenter.default.post(name: .didUpdateOverrideConfiguration, object: nil)

        let ranHours = Int(now.timeIntervalSince(running.started) / 3600)
        let detail =
            "It had run \(ranHours) hours with no end time, and glucose was steady between \(lowest) and \(highest) for \(minutes) minutes."
        AlertHistoryStore.shared.add(AlertHistoryEntry(date: now, title: "\(running.name) ended by Trio", detail: detail))
        AlertStatusStore.shared.noteActivity("\(running.name) override ended by Trio overnight")
        serviceResolver?.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: .overrideAutoEnded,
            timestamp: now,
            windowId: nil,
            payload: [
                "name": .string(running.name),
                "hours": .double(now.timeIntervalSince(running.started) / 3600),
                "low": .int(lowest),
                "high": .int(highest),
                "minutes": .int(minutes)
            ]
        ))

        // Something to read in the morning; no sound and no lit screen.
        let content = UNMutableNotificationContent()
        content.title = "\(running.name) ended by Trio"
        content.body = detail
        content.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: "Trio.overrideNightEnd", content: content, trigger: nil)
        notificationCenter.add(request) { error in
            if let error { warning(.service, "Unable to post the override notice", error: error) }
        }
    }

    /// Off unless switched on. When glucose has stayed above the line for the minutes set and no
    /// carbs, "ate" label or rescue were logged in the three hours before now: one question per
    /// high, asking whether he ate or the pod might be failing. Information only.
    private func checkUnexplainedHigh(now: Date, glucose: Int) async {
        let defaults = UserDefaults.standard
        let stamp = now.timeIntervalSince1970
        let lastSeen = defaults.double(forKey: UnexplainedHighConfig.lastSeenKey)
        defaults.set(stamp, forKey: UnexplainedHighConfig.lastSeenKey)
        // Back in range, switched off, or a gap in readings: the count starts again.
        guard UnexplainedHighConfig.enabled, glucose > UnexplainedHighConfig.line, stamp - lastSeen < 20 * 60 else {
            defaults.removeObject(forKey: UnexplainedHighConfig.aboveSinceKey)
            return
        }
        var since = defaults.double(forKey: UnexplainedHighConfig.aboveSinceKey)
        if since <= 0 {
            since = stamp
            defaults.set(since, forKey: UnexplainedHighConfig.aboveSinceKey)
        }
        guard stamp - since >= Double(UnexplainedHighConfig.minutes * 60),
              abs(defaults.double(forKey: UnexplainedHighConfig.askedForKey) - since) > 1
        else { return }

        let cutoff = now.addingTimeInterval(-UnexplainedHighConfig.carbWindow)
        if WatchLabelStore.shared.labels.contains(where: { $0.date >= cutoff && $0.text != "no food" }) { return }
        let context = backgroundContext
        let carbsLogged: Bool = await context.perform {
            let request = CarbEntryStored.fetchRequest()
            request.predicate = NSPredicate(format: "date >= %@ AND isFPU == NO", cutoff as NSDate)
            return ((try? context.fetch(request)) ?? []).contains { $0.carbs > 0 }
        }
        if carbsLogged { return }
        defaults.set(since, forKey: UnexplainedHighConfig.askedForKey)

        let content = UNMutableNotificationContent()
        content.title = "High with no carbs logged"
        content.body = "Above \(UnexplainedHighConfig.line) for \(UnexplainedHighConfig.minutes) minutes and nothing logged in the last 3 hours. Did you eat, or could the pod or site be failing?"
        content.sound = .default
        var trigger: UNNotificationTrigger?
        if AlertDeliveryConfig.watchFirst, let garmin = serviceResolver?.resolve(GarminManager.self) {
            let alertID = UUID().uuidString
            if garmin.sendAlert(kind: "check", level: 1, text: "High, no carbs logged. Ate? Pod OK?", id: alertID) {
                pendingWatchAlertID = alertID
                pendingWatchAlertIdentifier = Identifier.alertMessageNotification.rawValue + content.body
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: AlertDeliveryConfig.watchWait, repeats: false)
            }
        }
        addRequest(
            identifier: .alertMessageNotification,
            content: content,
            deleteOld: true,
            trigger: trigger,
            messageType: .info,
            messageSubtype: .misc
        )
        logAlertTelemetry(kind: .glucoseAlertSent, payload: [
            "type": .string("unexplainedHigh"),
            "bg": .double(Double(glucose)),
            "minutes": .double((stamp - since) / 60)
        ])
    }

    /// Medication reminders from the plan set up in Z-Score: at a group's time, if any of its
    /// items is not logged today, the watch asks (START = took all), then the phone if the watch
    /// does not show it. Not answered: asked once more after 30 minutes. A record only.
    private func remindMedicationsIfNeeded(now: Date) {
        guard let due = MedStore.nextPrompt(now: now) else { return }
        MedStore.notePrompted(due.group.id, now: now, again: due.again)

        let names = due.remaining.map(\.name).joined(separator: ", ")
        let content = UNMutableNotificationContent()
        content.title = due.group.name
        content.body = due.remaining.count == 1 && names == due.group.name ? "Time to take it." : names
        content.sound = .default
        content.categoryIdentifier = NotificationCategoryIdentifier.trioMedReminder.rawValue
        content.userInfo[MedStore.groupInfoKey] = due.group.id
        var trigger: UNNotificationTrigger?
        if AlertDeliveryConfig.watchFirst, let garmin = serviceResolver?.resolve(GarminManager.self) {
            let alertID = UUID().uuidString
            if garmin.sendMedsPrompt(group: due.group, remaining: due.remaining, id: alertID) {
                pendingWatchAlertID = alertID
                pendingWatchAlertIdentifier = Identifier.alertMessageNotification.rawValue + content.body
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: AlertDeliveryConfig.watchWait, repeats: false)
            }
        }
        addRequest(
            identifier: .alertMessageNotification,
            content: content,
            deleteOld: true,
            trigger: trigger,
            messageType: .info,
            messageSubtype: .misc
        )
    }

    /// The most recent rescue or "ate" label inside the last `withinMinutes`, if any.
    private func recentCarbsDate(withinMinutes minutes: Int, now: Date) -> Date? {
        let cutoff = now.addingTimeInterval(TimeInterval(-minutes * 60))
        var latest: Date?
        if lastRescueDate >= cutoff, lastRescueDate <= now {
            latest = lastRescueDate
        }
        for label in WatchLabelStore.shared.labels where label.text != "no food" && label.date >= cutoff && label.date <= now {
            if latest == nil || label.date > latest! {
                latest = label.date
            }
        }
        return latest
    }

    /// One line for Trio's main screen: what the low or high alert is doing right now.
    private func publishAlertStatus() {
        let now = Date()
        let low = lowAlertState
        let high = highAlertState
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        var line = ""
        var kind = ""
        if LowAlertConfig.current.levelsEnabled, low.active {
            kind = "low"
            if low.acknowledged {
                line = low.quietUntil > now
                    ? "Low: acknowledged, quiet until \(formatter.string(from: low.quietUntil))"
                    : "Low: acknowledged, watching"
            } else {
                line = low.level <= 1 ? "Low level 1: heads up" : "Low level \(low.level): waiting for you"
            }
        } else if high.active, high.belowSince == nil {
            kind = "high"
            line = high.quietUntil > now
                ? "High: quiet until \(formatter.string(from: high.quietUntil))"
                : "High"
        }
        AlertStatusStore.shared.setAlert(line: line, kind: kind)

        // The line names a time. Redraw it when that time passes, instead of leaving
        // "quiet until 4:52" on the screen until the next reading comes in.
        let ends = [low.active && low.acknowledged ? low.quietUntil : nil, high.active ? high.quietUntil : nil]
            .compactMap { $0 }
            .filter { $0 > now }
            .min()
        if let ends, ends.timeIntervalSince(now) < 12 * 3600 {
            DispatchQueue.main.asyncAfter(deadline: .now() + ends.timeIntervalSince(now) + 1) { [weak self] in
                self?.publishAlertStatus()
            }
        }
    }

    /// Rescue carbs logged anywhere, or Trio opened, both count as "I know about this low".
    private func registerAlertObservers() {
        let center = Foundation.NotificationCenter.default
        alertObservers.append(
            center.addObserver(forName: .trioRescueCarbsLogged, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.lastRescueDate = Date()
                    await self?.acknowledgeLow(holdMinutes: nil, source: "rescue")
                }
            }
        )
        alertObservers.append(
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.acknowledgeLow(holdMinutes: nil, source: "openedTrio")
                }
            }
        )
    }

    /// Glucose now and about 5, 10, 15 and 30 minutes ago, for the low alert levels.
    private func recentLowReadings(latest: Int) async -> LowReadings {
        let context = backgroundContext
        let samples: [LowSample] = await context.perform {
            let request = GlucoseStored.fetchRequest()
            request.predicate = NSPredicate(format: "date >= %@", Date().addingTimeInterval(-95 * 60) as NSDate)
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            request.fetchLimit = 30
            let rows = (try? context.fetch(request)) ?? []
            return rows.compactMap { row -> LowSample? in
                guard let date = row.date else { return nil }
                return LowSample(date: date, value: Int(row.glucose))
            }
        }
        return LowReadings(latest: latest, samples: samples)
    }

    private func postLowAlert(
        _ decision: LowAlertDecision,
        glucoseLine: String,
        value: Int,
        state: LowAlertState,
        config: LowAlertConfig
    ) {
        let content = UNMutableNotificationContent()
        content.title = decision.title
        content.body = glucoseLine + "\n" + decision.detail(value: value, state: state, config: config)
        // Level 1 is a quiet heads-up; levels 2 and 3 each have their own sound
        // (AlertSounds, generated at first launch; falls back to the default sound).
        if decision.level >= 3 {
            content.sound = AlertSounds.sound(named: AlertSounds.low3)
        } else if decision.level == 2 {
            content.sound = AlertSounds.sound(named: AlertSounds.low2)
        }
        content.userInfo[NotificationAction.key] = NotificationAction.snooze.rawValue
        content.userInfo[HighAlertPolicy.kindKey] = LowAlertPolicy.kindLow
        content.categoryIdentifier = NotificationCategoryIdentifier.trioLowAlert.rawValue
        deliverGlucoseAlert(content: content, kind: LowAlertPolicy.kindLow, level: decision.level, watchText: decision.title)
        logAlertTelemetry(kind: .glucoseAlertSent, payload: [
            "type": .string("low"),
            "level": .double(Double(decision.level)),
            "reason": .string(decision.reason.rawValue),
            "bg": .double(Double(value)),
            "night": .bool(NightConfig.current.isNight(Date()))
        ])
    }

    /// Posts a high or low alert. If the Trio Log watch app may be open, the alert is offered to
    /// the watch first and the phone notification is scheduled a few seconds out; when the watch
    /// reports that it showed the alert, the pending phone notification is cancelled. If the watch
    /// says nothing (app closed, out of range), the phone notification goes out on its own, even
    /// if iOS has suspended Trio in the meantime.
    private func deliverGlucoseAlert(
        content: UNMutableNotificationContent,
        kind: String,
        level: Int,
        watchText: String,
        tapAction: NotificationAction = .snooze
    ) {
        var trigger: UNNotificationTrigger?
        if AlertDeliveryConfig.watchFirst, let garmin = serviceResolver?.resolve(GarminManager.self) {
            let alertID = UUID().uuidString
            if garmin.sendAlert(kind: kind, level: level, text: watchText, id: alertID) {
                pendingWatchAlertID = alertID
                pendingWatchAlertIdentifier = Identifier.glucoseNotification.rawValue
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: AlertDeliveryConfig.watchWait, repeats: false)
            }
        }
        addRequest(
            identifier: .glucoseNotification,
            content: content,
            deleteOld: true,
            trigger: trigger,
            messageType: .warning,
            messageSubtype: .glucose,
            action: tapAction
        )
    }

    /// Decides whether to ask "did you eat?" for this reading. Asks at most once per 90
    /// minutes, never at night or during a low, and not when something already explains the
    /// rise: carbs, rescue carbs or a watch label ("ate" or "didn't eat") in the last 2 hours.
    /// Rescue carbs count for the full 2 hours: a slow rescue food is still raising glucose
    /// well past the first hour, and asking then is asking about carbs already logged.
    private func riseCheckDue(readings: LowReadings, night: Bool, now: Date) async -> RisePrompt? {
        let config = RiseCheckConfig.current
        guard config.enabled, !night, !lowAlertState.active else { return nil }
        guard RiseCheckPolicy.isRising(readings, config: config) else { return nil }
        guard now.timeIntervalSince(riseCheckLastAsk) >= RiseCheckPolicy.minimumGap else { return nil }

        let cutoff = now.addingTimeInterval(-RiseCheckPolicy.explainedWindow)
        if WatchLabelStore.shared.labels.contains(where: { $0.date >= cutoff }) { return nil }

        let context = backgroundContext
        let entries: [RiseCarbEntry] = await context.perform {
            let request = CarbEntryStored.fetchRequest()
            request.predicate = NSPredicate(format: "date >= %@ AND isFPU == NO", cutoff as NSDate)
            let rows = (try? context.fetch(request)) ?? []
            return rows.compactMap { row -> RiseCarbEntry? in
                guard let date = row.date, row.carbs > 0 else { return nil }
                return RiseCarbEntry(date: date, isRescue: row.isRescueCarbs)
            }
        }
        if !entries.isEmpty { return nil }

        return RisePrompt(lowMinutesAgo: readings.lastLowMinutesAgo, rescueLogged: false)
    }

    private func postRiseCheck(_ prompt: RisePrompt, glucoseLine: String, value: Int) {
        riseCheckLastAsk = Date()
        let content = UNMutableNotificationContent()
        content.title = "Rising fast: did you eat?"
        content.body = glucoseLine + "\n" + prompt.detail
        // A soft tone of its own, once: it has to be noticed to be answered, but it is a
        // question, not an alarm, and it never repeats.
        content.sound = AlertSounds.sound(named: AlertSounds.rise)
        content.userInfo[HighAlertPolicy.kindKey] = RiseCheckPolicy.kindRise
        content.categoryIdentifier = NotificationCategoryIdentifier.trioRiseCheck.rawValue
        deliverGlucoseAlert(
            content: content,
            kind: RiseCheckPolicy.kindRise,
            level: 1,
            watchText: prompt.watchText,
            tapAction: NotificationAction.ate
        )
        logAlertTelemetry(kind: .glucoseAlertSent, payload: [
            "type": .string("rise"),
            "bg": .double(Double(value)),
            "lowMinutesAgo": prompt.lowMinutesAgo.map { AlgorithmTelemetryJSONValue.double(Double($0)) }
                ?? AlgorithmTelemetryJSONValue.null
        ])
    }

    /// Buttons on a "did you eat?" notification. "Ate..." opens the treatment screen, where
    /// size and speed are chosen; "Didn't eat" records that label. Neither doses.
    @MainActor private func handleRiseAction(_ action: RiseCheckAction) async {
        switch action {
        case .ate:
            router.mainModalScreen.send(.treatmentView)
        case .didNotEat:
            serviceResolver?.resolve(GarminManager.self)?.logDidNotEat(source: "notification", id: "")
        }
        removeGlucoseNotifications()
    }

    func postHeldBolusNotice(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "Held meal bolus"
        content.body = text
        content.sound = .default
        let request = UNNotificationRequest(identifier: "Trio.heldBolus", content: content, trigger: nil)
        notificationCenter.add(request) { error in
            if let error { warning(.service, "Unable to post the held bolus notice", error: error) }
        }
    }

    func postMealPortionNotice(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "Meal carbs entered"
        content.body = text + ". Cancel what is left in Trio: Settings, Meals and Rescue, Meal Sizes and Slow Meals."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "Trio.mealPortion", content: content, trigger: nil)
        notificationCenter.add(request) { error in
            if let error { warning(.service, "Unable to post the meal portion notice", error: error) }
        }
    }

    func watchSawAlert(id: String) {
        DispatchQueue.main.async {
            guard !id.isEmpty, id == self.pendingWatchAlertID else { return }
            self.pendingWatchAlertID = nil
            // Shown on the watch: a low alert is then repeated less (see LowAlertPolicy.repeats).
            if self.lowAlertState.active, self.lowAlertState.seen != true {
                var low = self.lowAlertState
                low.seen = true
                self.lowAlertState = low
            }
            self.notificationCenter
                .removePendingNotificationRequests(withIdentifiers: [self.pendingWatchAlertIdentifier])
            self.logAlertTelemetry(kind: .glucoseAlertSent, payload: [
                "type": .string("watchSeen"),
                "id": .string(id)
            ])
        }
    }

    func alertSnapshot() -> [String: Any] {
        let now = Date()
        let high = highAlertState
        let low = lowAlertState
        let highConfig = HighAlertConfig.current
        let lowConfig = LowAlertConfig.current
        let night = NightConfig.current

        var highStatus = "none"
        if high.active {
            highStatus = high.quietUntil > now ? "quiet" : "active"
        } else if high.quietUntil > now {
            highStatus = "snoozed"
        }
        var lowStatus = "none"
        if lowConfig.levelsEnabled, low.active {
            lowStatus = low.acknowledged ? "acknowledged" : "alerting"
        }
        return [
            "high": [
                "status": highStatus,
                "until": Int(high.quietUntil > now ? high.quietUntil.timeIntervalSince1970 : 0),
                "last": high.lastAlertValue,
                // Above the high limit right now (the watch closes its high alert when false).
                "now": high.active && high.belowSince == nil,
                "snoozed": high.snoozeUntil > now
            ] as [String: Any],
            "low": [
                "status": lowStatus,
                "level": low.level,
                // The level the latest reading calls for (0 = none: recovered).
                "now": low.currentLevel ?? (low.active ? low.level : 0),
                "until": Int(low.acknowledged && low.quietUntil > now ? low.quietUntil.timeIntervalSince1970 : 0),
                "bg": low.lastValue
            ] as [String: Any],
            "settings": [
                "highStepOn": highConfig.stepEnabled,
                "highStep": highConfig.step,
                "highTimeOn": highConfig.timeEnabled,
                "highHours": highConfig.repeatHours,
                "lowLine": NSDecimalNumber(decimal: settingsManager.settings.lowGlucose).intValue,
                "highLine": NSDecimalNumber(decimal: settingsManager.settings.highGlucose).intValue,
                "lowLevels": lowConfig.levelsEnabled,
                "lowStep": lowConfig.step,
                "lowHold": lowConfig.holdMinutes,
                "nightOn": night.enabled,
                "nightStart": night.startHour,
                "nightEnd": night.endHour
            ] as [String: Any]
        ] as [String: Any]
    }

    func applyAlertSettings(_ values: [String: Any]) {
        let defaults = UserDefaults.standard
        func int(_ key: String) -> Int? { (values[key] as? NSNumber)?.intValue }
        func bool(_ key: String) -> Bool? { (values[key] as? NSNumber)?.boolValue }

        if let value = bool("highStepOn") { defaults.set(value, forKey: HighAlertConfig.stepEnabledKey) }
        if let value = int("highStep"), HighAlertConfig.stepChoices.contains(value) {
            defaults.set(value, forKey: HighAlertConfig.stepSizeKey)
        }
        if let value = bool("highTimeOn") { defaults.set(value, forKey: HighAlertConfig.timeEnabledKey) }
        if let value = int("highHours"), HighAlertConfig.hourChoices.contains(value) {
            defaults.set(value, forKey: HighAlertConfig.repeatHoursKey)
        }
        if let value = int("lowStep"), LowAlertConfig.stepChoices.contains(value) {
            defaults.set(value, forKey: LowAlertConfig.stepKey)
        }
        if let value = int("lowHold"), LowAlertConfig.holdChoices.contains(value) {
            defaults.set(value, forKey: LowAlertConfig.holdMinutesKey)
        }
        logAlertTelemetry(kind: .glucoseAlertSnoozed, payload: [
            "type": .string("settingsFromWatch"),
            "highStep": .double(Double(HighAlertConfig.current.step)),
            "highHours": .double(Double(HighAlertConfig.current.repeatHours)),
            "lowStep": .double(Double(LowAlertConfig.current.step)),
            "lowHold": .double(Double(LowAlertConfig.current.holdMinutes))
        ])
    }

    /// Buttons on a low alert notification.
    @MainActor private func handleLowAction(_ action: LowAlertAction) async {
        if let grams = action.rescueGrams {
            // Saved exactly as the phone's Rescue sheet and the watch do: never counted, never dosed for.
            // Logging a rescue also acknowledges the low (see registerAlertObservers).
            let saved = await serviceResolver?.resolve(GarminManager.self)?
                .storeRescueCarbs(grams: grams, at: Date(), source: "notification") ?? false
            if !saved {
                await acknowledgeLow(holdMinutes: nil, source: "rescueFailed")
            }
        } else {
            await acknowledgeLow(holdMinutes: nil, source: "gotIt")
        }
    }

    /// Writes one alert or snooze event to telemetry, so a repeated alert can be explained afterwards.
    private func logAlertTelemetry(kind: AlgorithmTelemetryEventKind, payload: [String: AlgorithmTelemetryJSONValue]) {
        AlertHistoryStore.shared.add(AlertHistoryEntry.describe(kind: kind, payload: payload))
        serviceResolver?.resolve(AlgorithmTelemetryManager.self)?.logEvent(AlgorithmTelemetryEvent(
            kind: kind,
            timestamp: Date(),
            windowId: nil,
            payload: payload
        ))
    }

    private func addRequest(
        identifier: Identifier,
        content: UNMutableNotificationContent,
        deleteOld: Bool = false,
        trigger: UNNotificationTrigger? = nil,
        messageType: MessageType = MessageType.other,
        messageSubtype: MessageSubtype = MessageSubtype.misc,
        action: NotificationAction = NotificationAction.none
    ) {
        let messageCont = MessageContent(
            content: content.body,
            type: messageType,
            subtype: messageSubtype,
            title: content.title,
            useAPN: false,
            trigger: trigger,
            action: action
        )
        var alertIdentifier = identifier.rawValue
        alertIdentifier = identifier == .pumpNotification ? alertIdentifier + content
            .title : (identifier == .alertMessageNotification ? alertIdentifier + content.body : alertIdentifier)
        if alertPermissionsChecker.notificationsDisabled {
            router.alertMessage.send(messageCont)
            return
        }
        // Checked before anything is removed: a reading that posts nothing (an ordinary in-range
        // reading with "only alarm limits") must not wipe a high or low alert off the phone's
        // notification list. Before, an alert vanished at the first reading back in range.
        guard router.allowNotify(messageCont, settingsManager.settings) else { return }
        if deleteOld {
            DispatchQueue.main.async {
                self.notificationCenter.removeDeliveredNotifications(withIdentifiers: [alertIdentifier])
                self.notificationCenter.removePendingNotificationRequests(withIdentifiers: [alertIdentifier])
            }
        }

        let request = UNNotificationRequest(identifier: alertIdentifier, content: content, trigger: trigger)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.notificationCenter.add(request) { error in
                if let error = error {
                    warning(.service, "Unable to addNotificationRequest", error: error)
                    return
                }

                debug(.service, "Sending \(identifier) notification for \(request.content.title)")
            }
        }
    }

    private var glucoseFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        if settingsManager.settings.units == .mmolL {
            formatter.minimumFractionDigits = 1
            formatter.maximumFractionDigits = 1
        }
        formatter.roundingMode = .halfUp
        return formatter
    }

    private var deltaFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        formatter.positivePrefix = "+"
        return formatter
    }
}

extension BaseUserNotificationsManager: alertMessageNotificationObserver {
    func alertMessageNotification(_ message: MessageContent) {
        let content = UNMutableNotificationContent()
        var identifier: Identifier = .alertMessageNotification

        if message.title == "" {
            switch message.type {
            case .info:
                content.title = String(localized: "Info", comment: "Info title")
            case .warning:
                content.title = String(localized: "Warning", comment: "Warning title")
            case .error:
                content.title = String(localized: "Error", comment: "Error title")
            default:
                content.title = message.title
            }
        } else {
            content.title = message.title
        }
        switch message.subtype {
        case .pump:
            if message.type == .info || message.type == .error {
                identifier = Identifier.alertMessageNotification
            } else {
                identifier = .pumpNotification
            }
        case .carb:
            identifier = .carbsRequiredNotification
        case .glucose:
            identifier = .glucoseNotification
        case .algorithm:
            if message.trigger != nil {
                identifier = message.content.contains(String(firstInterval)) ? Identifier.noLoopFirstNotification : Identifier
                    .noLoopSecondNotification
            } else {
                identifier = Identifier.alertMessageNotification
            }
        default:
            identifier = .alertMessageNotification
        }
        switch message.action {
        case .snooze:
            content.userInfo[NotificationAction.key] = NotificationAction.snooze.rawValue
        case .pumpConfig:
            content.userInfo[NotificationAction.key] = NotificationAction.pumpConfig.rawValue
        default: break
        }

        content.body = String(localized: "\(message.content)", comment: "Info message")
        content.sound = .default
        addRequest(
            identifier: identifier,
            content: content,
            deleteOld: true,
            trigger: message.trigger,
            messageType: message.type,
            messageSubtype: message.subtype,
            action: message.action
        )
    }
}

extension BaseUserNotificationsManager: pumpNotificationObserver {
    func pumpNotification(alert: AlertEntry) {
        let content = UNMutableNotificationContent()
        let alertUp = alert.alertIdentifier.uppercased()
        let typeMessage: MessageType
        if alertUp.contains("FAULT") || alertUp.contains("ERROR") {
            content.userInfo[NotificationAction.key] = NotificationAction.pumpConfig.rawValue
            typeMessage = .error
        } else {
            typeMessage = .warning
            guard settingsManager.settings.notificationsPump else { return }
        }
        content.title = alert.contentTitle ?? "Unknown"
        content.body = alert.contentBody ?? "Unknown"
        content.sound = .default
        addRequest(
            identifier: .pumpNotification,
            content: content,
            deleteOld: true,
            trigger: nil,
            messageType: typeMessage,
            messageSubtype: .pump,
            action: .pumpConfig
        )
    }

    func pumpRemoveNotification() {
        let identifier: Identifier = .pumpNotification
        DispatchQueue.main.async {
            self.notificationCenter.removeDeliveredNotifications(withIdentifiers: [identifier.rawValue])
            self.notificationCenter.removePendingNotificationRequests(withIdentifiers: [identifier.rawValue])
        }
    }

    /// Removes all glucose notifications (delivered and pending).
    /// Must be called from the main thread. Safe to call from @MainActor contexts.
    @MainActor private func removeGlucoseNotifications() {
        let identifier = Identifier.glucoseNotification.rawValue
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [identifier])
        notificationCenter.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}

extension BaseUserNotificationsManager: DeterminationObserver {
    func determinationDidUpdate(_ determination: Determination) {
        guard let carndRequired = determination.carbsReq else { return }
        notifyCarbsRequired(Int(carndRequired))
    }
}

extension BaseUserNotificationsManager: BolusFailureObserver {
    func bolusDidFail() {
        notifyBolusFailure()
    }
}

extension BaseUserNotificationsManager: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .badge, .sound, .list])
    }

    /// UNUserNotificationCenterDelegate method called when user interacts with a notification.
    /// This can be called off the main thread, so we ensure all work happens on @MainActor.
    ///
    /// For the action buttons the completion handler is called only after the work is done, so
    /// iOS does not suspend the app before a snooze, an acknowledgement or a rescue entry is saved.
    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let alertKind = userInfo[HighAlertPolicy.kindKey] as? String

        // "Still on?": turn the running override off, at his press. This ends the override,
        // exactly as cancelling it in the app or on the watch does.
        if actionID == OverrideReminderConfig.offAction {
            Task { @MainActor [weak self] in
                _ = await self?.serviceResolver?.resolve(GarminManager.self)?.cancelActiveOverride()
                completionHandler()
            }
            return
        }

        // Medication reminder. "Took all" logs every item of the group not yet logged today;
        // "Snooze 1 hour" asks again in an hour; a tap opens today's list. Records only.
        if let groupID = userInfo[MedStore.groupInfoKey] as? String {
            let now = Date()
            if actionID == MedStore.tookAllAction {
                if let group = MedStore.plan?.groups.first(where: { $0.id == groupID }) {
                    let left = MedStore.remaining(group, now: now).map(\.id)
                    serviceResolver?.resolve(GarminManager.self)?.logMeds(items: left, source: "phone", at: now)
                }
                MedStore.noteAnswered(groupID, now: now)
            } else if actionID == MedStore.snoozeAction {
                MedStore.snooze(groupID, until: now.addingTimeInterval(3600), now: now)
            } else {
                MedStore.noteAnswered(groupID, now: now)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let router = self.router
                    router?.mainSecondaryModalView.send(AnyView(NavigationStack {
                        MedicationsTodayView(onDone: { router?.mainSecondaryModalView.send(nil) })
                    }))
                }
            }
            completionHandler()
            return
        }

        // Low alert buttons: "Got it" and the rescue amounts.
        if let lowAction = LowAlertAction(rawValue: actionID) {
            Task { @MainActor [weak self] in
                await self?.handleLowAction(lowAction)
                completionHandler()
            }
            return
        }

        // "Did you eat?" buttons: labels only.
        if let riseAction = RiseCheckAction(rawValue: actionID) {
            Task { @MainActor [weak self] in
                await self?.handleRiseAction(riseAction)
                completionHandler()
            }
            return
        }

        // High alert buttons: quiet highs only, for whole hours.
        if let highAction = HighSnoozeAction(rawValue: actionID) {
            Task { @MainActor [weak self] in
                await self?.applyHighSnooze(for: TimeInterval(highAction.hours * 3600), step: nil)
                completionHandler()
            }
            return
        }

        // Handle quick snooze actions (from notification action buttons)
        if let quickAction = NotificationResponseAction(rawValue: actionID) {
            Task { @MainActor [weak self] in
                if alertKind == HighAlertPolicy.kindHigh {
                    await self?.applyHighSnooze(for: quickAction.duration, step: nil)
                } else {
                    await self?.applySnooze(for: quickAction.duration)
                }
                completionHandler()
            }
            return
        }

        // Handle other notification actions (e.g., tapping notification body)
        guard let actionRaw = userInfo[NotificationAction.key] as? String,
              let action = NotificationAction(rawValue: actionRaw)
        else {
            completionHandler()
            return
        }

        // Ensure UI operations happen on main thread using Task for consistency
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            switch action {
            case .snooze:
                self.router.mainModalScreen.send(.snooze)
            case .ate:
                self.router.mainModalScreen.send(.treatmentView)
            case .pumpConfig:
                let messageCont = MessageContent(
                    content: response.notification.request.content.body,
                    type: MessageType.other,
                    subtype: .pump,
                    useAPN: false,
                    action: .pumpConfig
                )
                self.router.alertMessage.send(messageCont)
            default: break
            }
        }
        completionHandler()
    }
}

// MARK: - Shared alert plumbing

extension Notification.Name {
    /// Posted whenever rescue carbs are logged (phone sheet, watch, or notification button).
    static let trioRescueCarbsLogged = Notification.Name("Trio.rescueCarbsLogged")
}

/// How alerts reach the wearer.
enum AlertDeliveryConfig {
    static let watchFirstKey = "AlertDelivery.watchFirst"
    /// How long the phone notification waits for the watch app to say it showed the alert.
    static let watchWait: TimeInterval = 10

    /// Offer alerts to the Trio Log watch app first and skip the phone notification if it shows them.
    static var watchFirst: Bool {
        (UserDefaults.standard.object(forKey: watchFirstKey) as? Bool) ?? true
    }
}

/// Night hours: only critical alerts get through.
struct NightConfig {
    static let enabledKey = "AlertNight.enabled"
    static let startHourKey = "AlertNight.startHour"
    static let endHourKey = "AlertNight.endHour"

    static let lowLineKey = "AlertNight.lowLine"
    static let compressionGuardKey = "AlertNight.compressionGuard"
    static let lowLineDefault = 65

    /// At night a low alerts only below this, and only if still falling or not recovering.
    /// Separate from the low glucose alarm limit, which is the daytime line.
    static var lowLine: Int {
        min(max((UserDefaults.standard.object(forKey: lowLineKey) as? Int) ?? lowLineDefault, 55), 80)
    }

    /// Compression guard: a sensor that is lain on reads a sudden drop from a flat line. At
    /// night one such reading is not alerted; the next reading decides. Never applied under
    /// `compressionFloor`.
    static var compressionGuard: Bool { (UserDefaults.standard.object(forKey: compressionGuardKey) as? Bool) ?? true }
    static let compressionDrop = 20
    static let compressionFlat = 6
    static let compressionFloor = 55

    /// A drop of `compressionDrop` or more in one reading, straight after two readings within
    /// `compressionFlat` of each other.
    static func looksLikeCompression(_ r: LowReadings) -> Bool {
        guard compressionGuard, r.g0 >= compressionFloor, let g1 = r.g1, let g2 = r.g2 else { return false }
        return g1 - r.g0 >= compressionDrop && abs(g1 - g2) <= compressionFlat
    }
    /// At night a high alerts only after this long above `highLine`.
    static let highLine = 250
    static let highHours = 3
    /// "Not recovering": this long below `lowLine` without turning up.
    static let lowNotRecoveringAfter: TimeInterval = 15 * 60

    var enabled = true
    var startHour = 21
    var endHour = 7

    static var current: NightConfig {
        let defaults = UserDefaults.standard
        var config = NightConfig()
        if let value = defaults.object(forKey: enabledKey) as? Bool { config.enabled = value }
        if let value = defaults.object(forKey: startHourKey) as? Int, (0 ... 23).contains(value) { config.startHour = value }
        if let value = defaults.object(forKey: endHourKey) as? Int, (0 ... 23).contains(value) { config.endHour = value }
        return config
    }

    func isNight(_ date: Date) -> Bool {
        guard enabled, startHour != endHour else { return false }
        let hour = Calendar.current.component(.hour, from: date)
        if startHour < endHour {
            return hour >= startHour && hour < endHour
        }
        return hour >= startHour || hour < endHour
    }
}

// MARK: - High alert episodes

/// Settings for repeated high alerts. Stored in UserDefaults under these keys,
/// which the notification settings screen edits directly.
struct HighAlertConfig {
    static let stepEnabledKey = "HighAlert.stepEnabled"
    static let stepSizeKey = "HighAlert.stepSize"
    static let timeEnabledKey = "HighAlert.timeEnabled"
    static let repeatHoursKey = "HighAlert.repeatHours"

    static let stepChoices = [25, 50, 75, 100]
    static let hourChoices = Array(1 ... 8)

    /// Alert again when glucose is this far above the last alerted value. Breaks through a snooze.
    var stepEnabled = true
    var step = 50
    /// Alert again when still high after this long and not coming down.
    var timeEnabled = true
    var repeatHours = 2

    static var current: HighAlertConfig {
        let defaults = UserDefaults.standard
        var config = HighAlertConfig()
        if let value = defaults.object(forKey: stepEnabledKey) as? Bool { config.stepEnabled = value }
        if let value = defaults.object(forKey: stepSizeKey) as? Int, stepChoices.contains(value) { config.step = value }
        if let value = defaults.object(forKey: timeEnabledKey) as? Bool { config.timeEnabled = value }
        if let value = defaults.object(forKey: repeatHoursKey) as? Int, hourChoices.contains(value) { config.repeatHours = value }
        return config
    }
}

/// What the alert logic remembers about the current high.
struct HighAlertState: Codable, Equatable {
    /// A high is in progress.
    var active = false
    /// Glucose at the last high alert (or the highest seen while alerts were held back).
    var lastAlertValue = 0
    var lastAlertDate = Date.distantPast
    /// No time-based repeat before this. Set after each alert and by a snooze.
    var quietUntil = Date.distantPast
    /// End of a snooze the user set (as opposed to the quiet period after an alert).
    var snoozeUntil = Date.distantPast
    /// Step chosen for that snooze: nil uses the setting, 0 means no step alerts during it.
    var snoozeStep: Int?
    /// When glucose first dropped back under the high limit, if it has.
    var belowSince: Date?
    /// Since when glucose has been above the night-time "very high" line.
    var veryHighSince: Date?
}

enum HighAlertReason: String {
    case crossed
    case step
    case time
    case nightPersistent

    func text(config: HighAlertConfig) -> String {
        switch self {
        case .crossed:
            return "Above your high limit."
        case .step:
            return "Up \(config.step) mg/dL or more since the last alert."
        case .time:
            return "Still high after the repeat time."
        case .nightPersistent:
            return "Above \(NightConfig.highLine) for \(NightConfig.highHours) hours."
        }
    }

    /// Short form for the watch.
    func shortText(config: HighAlertConfig) -> String {
        switch self {
        case .crossed:
            return "above limit"
        case .step:
            return "up \(config.step)+"
        case .time:
            return "still high"
        case .nightPersistent:
            return "\(NightConfig.highHours) h above \(NightConfig.highLine)"
        }
    }
}

enum HighAlertPolicy {
    static let kindKey = "alertKind"
    static let kindHigh = "high"
    /// A high has ended once glucose has stayed under the limit this long,
    /// so hovering at the limit does not start a new high each time.
    static let endAfter: TimeInterval = 15 * 60

    /// Decides whether this reading warrants a high alert, and updates `state`.
    /// Returns nil when there is nothing new to say.
    static func evaluate(
        state: inout HighAlertState,
        config: HighAlertConfig,
        value: Int,
        isHigh: Bool,
        falling: Bool,
        night: Bool,
        now: Date
    ) -> HighAlertReason? {
        if value > NightConfig.highLine {
            if state.veryHighSince == nil { state.veryHighSince = now }
        } else {
            state.veryHighSince = nil
        }

        guard isHigh else {
            if state.active {
                if let belowSince = state.belowSince {
                    if now.timeIntervalSince(belowSince) >= endAfter {
                        state.active = false
                        state.belowSince = nil
                    }
                } else {
                    state.belowSince = now
                }
            }
            return nil
        }

        state.belowSince = nil
        let quiet = state.quietUntil > now
        let repeatInterval = TimeInterval(config.repeatHours * 3600)

        if night {
            // Night: a high wakes the wearer only after hours above the very-high line.
            var persistent = false
            if let since = state.veryHighSince {
                persistent = now.timeIntervalSince(since) >= TimeInterval(NightConfig.highHours * 3600)
            }
            if !state.active {
                state.active = true
                state.lastAlertValue = value
            }
            guard persistent, !quiet else {
                // Held back: remember the worst so morning steps count from it.
                state.lastAlertValue = max(state.lastAlertValue, value)
                return nil
            }
            state.lastAlertValue = value
            state.lastAlertDate = now
            state.quietUntil = now.addingTimeInterval(repeatInterval)
            return .nightPersistent
        }

        // A snooze can carry its own step (or none).
        var stepEnabled = config.stepEnabled
        var step = config.step
        if state.snoozeUntil > now, let snoozeStep = state.snoozeStep {
            stepEnabled = snoozeStep > 0
            step = snoozeStep
        }

        func recordAlert() {
            state.lastAlertValue = value
            state.lastAlertDate = now
            if config.timeEnabled {
                // Never shortens a longer snooze that is already running.
                state.quietUntil = max(state.quietUntil, now.addingTimeInterval(repeatInterval))
            }
        }

        if !state.active {
            state.active = true
            if quiet {
                // Snoozed: the new high starts silently and steps count from here.
                state.lastAlertValue = value
                return nil
            }
            recordAlert()
            return .crossed
        }

        if stepEnabled, value >= state.lastAlertValue + step {
            recordAlert()
            return .step
        }

        if config.timeEnabled, !quiet, !falling {
            recordAlert()
            return .time
        }

        return nil
    }
}

/// Buttons on a high alert notification: quiet highs for whole hours.
enum HighSnoozeAction: String, CaseIterable {
    case hours1 = "Trio.high.snooze1"
    case hours2 = "Trio.high.snooze2"
    case hours4 = "Trio.high.snooze4"
    case hours8 = "Trio.high.snooze8"

    var hours: Int {
        switch self {
        case .hours1: return 1
        case .hours2: return 2
        case .hours4: return 4
        case .hours8: return 8
        }
    }

    var title: String {
        hours == 1 ? "Quiet 1 hour" : "Quiet \(hours) hours"
    }
}

// MARK: - Low alert levels

/// Settings for the three-level low alerts.
struct LowAlertConfig {
    static let levelsEnabledKey = "LowAlert.levelsEnabled"
    static let stepKey = "LowAlert.step"
    static let holdMinutesKey = "LowAlert.holdMinutes"

    static let stepChoices = [5, 10, 15, 20]
    static let holdChoices = [10, 15, 20, 25, 30]
    /// A low can never be quieted for longer than this.
    static let maxSnoozeMinutes = 30

    /// Off restores Trio's original low alarm (every reading below the limit).
    var levelsEnabled = true
    /// After acknowledging, alert again once glucose is this far below the acknowledged
    /// value (or below the low limit, whichever is lower).
    var step = 10
    /// After acknowledging or logging a rescue: how long before "still low, not rising" is checked.
    var holdMinutes = 20

    static var current: LowAlertConfig {
        let defaults = UserDefaults.standard
        var config = LowAlertConfig()
        if let value = defaults.object(forKey: levelsEnabledKey) as? Bool { config.levelsEnabled = value }
        if let value = defaults.object(forKey: stepKey) as? Int, stepChoices.contains(value) { config.step = value }
        if let value = defaults.object(forKey: holdMinutesKey) as? Int, holdChoices.contains(value) { config.holdMinutes = value }
        return config
    }
}

struct LowSample {
    let date: Date
    let value: Int
}

/// Glucose now and about 5, 10, 15 and 30 minutes ago (nil where no reading is close enough).
struct LowReadings {
    let g0: Int
    let g1: Int?
    let g2: Int?
    let g3: Int?
    let g6: Int?
    /// Minutes since the most recent reading under 70 in the last hour and a half, if any.
    var lastLowMinutesAgo: Int?

    init(g0: Int, g1: Int?, g2: Int?, g3: Int?, g6: Int?) {
        self.g0 = g0
        self.g1 = g1
        self.g2 = g2
        self.g3 = g3
        self.g6 = g6
    }

    /// `samples` newest first.
    init(latest: Int, samples: [LowSample]) {
        let newest = samples.first?.date
        func at(_ minutes: Double) -> Int? {
            guard let newest else { return nil }
            var bestOffset = Double.greatestFiniteMagnitude
            var bestValue: Int?
            for sample in samples {
                let offset = abs(newest.timeIntervalSince(sample.date) - minutes * 60)
                if offset <= 150, offset < bestOffset {
                    bestOffset = offset
                    bestValue = sample.value
                }
            }
            return bestValue
        }
        self.init(g0: latest, g1: at(5), g2: at(10), g3: at(15), g6: at(30))
        if let newest, let low = samples.first(where: { $0.value < 70 }) {
            lastLowMinutesAgo = Int(newest.timeIntervalSince(low.date) / 60)
        }
    }
}

/// What the alert logic remembers about the current low.
struct LowAlertState: Codable, Equatable {
    /// A low (or a warning of one) is in progress.
    var active = false
    /// Highest level alerted so far in this low.
    var level = 0
    var acknowledged = false
    /// Glucose when it was acknowledged.
    var ackValue = 0
    /// End of the hold-off after acknowledging.
    var quietUntil = Date.distantPast
    var lastValue = 0
    /// Since when no level has applied; the low ends after `LowAlertPolicy.endAfter` of that.
    var clearSince: Date?
    /// Since when glucose has been below the night-time critical line.
    var nightLowSince: Date?
    /// Reading the last alert was sent for, so one reading alerts once.
    var lastAlertToken = ""
    /// The level the latest reading calls for by itself (0 = none). The watch closes its
    /// low alert screen when this returns to 0.
    var currentLevel: Int?
    /// This reading shows a CONFIRMED low, not a predicted one, so it may hold meal insulin.
    /// A prediction alerts and nothing more: the projection rule's own hit rate is about 43%,
    /// and on 31 December 2026 three predictions held a meal bolus for 45 minutes while the
    /// loop forecast 500. See `LowAlertPolicy.holdReasons`.
    var holdWorthy: Bool?
    /// The hold-off was started by logging rescue carbs, so they are given time to work.
    var carbsHold: Bool?
    /// Glucose and time of the last low alert sent, and whether the watch showed it. They decide
    /// whether an alert not yet acknowledged is repeated.
    var alertValue: Int?
    var alertAt: Date?
    var seen: Bool?
}

enum LowAlertReason: String {
    case headsUp
    case likelyLow
    case belowLine
    case fastFall
    case repeatUnacknowledged
    case stillFalling
    case notRecovering
    /// A low that starts when rescue carbs or a meal label were logged just before.
    case carbsOnBoard
}

struct LowAlertDecision {
    let level: Int
    let reason: LowAlertReason
    /// For `.carbsOnBoard`: when those carbs were logged.
    var carbsAt: Date?
    /// For `.stillFalling`: rescue carbs were logged for this low and it kept falling anyway.
    var afterCarbs = false

    var title: String {
        switch reason {
        case .headsUp:
            return "Level 1: heads up, may go low"
        case .likelyLow:
            return "Level 2: low likely, eat"
        case .belowLine:
            return "Level 2: low, eat"
        case .fastFall:
            return "Level 3: dropping fast, eat now"
        case .repeatUnacknowledged:
            return level >= 3 ? "Level 3: dropping fast, eat now" : "Level 2: low, eat"
        case .stillFalling:
            return afterCarbs ? "Level \(level): still falling after carbs" : "Level \(level): still falling"
        case .notRecovering:
            return "Level \(level): still low, not rising"
        case .carbsOnBoard:
            return "Level \(level): low, carbs already logged"
        }
    }

    func detail(value: Int, state: LowAlertState, config: LowAlertConfig) -> String {
        switch reason {
        case .headsUp:
            return "Falling. Could be low in 15 to 30 minutes."
        case .likelyLow:
            return "Likely to go low soon."
        case .belowLine:
            return "Below your low limit."
        case .fastFall:
            return "Large drops at a low level."
        case .repeatUnacknowledged:
            return "Not acknowledged yet."
        case .stillFalling:
            return afterCarbs
                ? "Lower than when you logged rescue carbs. Consider more."
                : "Down \(config.step) or more since you acknowledged."
        case .notRecovering:
            return "Still low after the hold-off and not rising."
        case .carbsOnBoard:
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            let when = carbsAt.map { " at " + formatter.string(from: $0) } ?? ""
            return "Carbs logged\(when). You will hear again only if you keep falling or are not recovering."
        }
    }
}

enum LowAlertPolicy {
    static let kindLow = "low"
    /// The low is over once no level has applied for this long.
    static let endAfter: TimeInterval = 30 * 60
    /// Below this, nothing holds an alert back: not the hold-off after rescue carbs, not a rise.
    static let urgentLine = 55
    /// A reading this much above the one before counts as rising.
    static let risingBy = 3

    /// Glucose-only model of "below 70 within about 40 minutes", fitted on the owner's record
    /// (logistic regression; inputs: glucose and its change over 5, 15 and 30 minutes). Valid
    /// for glucose from 70 up to 160. On held-out days: level 1 (0.25) about 2.2 alerts a day,
    /// 37% followed by a reading under 70; level 2 (0.5) about 0.75 a day, 55%.
    static let riskIntercept = 4.9925
    static let riskGlucose = -0.08656
    static let riskSlope5 = -0.04916
    static let riskSlope15 = -0.0753
    static let riskSlope30 = -0.11583
    static let riskCurve = 0.00496
    static let level1Risk = 0.25
    static let level2Risk = 0.5

    /// Level 2 by projection: only looked at below this glucose.
    /// Reasons that describe a low actually seen, as opposed to one predicted. Only these may
    /// hold meal insulin; `.likelyLow` and `.headsUp` alert and do nothing else.
    static let holdReasons: Set<LowAlertReason> = [.belowLine, .fastFall, .stillFalling, .notRecovering, .carbsOnBoard]

    static let projectionCeiling = 85
    /// A 15-minute drop this big counts as a real fall even when 30 minutes ago was no higher.
    static let projectionFall = 10

    /// Level 3: falling two readings in a row under this glucose...
    static let fastFallCeiling = 110
    /// ...and the last drop, repeated twice more, would end under this.
    static let fastFallTarget = 55

    static func risk(_ r: LowReadings) -> Double? {
        guard r.g0 >= 70, r.g0 < 160, let g1 = r.g1, let g3 = r.g3, let g6 = r.g6 else { return nil }
        let s5 = Double(r.g0 - g1)
        let s15 = Double(r.g0 - g3) / 3
        let s30 = Double(r.g0 - g6) / 6
        let z = riskIntercept + riskGlucose * Double(r.g0) + riskSlope5 * s5 + riskSlope15 * s15
            + riskSlope30 * s30 + riskCurve * (s15 - s30)
        return 1 / (1 + exp(-z))
    }

    /// The level this reading calls for by itself, ignoring what has already been alerted.
    static func currentLevel(_ r: LowReadings, lowLine: Int) -> LowAlertDecision? {
        if let g1 = r.g1, let g2 = r.g2, r.g0 < fastFallCeiling, r.g0 < g1, g1 < g2,
           r.g0 + 2 * (r.g0 - g1) < fastFallTarget
        {
            return LowAlertDecision(level: 3, reason: .fastFall)
        }
        // Below the limit, not at it: with a low limit of 70, 70 is not a low. `notRecovering`
        // below and `repeats` use the same boundary, and PlanEngine already triggers on `< lowBG`.
        if r.g0 < lowLine {
            return LowAlertDecision(level: 2, reason: .belowLine)
        }
        // On course to reach the low limit within 15 minutes, from close to it. Added
        // 2026-11-30 after a steady fall from 87 to 72 drew no level 2: the risk model alone
        // stays under 0.5 near 70. On the owner's record this takes predictive level 2 alerts
        // from 0.2 to 0.8 a day (43% followed by a reading under 70) without adding to the
        // daily total, because they replace later alerts.
        // ...and the fall has to be real, not a wobble inside a plateau. Either lower than half
        // an hour ago, or a clear drop over the last 15 minutes. Without this, 74 after an hour
        // of 74 to 82 projected to 66 and alerted (31 December 2026, 14:11); with only the first
        // clause, a rise and fall back to the line (70, 76, 82, 80, 78, 74, 70) would be missed.
        if let g3 = r.g3, r.g0 < projectionCeiling, r.g0 + (r.g0 - g3) <= lowLine,
           (r.g6.map { r.g0 < $0 } ?? true) || r.g0 <= g3 - projectionFall
        {
            return LowAlertDecision(level: 2, reason: .likelyLow)
        }
        if let p = risk(r) {
            if p >= level2Risk { return LowAlertDecision(level: 2, reason: .likelyLow) }
            if p >= level1Risk { return LowAlertDecision(level: 1, reason: .headsUp) }
        }
        return nil
    }

    /// Decides whether this reading warrants a low alert, and updates `state`.
    ///
    /// - Before acknowledging: each level alerts when first reached; levels 2 and 3 repeat as
    ///   `repeats` allows until acknowledged; level 1 alerts once.
    /// - After acknowledging: quiet, except for a further fall of `config.step` below the
    ///   acknowledged value (or below the low limit, whichever is lower), and a check at the end
    ///   of the hold-off for "still low and not rising".
    /// - At night: only below `NightConfig.lowLine`, and only while still falling or not recovering.
    static func evaluate(
        state: inout LowAlertState,
        config: LowAlertConfig,
        readings r: LowReadings,
        lowLine: Int,
        night: Bool,
        token: String,
        now: Date
    ) -> LowAlertDecision? {
        let decision = decide(
            state: &state, config: config, readings: r, lowLine: lowLine, night: night, token: token, now: now
        )
        if decision != nil {
            state.alertValue = r.g0
            state.alertAt = now
            state.seen = false
        }
        return decision
    }

    /// A fall of this much since the last alert is news worth repeating.
    static let repeatFall = 5
    /// Under the low limit, an alert the watch has shown is repeated after this long without recovery.
    static let repeatSeenAfter: TimeInterval = 15 * 60

    /// Whether an alert not yet acknowledged is said again on this reading.
    /// At or above the low limit: only after a further fall (2026-12-05: repeated at 73 and flat,
    /// five minutes after the first). Under it: every reading until a device has shown it; once
    /// shown, only after a further fall or `repeatSeenAfter` without recovery.
    static func repeats(state: LowAlertState, g0: Int, lowLine: Int, now: Date) -> Bool {
        let fell = state.alertValue.map { g0 <= $0 - repeatFall } ?? true
        if fell { return true }
        if g0 >= lowLine { return false }
        guard state.seen ?? false else { return true }
        return state.alertAt.map { now.timeIntervalSince($0) >= repeatSeenAfter } ?? true
    }

    private static func decide(
        state: inout LowAlertState,
        config: LowAlertConfig,
        readings r: LowReadings,
        lowLine: Int,
        night: Bool,
        token: String,
        now: Date
    ) -> LowAlertDecision? {
        state.lastValue = r.g0

        if r.g0 < NightConfig.lowLine {
            if state.nightLowSince == nil { state.nightLowSince = now }
        } else {
            state.nightLowSince = nil
        }

        guard let current = currentLevel(r, lowLine: lowLine) else {
            state.currentLevel = 0
            state.holdWorthy = false
            if state.active {
                if let clearSince = state.clearSince {
                    if now.timeIntervalSince(clearSince) >= endAfter {
                        let nightLowSince = state.nightLowSince
                        state = LowAlertState()
                        state.lastValue = r.g0
                        state.nightLowSince = nightLowSince
                    }
                } else {
                    state.clearSince = now
                }
            }
            return nil
        }
        state.clearSince = nil
        state.currentLevel = current.level
        state.holdWorthy = holdReasons.contains(current.reason)

        // Night gate.
        var allowed = true
        if night {
            allowed = false
            if r.g0 < NightConfig.lowLine, NightConfig.looksLikeCompression(r) {
                // One sudden drop from a flat line: wait for the next reading.
                allowed = false
            } else if r.g0 < NightConfig.lowLine {
                if let g1 = r.g1, r.g0 < g1 {
                    allowed = true // still falling
                } else if let since = state.nightLowSince,
                          now.timeIntervalSince(since) >= NightConfig.lowNotRecoveringAfter
                {
                    if let g2 = r.g2 {
                        allowed = r.g0 <= g2 // not recovering
                    } else {
                        allowed = true
                    }
                }
            }
        }
        guard allowed else { return nil }

        let newReading = token != state.lastAlertToken

        if !state.active {
            state.active = true
            state.level = current.level
            state.acknowledged = false
            state.lastAlertToken = token
            return current
        }

        if !state.acknowledged {
            if current.level > state.level {
                state.level = current.level
                state.lastAlertToken = token
                return current
            }
            if current.level >= 2, state.level >= 2, newReading {
                // Coming back up: there is nothing to repeat, unless it is still very low.
                // (2026-12-01: "Level 3: dropping fast" was repeated at 70 and rising 13.)
                if let g1 = r.g1, r.g0 >= g1 + risingBy, r.g0 >= urgentLine {
                    return nil
                }
                guard repeats(state: state, g0: r.g0, lowLine: lowLine, now: now) else { return nil }
                state.lastAlertToken = token
                // Worded for what this reading shows, not for the worst moment of the low.
                return LowAlertDecision(level: current.level, reason: .repeatUnacknowledged)
            }
            return nil
        }

        // Acknowledged: only a further fall, or no recovery by the end of the hold-off.
        // After rescue carbs the hold-off is kept even through a further fall, because the
        // carbs need that long to act; only a reading under the urgent line breaks it.
        // (2026-12-01: 15 g logged at 79, alert at 60 sixteen minutes later.)
        let carbsWorking = (state.carbsHold ?? false) && now < state.quietUntil && r.g0 >= urgentLine
        var stillGoingDown = true
        if let g1 = r.g1 { stillGoingDown = r.g0 < g1 + risingBy }
        if r.g0 <= min(state.ackValue, lowLine) - config.step, !carbsWorking, stillGoingDown || r.g0 < urgentLine {
            state.acknowledged = false
            state.level = max(state.level, current.level, 2)
            state.lastAlertToken = token
            state.holdWorthy = true
            var decision = LowAlertDecision(level: state.level, reason: .stillFalling)
            decision.afterCarbs = state.carbsHold ?? false
            return decision
        }

        var notRising = true
        if let g2 = r.g2 { notRising = r.g0 <= g2 }
        if now >= state.quietUntil, r.g0 < lowLine, notRising {
            // Checked again after another hold-off if it stays this way.
            state.quietUntil = now.addingTimeInterval(TimeInterval(config.holdMinutes * 60))
            // The carbs have had their time; from here a further fall alerts as usual.
            state.carbsHold = false
            state.level = max(state.level, 2)
            state.lastAlertToken = token
            state.holdWorthy = true
            return LowAlertDecision(level: state.level, reason: .notRecovering)
        }

        return nil
    }

    static func acknowledge(state: inout LowAlertState, holdMinutes: Int, now: Date, afterCarbs: Bool = false) {
        guard state.active else { return }
        state.acknowledged = true
        // Opening Trio right before logging the carbs must not lose the carb hold.
        state.carbsHold = afterCarbs || ((state.carbsHold ?? false) && now < state.quietUntil)
        state.ackValue = state.lastValue
        state.quietUntil = now.addingTimeInterval(TimeInterval(holdMinutes * 60))
    }
}

/// Buttons on a low alert notification.
enum LowAlertAction: String, CaseIterable {
    case gotIt = "Trio.low.gotIt"
    case rescue10 = "Trio.low.rescue10"
    case rescue15 = "Trio.low.rescue15"
    case rescue20 = "Trio.low.rescue20"
    case rescue30 = "Trio.low.rescue30"

    var rescueGrams: Int? {
        switch self {
        case .gotIt: return nil
        case .rescue10: return 10
        case .rescue15: return 15
        case .rescue20: return 20
        case .rescue30: return 30
        }
    }

    var title: String {
        if let grams = rescueGrams {
            return "Rescue \(grams) g"
        }
        return "Got it"
    }
}

extension NotificationCategoryFactory {
    static func createHighAlertCategory() -> UNNotificationCategory {
        let actions = HighSnoozeAction.allCases.map { action in
            UNNotificationAction(identifier: action.rawValue, title: action.title, options: [])
        }
        return UNNotificationCategory(
            identifier: NotificationCategoryIdentifier.trioHighAlert.rawValue,
            actions: actions,
            intentIdentifiers: [],
            options: []
        )
    }

    static func createLowAlertCategory() -> UNNotificationCategory {
        let actions = LowAlertAction.allCases.map { action in
            UNNotificationAction(identifier: action.rawValue, title: action.title, options: [])
        }
        return UNNotificationCategory(
            identifier: NotificationCategoryIdentifier.trioLowAlert.rawValue,
            actions: actions,
            intentIdentifiers: [],
            options: []
        )
    }
}

// MARK: - Alert status line and alert history (display only)

/// What Trio's main screen shows about alerts and watch activity: one short line at a time,
/// and nothing when there is nothing to say.
final class AlertStatusStore: ObservableObject {
    static let shared = AlertStatusStore()

    /// State of the low or high alert, "" when none is active.
    @Published private(set) var alertLine = ""
    /// "low" or "high", for the colour.
    @Published private(set) var alertKind = ""
    /// The last thing done from the watch ("Watch: rescue 15 g"), shown for a few minutes.
    @Published private(set) var activityLine = ""
    @Published private(set) var activityDate = Date.distantPast

    /// How long a watch activity line stays on the main screen.
    static let activityShownFor: TimeInterval = 10 * 60

    private init() {}

    func setAlert(line: String, kind: String) {
        DispatchQueue.main.async {
            if self.alertLine != line { self.alertLine = line }
            if self.alertKind != kind { self.alertKind = kind }
        }
    }

    func noteActivity(_ text: String) {
        DispatchQueue.main.async {
            self.activityLine = text
            self.activityDate = Date()
        }
    }
}

/// One line of the alert history.
struct AlertHistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    let date: Date
    let title: String
    let detail: String

    /// Turns an alert or snooze telemetry event into words.
    static func describe(kind: AlgorithmTelemetryEventKind, payload: [String: AlgorithmTelemetryJSONValue]) -> AlertHistoryEntry {
        func text(_ key: String) -> String {
            if case let .string(value)? = payload[key] { return value }
            return ""
        }
        func number(_ key: String) -> Double? {
            switch payload[key] {
            case let .double(value)?: return value
            case let .int(value)?: return Double(value)
            default: return nil
            }
        }
        let type = text("type")
        let reason = text("reason")
        let glucose = number("bg").map { "Glucose \(Int($0))" } ?? ""
        var title = type
        var detail = glucose

        if kind == .glucoseAlertSent {
            switch type {
            case "low":
                let level = number("level").map { "level \(Int($0))" } ?? ""
                let why: [String: String] = [
                    "headsUp": "heads up, may go low",
                    "likelyLow": "low likely",
                    "belowLine": "below your low limit",
                    "fastFall": "dropping fast",
                    "repeatUnacknowledged": "repeat, not acknowledged",
                    "stillFalling": "still falling after you acknowledged",
                    "notRecovering": "still low, not rising",
                    "carbsOnBoard": "carbs already logged",
                    "low": "original low alarm"
                ]
                title = "Low \(level): \(why[reason] ?? reason)"
            case "high":
                let why: [String: String] = [
                    "crossed": "above your high limit",
                    "step": "risen a further step",
                    "time": "still high after the repeat time",
                    "nightPersistent": "high for hours overnight"
                ]
                title = "High: \(why[reason] ?? reason)"
            case "rise":
                title = "Did you eat?"
            case "watchSeen":
                title = "Shown on the watch"
                detail = "The phone notification was cancelled."
            case "podChange":
                title = "Pod change reminder"
                detail = ""
            default:
                break
            }
        } else if kind == .glucoseAlertSnoozed {
            let minutes = number("minutes").map { Int($0) } ?? 0
            let source = text("source")
            switch type {
            case "low":
                let how: [String: String] = [
                    "rescue": "rescue carbs logged",
                    "gotIt": "Got it on the phone",
                    "watch": "on the watch",
                    "watchSnooze": "quiet set on the watch",
                    "openedTrio": "Trio opened",
                    "snoozeScreen": "snooze screen"
                ]
                title = "Low acknowledged: \(how[source] ?? source)"
                detail = [glucose, "quiet \(minutes) min"].filter { !$0.isEmpty }.joined(separator: ", ")
            case "high":
                title = minutes > 0 ? "Highs quiet for \(minutes / 60) h" : "High snooze cancelled"
                detail = ""
            case "general":
                title = "Snoozed for \(minutes) min"
                detail = ""
            case "riseSkipped":
                title = "\"Did you eat?\" skipped on the watch"
                detail = ""
            case "settingsFromWatch":
                title = "Alert settings changed from the watch"
                detail = ""
            default:
                break
            }
        }
        return AlertHistoryEntry(date: Date(), title: title, detail: detail)
    }
}

/// The last alerts and how they were answered, for the Alert History screen.
/// Display only; telemetry remains the long-term record.
final class AlertHistoryStore: ObservableObject {
    static let shared = AlertHistoryStore()

    @Published private(set) var entries: [AlertHistoryEntry] = []

    private let defaultsKey = "AlertHistoryStore.entries"
    private let keep = 200

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([AlertHistoryEntry].self, from: data)
        {
            entries = saved
        }
    }

    func add(_ entry: AlertHistoryEntry) {
        DispatchQueue.main.async {
            var updated = self.entries
            updated.insert(entry, at: 0)
            if updated.count > self.keep {
                updated.removeLast(updated.count - self.keep)
            }
            self.entries = updated
            if let data = try? JSONEncoder().encode(updated) {
                UserDefaults.standard.set(data, forKey: self.defaultsKey)
            }
        }
    }
}

// MARK: - "Did you eat?" check-in

/// Asks on the watch (or the phone) when glucose is climbing fast and nothing explains it.
/// The answer is a label for the record; this never doses.
struct RiseCheckConfig {
    static let enabledKey = "RiseCheck.enabled"
    static let sensitivityKey = "RiseCheck.sensitivity"

    var enabled = true
    /// 0 = standard, 1 = asks more readily, 2 = asks less.
    var sensitivity = 0

    static var current: RiseCheckConfig {
        let defaults = UserDefaults.standard
        var config = RiseCheckConfig()
        if let value = defaults.object(forKey: enabledKey) as? Bool { config.enabled = value }
        if let value = defaults.object(forKey: sensitivityKey) as? Int, (0 ... 2).contains(value) { config.sensitivity = value }
        return config
    }

    /// (rise on the last reading, rise over 15 minutes), mg/dL.
    var thresholds: (Int, Int) {
        switch sensitivity {
        case 1: return (8, 15)
        case 2: return (12, 24)
        default: return (10, 18)
        }
    }
}

struct RiseCarbEntry {
    let date: Date
    let isRescue: Bool
}

struct RisePrompt {
    let lowMinutesAgo: Int?
    let rescueLogged: Bool

    var detail: String {
        if let lowMinutesAgo {
            return "You were low \(lowMinutesAgo) minutes ago. Rescue carbs, or a meal?"
        }
        return "No carbs logged in the last 2 hours."
    }

    var watchText: String {
        if let lowMinutesAgo {
            return "Low \(lowMinutesAgo) min ago. Ate?"
        }
        return "Did you eat?"
    }
}

enum RiseCheckPolicy {
    static let kindRise = "rise"
    /// At most one question per rise.
    static let minimumGap: TimeInterval = 90 * 60
    /// Carbs or a label this recent explain the rise.
    static let explainedWindow: TimeInterval = 2 * 3600
    /// Not asked below this: a climb back from a low to normal is not the target.
    static let floor = 110

    /// Standard rule, measured on the owner's record (daytime, one ask per 90 minutes, no
    /// carbs in the 2 hours before): about 1.9 asks a day; 60% went on to rise 30 mg/dL or
    /// more within the hour; 35% were followed by a carb entry within 90 minutes.
    static func isRising(_ r: LowReadings, config: RiseCheckConfig) -> Bool {
        guard let g1 = r.g1, let g2 = r.g2, let g3 = r.g3 else { return false }
        let (lastRise, quarterHourRise) = config.thresholds
        return r.g0 >= floor && r.g0 - g1 >= lastRise && g1 > g2 && r.g0 - g3 >= quarterHourRise
    }
}

/// Buttons on a "did you eat?" notification.
enum RiseCheckAction: String, CaseIterable {
    case ate = "Trio.rise.ate"
    case didNotEat = "Trio.rise.didNotEat"

    var title: String {
        switch self {
        case .ate: return "Ate..."
        case .didNotEat: return "Didn't eat"
        }
    }

    /// "Ate..." has to bring Trio to the front so the size and speed can be chosen.
    var options: UNNotificationActionOptions {
        self == .ate ? [.foreground] : []
    }
}

extension NotificationCategoryFactory {
    static func createRiseCheckCategory() -> UNNotificationCategory {
        let actions = RiseCheckAction.allCases.map { action in
            UNNotificationAction(identifier: action.rawValue, title: action.title, options: action.options)
        }
        return UNNotificationCategory(
            identifier: NotificationCategoryIdentifier.trioRiseCheck.rawValue,
            actions: actions,
            intentIdentifiers: [],
            options: []
        )
    }
}

// MARK: - Pod change before bed

/// The pod expires at 72 hours and then runs for an 8-hour grace period; at the end of that
/// it stops for good. If that hard stop falls inside the night hours, the watch shows "POD"
/// and the phone reminds, starting at noon before that night.
enum PodChangePolicy {
    static let remindersEnabledKey = "PodChange.remindersEnabled"
    static let lastReminderKey = "PodChange.lastReminder"
    static let grace: TimeInterval = 8 * 3600

    static var remindersEnabled: Bool {
        (UserDefaults.standard.object(forKey: remindersEnabledKey) as? Bool) ?? true
    }

    struct Plan {
        /// When the pod stops delivering.
        let hardStop: Date
        /// Noon before the night in which it stops: "POD" shows from here.
        let showFrom: Date
        /// Start of that night.
        let nightStart: Date

        /// 0 before noon; 1 from noon; 2 from 6 pm; 3 from an hour before night starts.
        func stage(at now: Date) -> Int {
            if now < showFrom { return 0 }
            if now >= nightStart.addingTimeInterval(-3600) { return 3 }
            if now >= showFrom.addingTimeInterval(6 * 3600) { return 2 }
            return 1
        }

        func isDue(at now: Date) -> Bool {
            now >= showFrom
        }
    }

    /// Nil when there is no pod expiry, or the hard stop is not in the night hours.
    /// The night hours are used even when night alerts are switched off.
    static func plan(expiresAt: Date?, night: NightConfig, calendar: Calendar = .current) -> Plan? {
        guard let expiresAt, night.startHour != night.endHour else { return nil }
        let hardStop = expiresAt.addingTimeInterval(grace)
        let hour = calendar.component(.hour, from: hardStop)
        let inNight = night.startHour < night.endHour
            ? (hour >= night.startHour && hour < night.endHour)
            : (hour >= night.startHour || hour < night.endHour)
        guard inNight else { return nil }

        // The start of the night that contains the hard stop: the latest startHour:00 at or before it.
        let dayStart = calendar.startOfDay(for: hardStop)
        guard var nightStart = calendar.date(byAdding: .hour, value: night.startHour, to: dayStart) else { return nil }
        if nightStart > hardStop {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: nightStart) else { return nil }
            nightStart = previous
        }
        // Noon before that night begins: the latest 12:00 at or before the night's start.
        guard var noon = calendar.date(byAdding: .hour, value: 12, to: calendar.startOfDay(for: nightStart)) else { return nil }
        if noon > nightStart {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: noon) else { return nil }
            noon = previous
        }
        return Plan(hardStop: hardStop, showFrom: noon, nightStart: nightStart)
    }
}

// MARK: - The pod's own alerts

/// What the pod's own alerts are set to and what its reservoir last read, kept where the watch,
/// the dashboard upload and the reminders can read them without touching the pump manager.
/// Written by the device manager each time the pod reports its state. Display and upload only.
enum PodAlertInfo {
    static let reminderOffsetKey = "PodAlert.expirationReminderOffset"
    static let lowReservoirKey = "PodAlert.lowReservoirUnits"
    static let reservoirKey = "PodAlert.reservoirUnits"

    /// `reservoir` is nil while the pod holds more than 50 U (it reports no number above that).
    static func note(reminderOffset: TimeInterval?, lowReservoir: Double?, reservoir: Double?) {
        let defaults = UserDefaults.standard
        let offset = reminderOffset ?? 0
        if defaults.double(forKey: reminderOffsetKey) != offset { defaults.set(offset, forKey: reminderOffsetKey) }
        let limit = lowReservoir ?? 0
        if defaults.double(forKey: lowReservoirKey) != limit { defaults.set(limit, forKey: lowReservoirKey) }
        let level = reservoir ?? -1
        if (defaults.object(forKey: reservoirKey) as? Double) != level { defaults.set(level, forKey: reservoirKey) }
    }

    /// Seconds before expiry at which the pod starts its reminder beeps; nil when none is set.
    static var reminderOffset: TimeInterval? {
        let value = UserDefaults.standard.double(forKey: reminderOffsetKey)
        return value > 0 ? value : nil
    }

    /// The reservoir level at which the pod starts its low-reservoir beeps; nil when unknown.
    static var lowReservoirUnits: Double? {
        let value = UserDefaults.standard.double(forKey: lowReservoirKey)
        return value > 0 ? value : nil
    }

    /// Units left, when the pod reports a number (50 U or less).
    static var reservoirUnits: Double? {
        guard let value = UserDefaults.standard.object(forKey: reservoirKey) as? Double, value >= 0 else { return nil }
        return value
    }

    /// True when the pod has reported that it holds more than 50 U.
    static var reservoirOver50: Bool {
        guard let value = UserDefaults.standard.object(forKey: reservoirKey) as? Double else { return false }
        return value < 0
    }

    /// True once the pod's own beeps have started: its expiry reminder time has passed, or
    /// the reservoir is at or under its low-reservoir limit.
    static func podBeeping(expiresAt: Date?, now: Date = Date()) -> Bool {
        if let expiresAt, let offset = reminderOffset, now >= expiresAt.addingTimeInterval(-offset) {
            return true
        }
        if let level = reservoirUnits, let limit = lowReservoirUnits, level <= limit {
            return true
        }
        return false
    }
}

// MARK: - Health log and medications

/// Things logged from the watch that are not about glucose (alcohol, feeling ill). A log is a
/// record only: it changes nothing in dosing.
enum HealthLogConfig {
    static let itemsKey = "HealthLog.items"
    static let defaultItems = "Alcohol, Feeling ill"

    /// The buttons the watch shows under the medications.
    static var buttons: [String] {
        // Once the list has been changed in Z-Score or here, that shared list is the one used.
        if let shared = HealthShared.book().buttons {
            return Array(shared.prefix(12))
        }
        let text = UserDefaults.standard.string(forKey: itemsKey) ?? defaultItems
        let list = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return Array(list.prefix(12))
    }
}

struct MedPlanItem: Codable {
    let id: String
    let name: String
    let dose: String?
}

struct MedPlanRepeat: Codable {
    /// "daily", "weekdays" (with `days`, 0 = Sunday) or "every" (with `every` days and an `anchor` day).
    let kind: String
    let days: [Int]?
    let every: Int?
    let anchor: String?
}

struct MedPlanGroup: Codable {
    let id: String
    let name: String
    let items: [String]
    let hour: Int
    let minute: Int
    let remind: Bool
    let repeats: MedPlanRepeat
}

/// The medication plan as Z-Score hands it over: what he takes, the groups and their reminder
/// times, and the doses logged on the dashboard in the last few days.
struct MedPlan: Codable {
    let items: [MedPlanItem]
    let groups: [MedPlanGroup]
    let taken: [String: [String: Double]]?
    /// Doses undone on the dashboard: day, item, and when it was undone.
    let undone: [String: [String: Double]]?
    let updated: String?
}

/// Medications are set up in Z-Score, which stays the one source. Trio keeps the last copy of
/// the plan, shows today's list on the phone and the watch, fires the reminders and records each
/// dose. Nothing here touches insulin dosing.
enum MedStore {
    static let planKey = "MedPlan.json"
    static let fetchedKey = "MedPlan.fetchedAt"
    static let statusKey = "MedPlan.status"
    static let takenKey = "MedPlan.taken"
    static let stateKey = "MedPlan.state"
    static let enabledKey = "MedPlan.remindersEnabled"
    static let tookAllAction = "Trio.meds.all"
    static let snoozeAction = "Trio.meds.snooze60"
    static let groupInfoKey = "medGroup"
    static let repeatAfter: TimeInterval = 30 * 60

    static var remindersEnabled: Bool { (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true }

    static var plan: MedPlan? {
        guard let text = UserDefaults.standard.string(forKey: planKey), let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MedPlan.self, from: data)
    }

    /// Keeps a fresh copy of the plan. Text that does not read as a plan is ignored.
    static func save(json: String) {
        guard let data = json.data(using: .utf8), (try? JSONDecoder().decode(MedPlan.self, from: data)) != nil else { return }
        UserDefaults.standard.set(json, forKey: planKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: fetchedKey)
    }

    static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static var localTaken: [String: [String: Double]] {
        (UserDefaults.standard.dictionary(forKey: takenKey) as? [String: [String: Double]]) ?? [:]
    }

    /// When an item was logged on the day of `date`, here or on the dashboard; nil if it was not.
    static func takenAt(_ item: String, on date: Date) -> Date? {
        let day = dayKey(date)
        // A dose undone on the dashboard cancels a log made here before the undo.
        let undoneAt = plan?.undone?[day]?[item] ?? 0
        let here = localTaken[day]?[item].flatMap { $0 > undoneAt ? $0 : nil }
        let there = plan?.taken?[day]?[item].flatMap { $0 > undoneAt ? $0 : nil }
        guard let stamp = [here, there].compactMap({ $0 }).min() else { return nil }
        return Date(timeIntervalSince1970: stamp)
    }

    /// Records doses taken now. Days older than four are dropped.
    static func log(items: [String], at date: Date) {
        var all = localTaken
        let day = dayKey(date)
        var today = all[day] ?? [:]
        for item in items where today[item] == nil {
            today[item] = date.timeIntervalSince1970
        }
        all[day] = today
        let oldest = dayKey(date.addingTimeInterval(-4 * 86400))
        all = all.filter { $0.key >= oldest }
        UserDefaults.standard.set(all, forKey: takenKey)
    }

    /// Removes this phone's log of a dose on the day of `date`.
    static func unlog(item: String, on date: Date) {
        var all = localTaken
        let day = dayKey(date)
        all[day]?[item] = nil
        UserDefaults.standard.set(all, forKey: takenKey)
    }

    static func isDue(_ group: MedPlanGroup, on date: Date) -> Bool {
        let calendar = Calendar.current
        switch group.repeats.kind {
        case "weekdays":
            return (group.repeats.days ?? []).contains(calendar.component(.weekday, from: date) - 1)
        case "every":
            let step = max(group.repeats.every ?? 1, 1)
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd"
            guard let anchor = formatter.date(from: group.repeats.anchor ?? "") else { return true }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: anchor), to: calendar.startOfDay(for: date)).day ?? 0
            return ((days % step) + step) % step == 0
        default:
            return true
        }
    }

    /// The items of a group that have not been logged today.
    static func remaining(_ group: MedPlanGroup, now: Date) -> [MedPlanItem] {
        guard let plan else { return [] }
        return group.items.compactMap { id in plan.items.first { $0.id == id } }.filter { takenAt($0.id, on: now) == nil }
    }

    // Per group and day: when it was last asked, whether it was asked a second time, whether
    // it was answered, and a snooze time if one was chosen.
    private static func state(_ group: String, now: Date) -> [String: Double] {
        let all = (UserDefaults.standard.dictionary(forKey: stateKey) as? [String: [String: Double]]) ?? [:]
        let today = Double(dayKey(now).replacingOccurrences(of: "-", with: "")) ?? 0
        guard let saved = all[group], saved["day"] == today else { return ["day": today] }
        return saved
    }

    private static func setState(_ group: String, _ value: [String: Double]) {
        var all = (UserDefaults.standard.dictionary(forKey: stateKey) as? [String: [String: Double]]) ?? [:]
        all[group] = value
        UserDefaults.standard.set(all, forKey: stateKey)
    }

    /// When the group asks today: its set time, or the snooze time if one was chosen.
    static func dueTime(_ group: MedPlanGroup, now: Date) -> Date {
        let snoozed = state(group.id, now: now)["snoozedUntil"] ?? 0
        if snoozed > 0 { return Date(timeIntervalSince1970: snoozed) }
        return Calendar.current.date(bySettingHour: group.hour, minute: group.minute, second: 0, of: now) ?? now
    }

    /// The reminder to send now, if any: a group that is due today, has items not yet logged, has
    /// reached its time, and has either not been asked yet or was asked 30 minutes ago and not
    /// answered (asked again once, then left alone).
    static func nextPrompt(now: Date) -> (group: MedPlanGroup, remaining: [MedPlanItem], again: Bool)? {
        guard remindersEnabled, let plan else { return nil }
        // Every schedule is noted the first time it is seen, due or not. (2026-12-02: noting it
        // only once it was due made the 7:05 am reminder look "new today" and skip itself.)
        noteSchedules(plan.groups, now: now)
        let due = plan.groups.filter { $0.remind && isDue($0, on: now) }.sorted { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        for group in due {
            let left = remaining(group, now: now)
            guard !left.isEmpty else { continue }
            let at = dueTime(group, now: now)
            guard now >= at else { continue }
            // A schedule made or moved after its time today starts tomorrow. (2026-12-01: a
            // 7:05 am group created in the evening reminded at 8:18 pm.)
            guard !startsTomorrow(group, now: now) else { continue }
            let saved = state(group.id, now: now)
            let asked = saved["promptedAt"] ?? 0
            if asked < at.timeIntervalSince1970 {
                return (group, left, false)
            }
            if (saved["answered"] ?? 0) == 0, (saved["again"] ?? 0) == 0, now.timeIntervalSince1970 - asked >= repeatAfter {
                return (group, left, true)
            }
        }
        return nil
    }

    private static let firstSeenTimeKey = "MedPlan.firstSeenTime"
    private static let firstSeenAtKey = "MedPlan.firstSeenAt"

    /// Remembers when each schedule, at its current time, was first seen on this phone.
    private static func noteSchedules(_ groups: [MedPlanGroup], now: Date) {
        let defaults = UserDefaults.standard
        // The very first time (nothing stored yet), the schedules already there are old ones,
        // not ones just made: they count as seen long ago, so today's reminders still come.
        let firstRun = defaults.dictionary(forKey: firstSeenTimeKey) == nil
        var times = (defaults.dictionary(forKey: firstSeenTimeKey) as? [String: String]) ?? [:]
        var seen = (defaults.dictionary(forKey: firstSeenAtKey) as? [String: Double]) ?? [:]
        var changed = firstRun
        for group in groups {
            let time = "\(group.hour):\(group.minute)"
            if times[group.id] != time {
                times[group.id] = time
                seen[group.id] = firstRun ? 0 : now.timeIntervalSince1970
                changed = true
            }
        }
        if changed {
            defaults.set(times, forKey: firstSeenTimeKey)
            defaults.set(seen, forKey: firstSeenAtKey)
        }
    }

    /// True when the schedule was first seen today after its time had already passed: it was
    /// made or moved too late for today, so it starts tomorrow.
    private static func startsTomorrow(_ group: MedPlanGroup, now: Date) -> Bool {
        let seen = (UserDefaults.standard.dictionary(forKey: firstSeenAtKey) as? [String: Double]) ?? [:]
        guard let first = seen[group.id],
              let scheduled = Calendar.current.date(bySettingHour: group.hour, minute: group.minute, second: 0, of: now)
        else { return false }
        let firstSeen = Date(timeIntervalSince1970: first)
        return Calendar.current.isDate(firstSeen, inSameDayAs: now) && firstSeen > scheduled
    }

    static func notePrompted(_ group: String, now: Date, again: Bool) {
        var saved = state(group, now: now)
        saved["promptedAt"] = now.timeIntervalSince1970
        if again { saved["again"] = 1 }
        setState(group, saved)
    }

    /// He answered the reminder (took some or all, or opened the list): it does not ask again today.
    static func noteAnswered(_ group: String, now: Date) {
        var saved = state(group, now: now)
        saved["answered"] = 1
        setState(group, saved)
    }

    /// Ask again at `date` instead (a later time today).
    static func snooze(_ group: String, until date: Date, now: Date) {
        var saved = state(group, now: now)
        saved["snoozedUntil"] = date.timeIntervalSince1970
        saved["answered"] = 0
        saved["again"] = 0
        setState(group, saved)
    }

    /// The on-the-hour times left today, for the snooze picker (at most 12).
    static func snoozeHours(now: Date) -> [Int] {
        let hour = Calendar.current.component(.hour, from: now)
        guard hour < 23 else { return [] }
        return Array(((hour + 1) ... 23).prefix(12))
    }

    static func hourText(_ hour: Int) -> String {
        "\(hour % 12 == 0 ? 12 : hour % 12) \(hour < 12 ? "am" : "pm")"
    }

    static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Today's list for the watch: groups due today (with a time), then single items.
    static func watchPayload(now: Date) -> [String: Any] {
        guard let plan else { return ["groups": [], "singles": []] }
        func row(_ item: MedPlanItem) -> [String: Any] {
            var entry: [String: Any] = ["id": item.id, "name": item.name, "dose": item.dose ?? ""]
            if let at = takenAt(item.id, on: now) { entry["taken"] = timeText(at) }
            return entry
        }
        var groups: [[String: Any]] = []
        var grouped = Set<String>()
        for group in plan.groups {
            grouped.formUnion(group.items)
            guard isDue(group, on: now) else { continue }
            let items = group.items.compactMap { id in plan.items.first { $0.id == id } }
            guard !items.isEmpty else { continue }
            groups.append([
                "id": group.id,
                "name": group.name,
                "time": group.remind ? timeText(dueTime(group, now: now)) : "",
                "left": remaining(group, now: now).count,
                "items": items.map(row)
            ])
        }
        // Everything can also be logged on its own.
        return ["groups": groups, "singles": plan.items.prefix(16).map(row), "hours": snoozeHours(now: now)]
    }
}

/// The medication groups and the watch's other buttons, as Z-Score and Trio both store them.
struct MedBookDoc: Codable {
    var groups: [MedPlanGroup]
    var buttons: [String]?
    /// Doses undone, by day and item, with when (seconds). Z-Score keeps its own undos here;
    /// it has to survive a save from Trio.
    var undone: [String: [String: Double]]?
}

/// One line of the Health record, for lists.
struct HealthRecordRow: Identifiable {
    let id: String
    let name: String
    let detail: String
}

/// What Z-Score and Trio both edit: the Health record, the medication groups, the watch's other
/// buttons. It is one record in the database with a text field per part; whoever saves last wins.
/// Trio keeps the last copy on the phone, so everything works offline, and sends its own changes
/// as soon as it can. From these parts it builds the plan that the reminders and the watch use.
/// Nothing here touches insulin dosing.
enum HealthShared {
    static let lastTryKey = "HealthShared.lastTry"
    static let dirtyKey = "HealthShared.dirty"
    static let changed = Notification.Name("HealthShared.changed")
    static let kinds = [
        "Condition", "Genetic result", "Family history", "Medication", "Supplement", "Diet", "Lifestyle", "Allergy",
        "Procedure", "Device", "Vaccination", "Note"
    ]

    private static func key(_ part: String) -> String { "HealthShared." + part }

    private static var dirty: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: dirtyKey) ?? [])
    }

    /// True once a Health record has been copied from the database. Editing waits for that, so a
    /// phone that has seen nothing yet cannot replace the record with an empty one.
    static var hasRecord: Bool {
        UserDefaults.standard.string(forKey: key("record")) != nil
    }

    // MARK: Sending and receiving

    /// The parts changed on this phone that have not reached the database yet.
    static func pendingParts() -> [String: String] {
        var out: [String: String] = [:]
        for part in dirty {
            if let text = UserDefaults.standard.string(forKey: key(part)) {
                out[part] = text
            }
        }
        return out
    }

    /// Called after a successful send. A part changed again in the meantime stays waiting.
    static func noteSent(_ sent: [String: String]) {
        var left = dirty
        for (part, text) in sent where UserDefaults.standard.string(forKey: key(part)) == text {
            left.remove(part)
        }
        UserDefaults.standard.set(Array(left), forKey: dirtyKey)
    }

    /// Takes the copy read from the database. A part with a change still waiting to be sent is
    /// left alone until that change has gone out.
    static func apply(record: String?, book: String?, logged: String?) {
        let defaults = UserDefaults.standard
        let waiting = dirty
        let parts: [(String, String?)] = [("record", record), ("book", book), ("logged", logged)]
        var didChange = false
        for (part, value) in parts {
            guard let value, !waiting.contains(part), defaults.string(forKey: key(part)) != value else { continue }
            defaults.set(value, forKey: key(part))
            didChange = true
        }
        defaults.set(Date().timeIntervalSince1970, forKey: MedStore.fetchedKey)
        rebuildPlan()
        if didChange {
            announce()
        }
    }

    private static func announce() {
        DispatchQueue.main.async {
            Foundation.NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// Sends anything waiting and reads the latest copy, without holding up the caller.
    static func sync(force: Bool) {
        Task {
            await AlgorithmTelemetryFirestoreUploader.shared.syncHealth(keychain: BaseKeychain(), force: force)
            announce()
        }
    }

    private static func store(_ part: String, _ text: String) {
        let defaults = UserDefaults.standard
        defaults.set(text, forKey: key(part))
        var waiting = dirty
        waiting.insert(part)
        defaults.set(Array(waiting), forKey: dirtyKey)
        rebuildPlan()
        announce()
        sync(force: true)
    }

    // MARK: Health record

    /// The record's entries exactly as stored, so nothing Z-Score added to an entry is lost here.
    static func recordItems() -> [[String: Any]] {
        guard let text = UserDefaults.standard.string(forKey: key("record")),
              let data = text.data(using: .utf8),
              let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = doc["items"] as? [[String: Any]]
        else { return [] }
        return items
    }

    static func saveRecord(_ items: [[String: Any]]) {
        guard hasRecord,
              let data = try? JSONSerialization.data(withJSONObject: ["items": items]),
              let text = String(data: data, encoding: .utf8)
        else { return }
        store("record", text)
    }

    static func field(_ item: [String: Any], _ name: String) -> String {
        (item[name] as? String) ?? ""
    }

    static func isTaken(kind: String) -> Bool {
        let plain = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return plain == "medication" || plain == "supplement"
    }

    /// Whether an entry applies on a day ("yyyy-MM-dd"); an empty start or end means open.
    static func isCurrent(_ item: [String: Any], on day: String) -> Bool {
        let from = field(item, "from")
        let to = field(item, "to")
        return (from.isEmpty || from <= day) && (to.isEmpty || to >= day)
    }

    /// The kinds present in the record, in the usual order, with any of his own at the end.
    static func orderedKinds(_ items: [[String: Any]]) -> [String] {
        var present: [String] = []
        for item in items {
            let kind = field(item, "kind")
            if !kind.isEmpty, !present.contains(kind) {
                present.append(kind)
            }
        }
        let known = kinds.filter { present.contains($0) }
        return known + present.filter { !kinds.contains($0) }
    }

    static func rows(_ items: [[String: Any]], kind: String) -> [HealthRecordRow] {
        let today = MedStore.dayKey(Date())
        var out: [HealthRecordRow] = []
        for item in items where field(item, "kind") == kind {
            let id = field(item, "id")
            guard !id.isEmpty else { continue }
            var parts: [String] = []
            let dose = field(item, "dose")
            if !dose.isEmpty { parts.append(dose) }
            let from = field(item, "from")
            let to = field(item, "to")
            if !from.isEmpty || !to.isEmpty {
                parts.append((from.isEmpty ? "start unknown" : from) + " to " + (to.isEmpty ? "now" : to))
            }
            if !isCurrent(item, on: today) { parts.append("ended") }
            out.append(HealthRecordRow(id: id, name: field(item, "name"), detail: parts.joined(separator: " · ")))
        }
        return out
    }

    static func newID() -> String {
        let stamp = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        let tail = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(6))
        return stamp + "-" + tail
    }

    static func date(from day: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: day)
    }

    // MARK: Groups and buttons

    /// The groups and buttons. Until the shared copy has arrived, the groups of the last plan.
    static func book() -> MedBookDoc {
        if let text = UserDefaults.standard.string(forKey: key("book")),
           let data = text.data(using: .utf8),
           let doc = try? JSONDecoder().decode(MedBookDoc.self, from: data)
        {
            return doc
        }
        return MedBookDoc(groups: MedStore.plan?.groups ?? [], buttons: nil, undone: nil)
    }

    static func saveBook(_ book: MedBookDoc) {
        guard hasRecord,
              let data = try? JSONEncoder().encode(book),
              let text = String(data: data, encoding: .utf8)
        else { return }
        store("book", text)
    }

    static func describe(_ group: MedPlanGroup) -> String {
        var when = "Every day"
        if group.repeats.kind == "weekdays" {
            let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            let days = (group.repeats.days ?? []).sorted().filter { $0 >= 0 && $0 < 7 }.map { names[$0] }
            when = days.isEmpty ? "No days chosen" : days.joined(separator: ", ")
        } else if group.repeats.kind == "every" {
            when = "Every \(max(group.repeats.every ?? 1, 1)) days"
        }
        guard group.remind,
              let at = Calendar.current.date(bySettingHour: group.hour, minute: group.minute, second: 0, of: Date())
        else { return when + " · no reminder" }
        return when + " · " + MedStore.timeText(at)
    }

    // MARK: The plan the reminders use

    private struct LoggedDoc: Codable {
        var taken: [String: [String: Double]]?
        var undone: [String: [String: Double]]?
    }

    /// Undoes a dose logged today, here and in Z-Score: the undo is written where Z-Score keeps
    /// its own undos, and the local log of the dose is removed.
    static func undoDose(_ item: String, now: Date = Date()) {
        guard hasRecord else { return }
        let day = MedStore.dayKey(now)
        let stamp = now.timeIntervalSince1970.rounded(.up)
        MedStore.unlog(item: item, on: now)

        var logged = LoggedDoc(taken: nil, undone: nil)
        if let text = UserDefaults.standard.string(forKey: key("logged")), let data = text.data(using: .utf8),
           let saved = try? JSONDecoder().decode(LoggedDoc.self, from: data)
        {
            logged = saved
        }
        var taken = logged.taken ?? [:]
        taken[day]?[item] = nil
        logged.taken = taken
        var undone = logged.undone ?? [:]
        undone[day, default: [:]][item] = stamp
        logged.undone = undone
        if let data = try? JSONEncoder().encode(logged), let text = String(data: data, encoding: .utf8) {
            store("logged", text)
        }

        var doc = book()
        var bookUndone = doc.undone ?? [:]
        bookUndone[day, default: [:]][item] = stamp
        doc.undone = bookUndone
        saveBook(doc)
    }

    /// Builds the plan from the shared parts: what he takes now, the groups that still have
    /// items, and the doses logged or undone on the dashboard.
    static func rebuildPlan() {
        guard hasRecord else { return }
        let today = MedStore.dayKey(Date())
        var items: [MedPlanItem] = []
        for raw in recordItems() {
            let id = field(raw, "id")
            let name = field(raw, "name")
            guard !id.isEmpty, !name.isEmpty, isTaken(kind: field(raw, "kind")), isCurrent(raw, on: today) else { continue }
            items.append(MedPlanItem(id: id, name: name, dose: raw["dose"] as? String))
        }
        let ids = Set(items.map(\.id))
        var groups: [MedPlanGroup] = []
        for group in book().groups {
            let kept = group.items.filter { ids.contains($0) }
            guard !kept.isEmpty else { continue }
            groups.append(MedPlanGroup(
                id: group.id,
                name: group.name,
                items: kept,
                hour: group.hour,
                minute: group.minute,
                remind: group.remind,
                repeats: group.repeats
            ))
        }
        var logged: LoggedDoc?
        if let text = UserDefaults.standard.string(forKey: key("logged")), let data = text.data(using: .utf8) {
            logged = try? JSONDecoder().decode(LoggedDoc.self, from: data)
        }
        let plan = MedPlan(items: items, groups: groups, taken: logged?.taken, undone: logged?.undone, updated: nil)
        guard let data = try? JSONEncoder().encode(plan), let text = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(text, forKey: MedStore.planKey)
    }
}

extension NotificationCategoryFactory {
    static func createMedsCategory() -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: NotificationCategoryIdentifier.trioMedReminder.rawValue,
            actions: [
                UNNotificationAction(identifier: MedStore.tookAllAction, title: "Took all", options: []),
                UNNotificationAction(identifier: MedStore.snoozeAction, title: "Snooze 1 hour", options: [])
            ],
            intentIdentifiers: [],
            options: []
        )
    }
}

/// "Still on?" for an override that has no end time.
enum OverrideReminderConfig {
    static let enabledKey = "OverrideReminder.enabled"
    static let hoursKey = "OverrideReminder.hours"
    static let lastStartKey = "OverrideReminder.lastStart"
    static let offAction = "Trio.override.off"

    static var enabled: Bool { (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true }
    static var hours: Int { min(max((UserDefaults.standard.object(forKey: hoursKey) as? Int) ?? 4, 1), 24) }

    // After a workout: the same question, asked once the workout Garmin recorded is over and
    // glucose has turned upward (8 and 9 Dec 2026: "Running" stayed on about 90 minutes past the
    // run both mornings). Every number is his to set.
    static let workoutEnabledKey = "OverrideReminder.workout"
    static let workoutWaitKey = "OverrideReminder.workoutWait"
    static let workoutFloorKey = "OverrideReminder.workoutFloor"
    static let workoutRiseKey = "OverrideReminder.workoutRise"
    static let workoutLatestKey = "OverrideReminder.workoutLatest"

    private static func int(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        min(max((UserDefaults.standard.object(forKey: key) as? Int) ?? fallback, range.lowerBound), range.upperBound)
    }

    static var workoutEnabled: Bool { (UserDefaults.standard.object(forKey: workoutEnabledKey) as? Bool) ?? true }
    /// Never asked sooner than this many minutes after the workout ended.
    static var workoutWait: Int { int(workoutWaitKey, 20, 0 ... 120) }
    /// Glucose must be at least this...
    static var workoutFloor: Int { int(workoutFloorKey, 90, 70 ... 150) }
    /// ...and have risen this much in fifteen minutes.
    static var workoutRise: Int { int(workoutRiseKey, 10, 3 ... 30) }
    /// Asked anyway this many minutes after the workout, whatever glucose is doing.
    static var workoutLatest: Int { int(workoutLatestKey, 90, 30 ... 240) }
}

/// What the "still on?" question needs to know about workouts: when the last one Garmin recorded
/// ended (read from the shared database with each sync) and the last glucose readings.
final class WorkoutEndStore {
    static let shared = WorkoutEndStore()
    private static let endKey = "WorkoutEnd.lastEnd"
    private static let typeKey = "WorkoutEnd.lastType"
    private let lock = NSLock()
    private var recent: [(at: Date, bg: Double)] = []

    var lastEnd: Date? {
        let value = UserDefaults.standard.double(forKey: Self.endKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    /// Keeps the newest workout end seen.
    func noteWorkout(end: Date, type: String) {
        guard end > (lastEnd ?? .distantPast), end <= Date().addingTimeInterval(300) else { return }
        UserDefaults.standard.set(end.timeIntervalSince1970, forKey: Self.endKey)
        UserDefaults.standard.set(type, forKey: Self.typeKey)
    }

    func note(bg: Double, at: Date) {
        lock.lock()
        defer { lock.unlock() }
        recent.append((at, bg))
        recent.removeAll { at.timeIntervalSince($0.at) > 1800 }
    }

    /// The text of the question when it is time to ask about an override started at
    /// `overrideStarted`, or nil. The workout must have ended while the override was on.
    func question(now: Date, overrideStarted: Date) -> String? {
        guard OverrideReminderConfig.workoutEnabled, let end = lastEnd, end > overrideStarted else { return nil }
        let minutes = now.timeIntervalSince(end) / 60
        guard minutes >= Double(OverrideReminderConfig.workoutWait), minutes <= 240 else { return nil }
        lock.lock()
        let readings = recent
        lock.unlock()
        if let latest = readings.last, now.timeIntervalSince(latest.at) <= 420,
           let before = readings
           .filter({ abs(latest.at.timeIntervalSince($0.at) - 900) <= 180 })
           .min(by: { abs(latest.at.timeIntervalSince($0.at) - 900) < abs(latest.at.timeIntervalSince($1.at) - 900) }),
           latest.bg >= Double(OverrideReminderConfig.workoutFloor),
           latest.bg - before.bg >= Double(OverrideReminderConfig.workoutRise)
        {
            return "Your workout ended \(Int(minutes.rounded())) minutes ago and glucose is rising (\(Int(latest.bg)), up \(Int(latest.bg - before.bg)) in 15 minutes). Turn it off if you no longer need it."
        }
        if minutes >= Double(OverrideReminderConfig.workoutLatest) {
            return "Your workout ended \(Int(minutes.rounded())) minutes ago. Turn it off if you no longer need it."
        }
        return nil
    }
}

/// At night an override with no end time is ended once it has run long enough and glucose is
/// steady above the floor. On unless switched off.
enum OverrideNightEndConfig {
    static let enabledKey = "OverrideNightEnd.enabled"
    static let hoursKey = "OverrideNightEnd.hours"
    static let minutesKey = "OverrideNightEnd.minutes"
    static let floorKey = "OverrideNightEnd.floor"
    static let bandKey = "OverrideNightEnd.band"

    private static func int(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        min(max((UserDefaults.standard.object(forKey: key) as? Int) ?? fallback, range.lowerBound), range.upperBound)
    }

    static var enabled: Bool { (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true }
    static var hours: Int { int(hoursKey, 4, 1 ... 24) }
    static var minutes: Int { int(minutesKey, 90, 30 ... 180) }
    static var floor: Int { int(floorKey, 100, 80 ... 200) }
    static var band: Int { int(bandKey, 30, 10 ... 60) }
}

/// A question, not an alarm, when a long high has nothing logged that would explain it. Off by default.
enum UnexplainedHighConfig {
    static let enabledKey = "UnexplainedHigh.enabled"
    static let aboveSinceKey = "UnexplainedHigh.aboveSince"
    static let askedForKey = "UnexplainedHigh.askedFor"
    static let lastSeenKey = "UnexplainedHigh.lastSeen"
    static let line = 200
    static let minutes = 90
    static let carbWindow: TimeInterval = 3 * 3600

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
}

extension NotificationCategoryFactory {
    static func createOverrideReminderCategory() -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: NotificationCategoryIdentifier.trioOverrideReminder.rawValue,
            actions: [UNNotificationAction(identifier: OverrideReminderConfig.offAction, title: "Turn it off", options: [])],
            intentIdentifiers: [],
            options: []
        )
    }

}

// MARK: - Alert sounds

/// A distinct phone sound per alert level. The sounds are short tone patterns written as
/// WAV files into the app's Library/Sounds folder the first time the app runs, which is one
/// of the two places iOS looks for notification sounds; nothing is added to the app bundle.
/// To change a pattern, change its file name too (existing files are not rewritten).
enum AlertSounds {
    static let enabledKey = "AlertSounds.enabled"
    static let low2 = "TrioLow2v1.wav"
    static let low3 = "TrioLow3v1.wav"
    static let high = "TrioHighv1.wav"
    static let rise = "TrioRisev1.wav"

    static var enabled: Bool {
        (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true
    }

    private struct Tone {
        /// 0 = silence
        let hz: Double
        let ms: Double
    }

    private static let sampleRate = 22050.0

    private static let patterns: [String: [Tone]] = [
        // Level 2: two even beeps.
        low2: [Tone(hz: 880, ms: 220), Tone(hz: 0, ms: 130), Tone(hz: 880, ms: 220)],
        // Level 3: three quick high beeps and a longer, higher one.
        low3: [
            Tone(hz: 1175, ms: 170), Tone(hz: 0, ms: 80),
            Tone(hz: 1175, ms: 170), Tone(hz: 0, ms: 80),
            Tone(hz: 1175, ms: 170), Tone(hz: 0, ms: 80),
            Tone(hz: 1568, ms: 380)
        ],
        // High: two notes stepping down.
        high: [Tone(hz: 784, ms: 260), Tone(hz: 0, ms: 60), Tone(hz: 587, ms: 320)],
        // "Did you eat?": two short soft notes stepping up, like a question.
        rise: [Tone(hz: 587, ms: 160), Tone(hz: 0, ms: 50), Tone(hz: 784, ms: 200)]
    ]

    private static var soundsFolder: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Sounds", isDirectory: true)
    }

    static func install() {
        guard let folder = soundsFolder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, tones) in patterns {
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { continue }
            try? wav(tones).write(to: url, options: .atomic)
        }
    }

    static func sound(named name: String) -> UNNotificationSound {
        guard enabled, let folder = soundsFolder,
              FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
        else { return .default }
        return UNNotificationSound(named: UNNotificationSoundName(rawValue: name))
    }

    /// 16-bit mono PCM in a WAV container.
    private static func wav(_ tones: [Tone]) -> Data {
        var samples: [Int16] = []
        for tone in tones {
            let count = Int(sampleRate * tone.ms / 1000)
            let fade = min(count / 2, Int(sampleRate * 0.008))
            for index in 0 ..< count {
                if tone.hz <= 0 {
                    samples.append(0)
                    continue
                }
                var gain = 0.6
                if fade > 0, index < fade { gain *= Double(index) / Double(fade) }
                if fade > 0, index >= count - fade { gain *= Double(count - 1 - index) / Double(fade) }
                let value = sin(2 * Double.pi * tone.hz * Double(index) / sampleRate) * gain
                samples.append(Int16(value * Double(Int16.max)))
            }
        }

        var data = Data()
        func append32(_ value: UInt32) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
            data.append(UInt8((value >> 24) & 0xFF))
        }
        func append16(_ value: UInt16) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
        }
        let dataBytes = UInt32(samples.count * 2)
        let rate = UInt32(sampleRate)
        data.append(contentsOf: Array("RIFF".utf8))
        append32(36 + dataBytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append32(16) // fmt chunk size
        append16(1) // PCM
        append16(1) // mono
        append32(rate)
        append32(rate * 2) // bytes per second
        append16(2) // bytes per sample frame
        append16(16) // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append32(dataBytes)
        for sample in samples {
            append16(UInt16(bitPattern: sample))
        }
        return data
    }
}
