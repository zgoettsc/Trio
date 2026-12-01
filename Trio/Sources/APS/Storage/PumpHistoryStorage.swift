import Combine
import CoreData
import Foundation
import LoopKit
import SwiftDate
import Swinject

protocol PumpHistoryObserver {
    func pumpHistoryDidUpdate(_ events: [PumpHistoryEvent])
}

protocol PumpHistoryStorage {
    var updatePublisher: AnyPublisher<Void, Never> { get }
    func getPumpHistory() async throws -> [PumpHistoryEvent]
    func storePumpEvents(_ events: [NewPumpEvent]) async throws
    func storeExternalInsulinEvent(amount: Decimal, timestamp: Date) async
    func getPumpHistoryNotYetUploadedToNightscout() async throws -> [NightscoutTreatment]
    func getPumpHistoryNotYetUploadedToHealth() async throws -> [PumpHistoryEvent]
    func getPumpHistoryNotYetUploadedToTidepool() async throws -> [PumpHistoryEvent]
}

final class BasePumpHistoryStorage: PumpHistoryStorage, Injectable {
    private let processQueue = DispatchQueue(label: "BasePumpHistoryStorage.processQueue")
    @Injected() private var storage: FileStorage!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var settings: SettingsManager!
    @Injected() private var algorithmTelemetryManager: AlgorithmTelemetryManager!

    /// Temp basal end reports already written to telemetry (the pump can report one more than once).
    private var loggedTempBasalReports = Set<String>()

    private let updateSubject = PassthroughSubject<Void, Never>()

    var updatePublisher: AnyPublisher<Void, Never> {
        updateSubject.eraseToAnyPublisher()
    }

    private let context: NSManagedObjectContext

    init(resolver: Resolver, context: NSManagedObjectContext? = nil) {
        self.context = context ?? CoreDataStack.shared.newTaskContext()
        injectServices(resolver)
    }

    typealias PumpEvent = PumpEventStored.EventType
    typealias TempType = PumpEventStored.TempType

    private func roundDose(_ dose: Double, toIncrement increment: Double) -> Decimal {
        let roundedValue = (dose / increment).rounded() * increment
        return Decimal(roundedValue)
    }

    func storePumpEvents(_ events: [NewPumpEvent]) async throws {
        try await context.perform {
            for event in events {
                let existingEvents: [PumpEventStored] = try CoreDataStack.shared.fetchEntities(
                    ofType: PumpEventStored.self,
                    onContext: self.context,
                    predicate: NSPredicate.duplicates(event.date),
                    key: "timestamp",
                    ascending: false,
                    batchSize: 50
                ) as? [PumpEventStored] ?? []

                switch event.type {
                case .bolus:

                    guard let dose = event.dose else { continue }
                    let amount = self.roundDose(
                        dose.unitsInDeliverableIncrements,
                        toIncrement: Double(self.settings.preferences.bolusIncrement)
                    )

                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")

                        if let existingEvent = existingEvents.first(where: { $0.type == EventType.bolus.rawValue }) {
                            if existingEvent.timestamp == event.date {
                                if let existingAmount = existingEvent.bolus?.amount, amount < existingAmount as Decimal {
                                    // Update existing event with new smaller value
                                    existingEvent.bolus?.amount = amount as NSDecimalNumber
                                    existingEvent.bolus?.isSMB = dose.automatic ?? true
                                    existingEvent.isUploadedToNS = false
                                    existingEvent.isUploadedToHealth = false
                                    existingEvent.isUploadedToTidepool = false

                                    debug(.coreData, "Updated existing event with smaller value: \(amount)")
                                }
                            }
                        }
                        continue
                    }

                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    // restrict entry to now or past
                    newPumpEvent.timestamp = event.date > Date() ? Date() : event.date
                    newPumpEvent.type = PumpEvent.bolus.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false

                    let newBolusEntry = BolusStored(context: self.context)
                    newBolusEntry.pumpEvent = newPumpEvent
                    newBolusEntry.amount = NSDecimalNumber(decimal: amount)
                    newBolusEntry.isExternal = dose.manuallyEntered
                    newBolusEntry.isSMB = dose.automatic ?? true

                case .tempBasal:
                    guard let dose = event.dose else { continue }

                    // Telemetry: when a temp basal ends or is cancelled the pump reports the units
                    // it really delivered. Logged once per report, so basal can be totalled
                    // exactly instead of estimated. Logging only; nothing here affects dosing.
                    if let deliveredUnits = dose.deliveredUnits {
                        let reportKey = "\(event.date.timeIntervalSince1970)|\(deliveredUnits)"
                        if !self.loggedTempBasalReports.contains(reportKey) {
                            if self.loggedTempBasalReports.count > 400 { self.loggedTempBasalReports.removeAll() }
                            self.loggedTempBasalReports.insert(reportKey)
                            self.algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                                kind: .pumpTempBasal,
                                timestamp: event.date,
                                windowId: nil,
                                payload: [
                                    "rate": .double(dose.unitsPerHour),
                                    "minutes": .double((dose.endDate - dose.startDate).timeInterval / 60),
                                    "deliveredUnits": .double(deliveredUnits),
                                    "finished": .bool(true)
                                ]
                            ))
                        }
                    }

                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")
                        continue
                    }

