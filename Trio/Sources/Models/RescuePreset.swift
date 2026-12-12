import Foundation

/// A curated rescue-carbs item the user can tap to log when treating a low.
/// Stored as a list in `TrioSettings.rescuePresets` (user-customizable).
/// Each instance records via `CarbEntryStored` with `isRescueCarbs = true`
/// and `rescuePresetName = preset.name`, so analytics can stratify BG
/// recovery curves by what was eaten — does a granola bar yield a longer,
/// more durable recovery than jelly beans? Per-preset answer falls out of
/// the data once enough events accumulate.
struct RescuePreset: Codable, Equatable, Identifiable {
    /// Stable identifier so settings reorders / renames are durable.
    let id: UUID
    /// Display name. Becomes `rescuePresetName` on the carb entry.
    var name: String
    /// Fast carbs (g) — the "rescue" payload.
    var carbs: Decimal
    /// Optional fat content — matters for the long-term durability story.
    /// nil = unknown, NOT zero.
    var fat: Decimal?
    /// Optional protein content. nil = unknown, NOT zero.
    var protein: Decimal?
    /// Display emoji or short marker for the picker UI.
    var emoji: String?
    /// Free-text notes shown beneath the name in the picker
    /// (e.g. "fast onset, ~20 min absorption", "may rebound").
    var notes: String?
    /// On the watch's Rescue carbs list. Nil (presets saved before this existed) counts as on.
    var starred: Bool?

    /// Works fast (juice, glucose tabs). Nil (saved before this existed) counts as not fast.
    /// Fast foods head the rescue lists when glucose is under `fastFirstBelow`.
    var fast: Bool?

    var onWatch: Bool { starred ?? true }
    var isFast: Bool { fast ?? false }

    /// Under this glucose the fast foods come first. From his own rescues: a slower bar taken at
    /// 83 or above never went under 75; taken at 78 or below it went under 70 six times in seven.
    static let fastFirstBelow: Decimal = 80

    /// The list in the order to offer it: fast foods first when glucose is under the line,
    /// the others first when it is not. Order within each group stays as in settings.
    static func ordered(_ list: [RescuePreset], glucose: Decimal?) -> [RescuePreset] {
        guard let glucose, glucose > 0, list.contains(where: \.isFast) else { return list }
        let fastFirst = glucose < fastFirstBelow
        return list.filter { $0.isFast == fastFirst } + list.filter { $0.isFast != fastFirst }
    }

    init(
        id: UUID = UUID(),
        name: String,
        carbs: Decimal,
        fat: Decimal? = nil,
        protein: Decimal? = nil,
        emoji: String? = nil,
        notes: String? = nil,
        starred: Bool? = nil,
        fast: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.carbs = carbs
        self.fat = fat
        self.protein = protein
        self.emoji = emoji
        self.notes = notes
        self.starred = starred
        self.fast = fast
    }

    /// Empty by design. The rescue-preset list is user-owned — the
    /// user adds their own items via Settings (knowing their own
    /// stash and what works for their physiology). Shipping curated
    /// defaults would presume what the user keeps on hand and would
    /// pollute the per-preset BG-recovery analytics with items that
    /// never get used. Fresh installs see an empty list and the
    /// RescueCarbsSheet's custom-entry path until presets are added.
    static let defaults: [RescuePreset] = []
}

extension RescuePreset {
    /// Rescue foods named on Z-Score that this phone does not have (a JSON list of name and
    /// carbs). Each name is added once, off the watch; one deleted here later does not come back.
    /// Carbs are held to 5...60. Returns the list with the new ones added, or nil when nothing is new.
    static func importing(_ json: String, into list: [RescuePreset]) -> [RescuePreset]? {
        guard let data = json.data(using: .utf8),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return nil }
        var seen = Set(UserDefaults.standard.stringArray(forKey: "RescuePreset.importedNames") ?? [])
        var out = list
        var added = false
        for item in items.prefix(100) {
            guard let raw = item["name"] as? String else { continue }
            let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
            let key = name.lowercased()
            guard !name.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            guard !out.contains(where: { $0.name.lowercased() == key }) else { continue }
            let grams = (item["carbs"] as? NSNumber)?.intValue ?? 15
            out.append(RescuePreset(name: name, carbs: Decimal(min(max(grams, 5), 60)), starred: false))
            added = true
        }
        UserDefaults.standard.set(Array(seen), forKey: "RescuePreset.importedNames")
        return added ? out : nil
    }
}
