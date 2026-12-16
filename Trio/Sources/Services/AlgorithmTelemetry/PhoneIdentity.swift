import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// Which phone this is (owner, 2026-12-15). Trio runs on a main phone and backups, and before this
/// every phone uploaded to the same records, so a backup could overwrite the main phone's hourly
/// loop records, daily summaries, settings snapshots, meal list and photo list in Z-Score.
///
/// Each phone now has a name and a short id, asked for on first launch. Both are kept in this
/// phone's UserDefaults, never in the Keychain, because iCloud copies the Keychain to the other
/// phones. The name is tied to this phone's identifierForVendor, so a phone set up from another
/// phone's backup is asked for its own name, and does not upload until it has one.
///
/// Only the phone marked as the main phone sends data automatically: the Firestore upload,
/// the GitHub telemetry push and Nightscout uploads. The other phones still read from Z-Score
/// (medications, meal edits, meal names, judge proposals), and a change made by hand on them
/// (a medication dose, a meal name) is still sent. Every Firestore record carries phoneName and
/// phoneId, so Z-Score can tell which phone wrote it.
enum PhoneIdentity {
    static let nameKey = "PhoneIdentity.name"
    static let idKey = "PhoneIdentity.id"
    static let vendorKey = "PhoneIdentity.vendor"
    static let uploadsKey = "PhoneIdentity.uploads"
    /// Set when another phone was seen uploading recently; shown on the Telemetry page.
    static let otherUploaderKey = "PhoneIdentity.otherUploader"
    static let lastUploaderCheckKey = "PhoneIdentity.lastUploaderCheck"
    static let lastReminderKey = "PhoneIdentity.lastReminder"

    private static var defaults: UserDefaults { UserDefaults.standard }

    private static var vendorId: String? { UIDevice.current.identifierForVendor?.uuidString }

    private static func clean(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a name is set and it belongs to this phone (not copied from another phone's backup).
    static var isCurrent: Bool {
        guard !clean(defaults.string(forKey: nameKey)).isEmpty,
              !clean(defaults.string(forKey: idKey)).isEmpty
        else { return false }
        // If either id is missing the phone cannot be told apart; keep the name rather than nag.
        guard let stored = defaults.string(forKey: vendorKey), let now = vendorId else { return true }
        return stored == now
    }

    /// The first-launch prompt shows while this is true.
    static var needsName: Bool { !isCurrent }

    /// This phone's name, or nil before it has one.
    static var name: String? { isCurrent ? clean(defaults.string(forKey: nameKey)) : nil }

    /// This phone's short id, or nil before it has a name.
    static var id: String? { isCurrent ? clean(defaults.string(forKey: idKey)) : nil }

    /// Whether this phone sends data automatically. Off until the phone is named and the owner
    /// turns it on, and off on a copy of another phone.
    static var uploads: Bool { isCurrent && defaults.bool(forKey: uploadsKey) }

    /// Saves the name (and the main-phone choice). A phone that had no name of its own gets a new id.
    static func save(name newName: String, uploads newUploads: Bool) {
        let trimmed = clean(newName)
        guard !trimmed.isEmpty else { return }
        if !isCurrent || clean(defaults.string(forKey: idKey)).isEmpty {
            let fresh = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
            defaults.set(String(fresh), forKey: idKey)
        }
        if let vendorId { defaults.set(vendorId, forKey: vendorKey) }
        defaults.set(trimmed, forKey: nameKey)
        setUploads(newUploads)
    }

    static func setUploads(_ value: Bool) {
        defaults.set(value, forKey: uploadsKey)
        if !value { defaults.removeObject(forKey: otherUploaderKey) }
    }

    /// Added to every Firestore record this phone writes.
    static var firestoreFields: [String: Any] {
        guard let name, let id else { return [:] }
        return ["phoneName": ["stringValue": name], "phoneId": ["stringValue": id]]
    }

    /// One local notification at most every 12 hours when this phone is running a pump on closed
    /// loop but is not the uploading phone, so a switch to a backup does not leave Z-Score empty.
    static func remindIfRunningPumpWithoutUploads(hasPump: Bool, closedLoop: Bool) {
        guard hasPump, closedLoop, isCurrent, !uploads else { return }
        let now = Date().timeIntervalSince1970
        guard now - defaults.double(forKey: lastReminderKey) > 12 * 3600 else { return }
        defaults.set(now, forKey: lastReminderKey)
        let content = UNMutableNotificationContent()
        content.title = "This phone is not sending data"
        content.body = "\(name ?? "This phone") is running your pump, but Main phone is off, so nothing reaches Z-Score or Nightscout. Turn it on in Telemetry settings, and off on your other phones."
        let request = UNNotificationRequest(identifier: "PhoneIdentity.notUploading", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}

/// The required first-launch prompt: a name for this phone, and whether it is the main phone.
struct PhoneNameSheetView: View {
    var onDone: () -> Void

    @State private var name: String = ""
    @State private var uploads: Bool = false

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section(
                    header: Text("Name this phone"),
                    footer: Text(
                        "Trio can run on more than one of your phones. This name goes with everything this phone sends to Z-Score, so you can tell the phones apart."
                    )
                ) {
                    TextField("For example: Main iPhone", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }
                Section(
                    footer: Text(
                        "Turn this on only on the phone that is wearing your pod. When it is off, this phone sends nothing automatically to Z-Score, the telemetry repo or Nightscout, but it still reads your meals and medications. You can change this later on the Telemetry page."
                    )
                ) {
                    Toggle("Main phone: send data", isOn: $uploads)
                }
            }
            .navigationTitle("This phone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        PhoneIdentity.save(name: trimmed, uploads: uploads)
                        onDone()
                    }
                    .disabled(trimmed.isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(true)
    }
}