                    let rate = Decimal(dose.unitsPerHour)
                    let minutes = (dose.endDate - dose.startDate).timeInterval / 60
                    let delivered = dose.deliveredUnits
                    let date = event.date

                    let isCancel = delivered != nil
                    guard !isCancel else { continue }

                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    newPumpEvent.timestamp = date
                    newPumpEvent.type = PumpEvent.tempBasal.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false

                    let newTempBasal = TempBasalStored(context: self.context)
                    newTempBasal.pumpEvent = newPumpEvent
                    newTempBasal.duration = Int16(round(minutes))
                    newTempBasal.rate = rate as NSDecimalNumber
                    newTempBasal.tempType = TempType.absolute.rawValue

                    // Telemetry: the temp basal as it starts (rate and planned length).
                    self.algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                        kind: .pumpTempBasal,
                        timestamp: date,
                        windowId: nil,
                        payload: [
                            "rate": .double(dose.unitsPerHour),
                            "minutes": .double(minutes),
                            "finished": .bool(false)
                        ]
                    ))

                case .suspend:
                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")
                        continue
                    }
                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    newPumpEvent.timestamp = event.date
                    newPumpEvent.type = PumpEvent.pumpSuspend.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false
                    self.algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                        kind: .pumpSuspended, timestamp: event.date, windowId: nil, payload: [:]
                    ))

                case .resume:
                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")
                        continue
                    }
                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    newPumpEvent.timestamp = event.date
                    newPumpEvent.type = PumpEvent.pumpResume.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false
                    self.algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                        kind: .pumpResumed, timestamp: event.date, windowId: nil, payload: [:]
                    ))

                case .rewind:
                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")
                        continue
                    }
                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    newPumpEvent.timestamp = event.date
                    newPumpEvent.type = PumpEvent.rewind.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false

                    // Telemetry: pod swap (Omnipod) / cartridge change (Medtronic
                    // etc.) — useful for meal-analysis context (absorption can
                    // differ at fresh vs end-of-pod-life sites). Rewind is the
                    // canonical marker; prime follows but we only emit once.
                    self.algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                        kind: .podChanged,
                        timestamp: event.date,
                        windowId: nil,
                        payload: [
                            "source": .string("pumpRewind")
                        ]
                    ))

                case .prime:
                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")
                        continue
                    }
                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    newPumpEvent.timestamp = event.date
                    newPumpEvent.type = PumpEvent.prime.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false

                case .alarm:
                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")
                        continue
                    }
                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    newPumpEvent.timestamp = event.date
                    newPumpEvent.type = PumpEvent.pumpAlarm.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false
                    newPumpEvent.note = event.title

                case .replaceComponent(componentType: .infusionSet),
                     .replaceComponent(componentType: .pump):
                    guard existingEvents.isEmpty else {
                        // Duplicate found, do not store the event
                        debug(.coreData, "Duplicate event found with timestamp: \(event.date)")
                        continue
                    }
                    let newPumpEvent = PumpEventStored(context: self.context)
                    newPumpEvent.id = UUID().uuidString
                    newPumpEvent.timestamp = event.date
                    newPumpEvent.type = PumpEvent.siteChange.rawValue
                    newPumpEvent.isUploadedToNS = false
                    newPumpEvent.isUploadedToHealth = false
                    newPumpEvent.isUploadedToTidepool = false

                default:
                    continue
                }
            }

            do {
                guard self.context.hasChanges else { return }
                try self.context.save()

                self.updateSubject.send(())
                debug(.coreData, "\(DebuggingIdentifiers.succeeded) stored pump events in Core Data")
            } catch let error as NSError {
                debug(.coreData, "\(DebuggingIdentifiers.failed) failed to store pump events with error: \(error.userInfo)")
                throw error
            }
        }
    }

    func storeExternalInsulinEvent(amount: Decimal, timestamp: Date) async {
        // Telemetry: capture externally-administered insulin too. Important for ISF
        // tuning analysis: a manual pen dose followed by a BG drop tells us about
        // sensitivity at that moment.
        if settings.settings.telemetryEnabled {
            algorithmTelemetryManager?.logEvent(AlgorithmTelemetryEvent(
                kind: .externalBolus,
                timestamp: timestamp,
                windowId: settings.settings.mealWindowId,
                payload: [
                    "units": .from(amount),
                    "duringMealWindow": .bool(settings.settings.mealWindowActivationDate != nil)
                ]
            ))
        }
        await context.perform {
            // create pump event
            let newPumpEvent = PumpEventStored(context: self.context)
            newPumpEvent.id = UUID().uuidString
            // restrict entry to now or past
            newPumpEvent.timestamp = timestamp > Date() ? Date() : timestamp
            newPumpEvent.type = PumpEvent.bolus.rawValue
            newPumpEvent.isUploadedToNS = false
            newPumpEvent.isUploadedToHealth = false
            newPumpEvent.isUploadedToTidepool = false

            // create bolus entry and specify relationship to pump event
            let newBolusEntry = BolusStored(context: self.context)
            newBolusEntry.pumpEvent = newPumpEvent
            newBolusEntry.amount = amount as NSDecimalNumber
            newBolusEntry.isExternal = true // we are creating an external dose
            newBolusEntry.isSMB = false // the dose is manually administered

            do {
                guard self.context.hasChanges else { return }
                try self.context.save()
                debug(.coreData, "External insulin saved")
                self.updateSubject.send(())
            } catch {
                debug(.coreData, "Failed to store external insulin in context: \(error)")
            }
        }
    }

    func getPumpHistory() async throws -> [PumpHistoryEvent] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: NSPredicate.pumpHistoryLast24h,
            key: "timestamp",
            ascending: false,
            fetchLimit: 288
        )

        return await context.perform {
            guard let fetchedPumpEvents = results as? [PumpEventStored] else { return [] }

            return fetchedPumpEvents.map { event in
                switch event.type {
                case PumpEventStored.EventType.bolus.rawValue:
                    return PumpHistoryEvent(
                        id: event.id ?? UUID().uuidString,
                        type: .bolus,
                        timestamp: event.timestamp ?? Date(),
                        amount: event.bolus?.amount as Decimal?
                    )
                case PumpEventStored.EventType.tempBasal.rawValue:
                    return PumpHistoryEvent(
                        id: event.id ?? UUID().uuidString,
                        type: .tempBasal,
                        timestamp: event.timestamp ?? Date(),
                        amount: event.tempBasal?.rate as Decimal?,
                        duration: Int(event.tempBasal?.duration ?? 0)
                    )
                default:
                    return nil
                }
            }.compactMap { $0 }
        }
    }

    func determineBolusEventType(for event: PumpEventStored) -> PumpEventStored.EventType {
        guard let bolus = event.bolus else {
            return event.type.flatMap({ PumpEventStored.EventType(rawValue: $0) }) ?? .bolus
        }
        if bolus.isSMB {
            return .smb
        }
        if bolus.isExternal {
            return .isExternal
        }
        return event.type.flatMap({ PumpEventStored.EventType(rawValue: $0) }) ?? .bolus
    }

    func getPumpHistoryNotYetUploadedToNightscout() async throws -> [NightscoutTreatment] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: NSPredicate.pumpEventsNotYetUploadedToNightscout,
            key: "timestamp",
            ascending: false
        )

        return try await context.perform { [self] in
            guard let fetchedPumpEvents = results as? [PumpEventStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedPumpEvents.map { event in
                switch event.type {
                case PumpEvent.bolus.rawValue:
                    // eventType determines whether bolus is external, smb or manual (=administered via app by user)
                    let eventType = determineBolusEventType(for: event)
                    return NightscoutTreatment(
                        duration: nil,
                        rawDuration: nil,
                        rawRate: nil,
                        absolute: nil,
                        rate: nil,
                        eventType: eventType,
                        createdAt: event.timestamp,
                        enteredBy: NightscoutTreatment.local,
                        bolus: nil,
                        insulin: event.bolus?.amount as Decimal?,
                        notes: nil,
                        carbs: nil,
                        fat: nil,
                        protein: nil,
                        targetTop: nil,
                        targetBottom: nil,
                        id: event.id
                    )
                case PumpEvent.tempBasal.rawValue:
                    return NightscoutTreatment(
                        duration: Int(event.tempBasal?.duration ?? 0),
                        rawDuration: nil,
                        rawRate: nil,
                        absolute: event.tempBasal?.rate as Decimal?,
                        rate: event.tempBasal?.rate as Decimal?,
                        eventType: .nsTempBasal,
                        createdAt: event.timestamp,
                        enteredBy: NightscoutTreatment.local,
                        bolus: nil,
                        insulin: nil,
                        notes: nil,
                        carbs: nil,
                        fat: nil,
                        protein: nil,
                        targetTop: nil,
                        targetBottom: nil,
                        id: event.id
                    )
                case PumpEvent.pumpSuspend.rawValue:
                    return NightscoutTreatment(
                        duration: nil,
                        rawDuration: nil,
                        rawRate: nil,
                        absolute: nil,
                        rate: nil,
                        eventType: .nsNote,
                        createdAt: event.timestamp,
                        enteredBy: NightscoutTreatment.local,
                        bolus: nil,
                        insulin: nil,
                        notes: PumpEvent.pumpSuspend.rawValue,
                        carbs: nil,
                        fat: nil,
                        protein: nil,
                        targetTop: nil,
                        targetBottom: nil
                    )
                case PumpEvent.pumpResume.rawValue:
                    return NightscoutTreatment(
                        duration: nil,
                        rawDuration: nil,
                        rawRate: nil,
                        absolute: nil,
                        rate: nil,
                        eventType: .nsNote,
                        createdAt: event.timestamp,
                        enteredBy: NightscoutTreatment.local,
                        bolus: nil,
                        insulin: nil,
                        notes: PumpEvent.pumpResume.rawValue,
                        carbs: nil,
                        fat: nil,
                        protein: nil,
                        targetTop: nil,
                        targetBottom: nil
                    )
                case PumpEvent.rewind.rawValue:
                    return NightscoutTreatment(
                        duration: nil,
                        rawDuration: nil,
                        rawRate: nil,
                        absolute: nil,
                        rate: nil,
                        eventType: .nsInsulinChange,
                        createdAt: event.timestamp,
                        enteredBy: NightscoutTreatment.local,
                        bolus: nil,
                        insulin: nil,
                        notes: nil,
                        carbs: nil,
                        fat: nil,
                        protein: nil,
                        targetTop: nil,
                        targetBottom: nil
                    )
                case PumpEvent.siteChange.rawValue:
                    return NightscoutTreatment(
                        duration: nil,
                        rawDuration: nil,
                        rawRate: nil,
                        absolute: nil,
                        rate: nil,
                        eventType: .nsSiteChange,
                        createdAt: event.timestamp,
                        enteredBy: NightscoutTreatment.local,
                        bolus: nil,
                        insulin: nil,
                        notes: nil,
                        carbs: nil,
                        fat: nil,
                        protein: nil,
                        targetTop: nil,
                        targetBottom: nil
                    )
                case PumpEvent.pumpAlarm.rawValue:
                    return NightscoutTreatment(
                        duration: 30, // minutes
                        rawDuration: nil,
                        rawRate: nil,
                        absolute: nil,
                        rate: nil,
                        eventType: .nsAnnouncement,
                        createdAt: event.timestamp,
                        enteredBy: NightscoutTreatment.local,
                        bolus: nil,
                        insulin: nil,
                        notes: "Alarm \(String(describing: event.note)) \(PumpEvent.pumpAlarm.rawValue)",
                        carbs: nil,
                        fat: nil,
                        protein: nil,
                        targetTop: nil,
                        targetBottom: nil
                    )

                default:
                    return nil
                }
            }.compactMap { $0 }
        }
    }

    func getPumpHistoryNotYetUploadedToHealth() async throws -> [PumpHistoryEvent] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: NSPredicate.pumpEventsNotYetUploadedToHealth,
            key: "timestamp",
            ascending: false
        )

        return try await context.perform {
            guard let fetchedPumpEvents = results as? [PumpEventStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedPumpEvents.map { event in
                switch event.type {
                case PumpEvent.bolus.rawValue:
                    return PumpHistoryEvent(
                        id: event.id ?? UUID().uuidString,
                        type: .bolus,
                        timestamp: event.timestamp ?? Date(),
                        amount: event.bolus?.amount as Decimal?
                    )
                case PumpEvent.tempBasal.rawValue:
                    if let id = event.id, let timestamp = event.timestamp, let tempBasal = event.tempBasal,
                       let tempBasalRate = tempBasal.rate
                    {
                        return PumpHistoryEvent(
                            id: id,
                            type: .tempBasal,
                            timestamp: timestamp,
                            amount: tempBasalRate as Decimal,
                            duration: Int(tempBasal.duration)
                        )
                    } else {
                        return nil
                    }
                default:
                    return nil
                }
            }.compactMap { $0 }
        }
    }

    func getPumpHistoryNotYetUploadedToTidepool() async throws -> [PumpHistoryEvent] {
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: NSPredicate.pumpEventsNotYetUploadedToTidepool,
            key: "timestamp",
            ascending: false
        )

        return try await context.perform {
            guard let fetchedPumpEvents = results as? [PumpEventStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedPumpEvents.map { event in
                switch event.type {
                case PumpEvent.bolus.rawValue:
                    return PumpHistoryEvent(
                        id: event.id ?? UUID().uuidString,
                        type: .bolus,
                        timestamp: event.timestamp ?? Date(),
                        amount: event.bolus?.amount as Decimal?,
                        isSMB: event.bolus?.isSMB ?? true,
                        isExternal: event.bolus?.isExternal ?? false
                    )
                case PumpEvent.tempBasal.rawValue:
                    if let id = event.id, let timestamp = event.timestamp, let tempBasal = event.tempBasal,
                       let tempBasalRate = tempBasal.rate
                    {
                        return PumpHistoryEvent(
                            id: id,
                            type: .tempBasal,
                            timestamp: timestamp,
                            amount: tempBasalRate as Decimal,
                            duration: Int(tempBasal.duration)
                        )
                    } else {
                        return nil
                    }

                default:
                    return nil
                }
            }.compactMap { $0 }
        }
    }
}
