import Foundation
import LoopKitUI
import SwiftUI

struct SettingItem: Identifiable {
    let id = UUID()
    let title: String
    let view: Screen
    let searchContents: [String]?
    let path: [String]?
    /// Maps a `searchContents` string to the exact label used in `SettingInputSection`
    /// when the two differ (e.g. `"Max IOB"` → `"Maximum Insulin on Board (IOB)"`).
    /// Entries whose searchContents string already matches the label don't need an entry here.
    let scrollTargetLabels: [String: String]?

    init(
        title: String,
        view: Screen,
        searchContents: [String]? = nil,
        scrollTargetLabels: [String: String]? = nil,
        path: [String]? = nil
    ) {
        self.title = title
        self.view = view
        self.searchContents = searchContents
        self.scrollTargetLabels = scrollTargetLabels
        self.path = path
    }
}

/// A menu row with a second line saying what is inside or what is set now.
struct SettingsMenuRow: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }
}

struct FilteredSettingItem: Identifiable {
    let id = UUID()
    let settingItem: SettingItem
    let matchedContent: String
    /// The label string used as the scroll/highlight target in the destination view.
    /// Falls back to `matchedContent` when no explicit mapping exists.
    var scrollLabel: String {
        settingItem.scrollTargetLabels?[matchedContent] ?? matchedContent
    }
}

enum SettingItems {
    /// The first screen of Settings: seven rows by what he came to do.
    static let trioConfig = [
        SettingItem(
            title: String(localized: "Therapy", comment: "Therapy menu item in the Settings main view."),
            view: .therapySettings
        ),
        SettingItem(title: String(localized: "Alerts", comment: "Alerts menu item in the Settings main view."), view: .notificationSettings),
        SettingItem(
            title: String(localized: "Medications and Log", comment: "Medications menu item in the Settings main view."),
            view: .medications
        ),
        SettingItem(title: String(localized: "Devices", comment: "Devices menu item in the Settings main view."), view: .devices),
        SettingItem(
            title: String(localized: "Data and Services", comment: "Services menu item in the Settings main view."),
            view: .serviceSettings
        ),
        SettingItem(
            title: String(localized: "Algorithm", comment: "Algorithm menu item in the Settings main view."),
            view: .algorithmSettings
        ),
        SettingItem(title: String(localized: "App", comment: "App menu item in the Settings main view."), view: .featureSettings)
    ]

    /// The line under each row of the first screen: what is inside, or what is set now.
    static func detail(for screen: Screen) -> String {
        let defaults = UserDefaults.standard
        switch screen {
        case .therapySettings:
            return "Profiles, basal, ratios, sensitivity, targets, limits"
        case .notificationSettings:
            let levels = (defaults.object(forKey: LowAlertConfig.levelsEnabledKey) as? Bool) ?? true
            let nightOn = (defaults.object(forKey: NightConfig.enabledKey) as? Bool) ?? true
            let start = (defaults.object(forKey: NightConfig.startHourKey) as? Int) ?? 21
            let end = (defaults.object(forKey: NightConfig.endHourKey) as? Int) ?? 7
            let lows = levels ? "3 low levels" : "1 low level"
            let night = nightOn ? "night \(MedStore.hourText(start)) to \(MedStore.hourText(end))" : "night hours off"
            return lows + " · " + night
        case .medications:
            let items = MedStore.plan?.items ?? []
            guard !items.isEmpty else { return "Groups, reminders, health record" }
            let now = Date()
            let taken = items.filter { MedStore.takenAt($0.id, on: now) != nil }.count
            return "\(taken) of \(items.count) logged today"
        case .devices:
            return "Pump, CGM, watch"
        case .serviceSettings:
            return "Z-Score upload, Nightscout, Apple Health, AI"
        case .algorithmSettings:
            return "SMB, autosens, dynamic, Smart Sense, meals"
        case .featureSettings:
            return "Look, icon, shortcuts, remote control, export, help"
        default:
            return ""
        }
    }

    static let devicesItems = [
        SettingItem(title: "Insulin Pump", view: .pumpConfig, path: ["Devices"]),
        SettingItem(
            title: "CGM",
            view: .cgm,
            searchContents: ["Smooth Glucose Value"],
            path: ["Devices", "Continuous Glucose Monitor"]
        ),
        SettingItem(title: "Smart Watch", view: .watch, path: ["Devices"]),
        SettingItem(
            title: "Apple Watch",
            view: .watch,
            searchContents: ["Display on Watch", "Show Protein and Fat", "Confirm Bolus Faster"],
            path: ["Devices", "Smart Watch", "Apple Watch"]
        ),
        SettingItem(
            title: "Contact Image",
            view: .watch,
            searchContents: ["Display on Watch", "Watch Complication"],
            path: ["Devices", "Smart Watch", "Apple Watch", "Contact Image"]
        )
    ]

    static let therapyItems = [
        SettingItem(
            title: "Units and Limits",
            view: .unitsAndLimits,
            searchContents: [
                "Glucose Units",
                "Max Basal",
                "Max Bolus",
                "Max IOB",
                "Max COB",
                "Minimum Safety Threshold",
                "Delivery Limits"
            ],
            scrollTargetLabels: [
                "Max IOB": "Maximum Insulin on Board (IOB)",
                "Max Bolus": "Maximum Bolus",
                "Max Basal": "Maximum Basal Rate",
                "Max COB": "Maximum Carbs on Board (COB)"
            ],
            path: ["Therapy Settings", "Units and Limits"]
        ),
        SettingItem(
            title: "Therapy Profiles",
            view: .therapyProfileList,
            searchContents: [
                "Weekday",
                "Weekend",
                "Profile Schedule",
                "Automatic Profile Switch"
            ],
            path: ["Therapy Settings", "Therapy Profiles"]
        ),
        SettingItem(title: "Basal Rates", view: .basalProfileEditor, path: ["Therapy Settings"]),
        SettingItem(title: "Insulin Sensitivities", view: .isfEditor, path: ["Therapy Settings"]),
        SettingItem(title: "ISF", view: .isfEditor, path: ["Therapy Settings"]),
        SettingItem(title: "Carb Ratios", view: .crEditor, path: ["Therapy Settings"]),
        SettingItem(title: "CR", view: .crEditor, path: ["Therapy Settings"]),
        SettingItem(title: "Glucose Targets", view: .targetsEditor, path: ["Therapy Settings"])
    ]

    static let algorithmItems = [
        SettingItem(
            title: "Autosens",
            view: .autosensSettings,
            searchContents: ["Autosens Max", "Autosens Min", "Rewind Resets Autosens"],
            path: ["Algorithm", "Autosens"]
        ),
        SettingItem(
            title: "Super Micro Bolus (SMB)",
            view: .smbSettings,
            searchContents: [
                "Enable SMB Always",
                "Enable SMB With COB",
                "Enable SMB With Temporary Target",
                "Enable SMB After Carbs",
                "Enable SMB With High Glucose",
                "High Glucose Target",
                "Allow SMB With High Temporary Target",
                "Enable UAM",
                "Max SMB Basal Minutes",
                "Max UAM SMB Basal Minutes",
                "Max Allowed Glucose Rise for SMB"
            ],
            scrollTargetLabels: [
                "Enable SMB With Temporary Target": "Enable SMB With Temptarget",
                "Allow SMB With High Temporary Target": "Allow SMB With High Temptarget",
                "Max UAM SMB Basal Minutes": "Max UAM Basal Minutes",
                "High Glucose Target": "Enable SMB With High Glucose"
            ],
            path: ["Algorithm", "Super Micro Bolus (SMB)"]
        ),
        SettingItem(
            title: "Dynamic Settings",
            view: .dynamicISF,
            searchContents: [
                "Dynamic ISF",
                "Sigmoid",
                "Logarithmic",
                "Adjustment Factor (AF)",
                "Sigmoid Adjustment Factor",
                "Weighted Average of TDD",
                "Adjust Basal"
            ],
            path: ["Algorithm", "Dynamic Sensitivity"]
        ),
        SettingItem(
            title: "Target Behavior",
            view: .targetBehavior,
            searchContents: [
                "High Temptarget Raises Sensitivity",
                "Low Temptarget Lowers Sensitivity",
                "Sensitivity Raises Target",
                "Resistance Lowers Target",
                "Half Basal Exercise Target"
            ],
            scrollTargetLabels: [
                "High Temptarget Raises Sensitivity": "High Temp Target Raises Sensitivity",
                "Low Temptarget Lowers Sensitivity": "Low Temp Target Lowers Sensitivity"
            ],
            path: ["Algorithm", "Target Behavior"]
        ),
        SettingItem(
            title: "Additionals",
            view: .algorithmAdvancedSettings,
            searchContents: [
                "Max Daily Safety Multiplier",
                "Current Basal Safety Multiplier",
                "Use Custom Peak Time",
                "Duration of Insulin Action", "DIA",
                "Insulin Peak Time",
                "Skip Neutral Temps",
                "Unsuspend If No Temp",
                "SMB Delivery Ratio",
                "SMB Interval",
                "Min 5m Carbimpact",
                "Remaining Carbs Fraction",
                "Remaining Carbs Cap",
                "Noisy CGM Target Multiplier"
            ],
            scrollTargetLabels: [
                "Min 5m Carbimpact": "Min 5m Carb Impact",
                "Remaining Carbs Fraction": "Remaining Carbs Percentage",
                "Noisy CGM Target Multiplier": "Noisy CGM Target Increase"
            ],
            path: ["Algorithm", "Additionals"]
        )
    ]

    static let trioFeaturesItems = [
        SettingItem(
            title: "Bolus Calculator",
            view: .bolusCalculatorConfig,
            searchContents: [
                "Display Meal Presets",
                "Recommended Bolus Percentage",
                "Enable Reduced Bolus Factor",
                "Reduced Bolus Factor",
                "Enable Super Bolus",
                "Super Bolus Factor",
                "Very Low Glucose Warning"
            ],
            scrollTargetLabels: [
                "Enable Reduced Bolus Factor": "Enable Reduced Bolus Option",
                "Reduced Bolus Factor": "Enable Reduced Bolus Option",
                "Enable Super Bolus": "Enable Super Bolus Option",
                "Super Bolus Factor": "Enable Super Bolus Option"
            ],
            path: ["Algorithm", "Bolus Calculator"]
        ),
        SettingItem(
            title: "Meal Settings",
            view: .mealSettings,
            searchContents: [
                "Max Carbs",
                "Max Meal Absorption Time",
                "Max Fat",
                "Max Protein",
                "Enable Fat and Protein Entries",
                "Fat and Protein Delay",
                "Spread Interval",
                "Fat and Protein Percentage",
                "FPU"
            ],
            scrollTargetLabels: [
                "Max Fat": "Enable Fat and Protein Entries",
                "Max Protein": "Enable Fat and Protein Entries",
                "Fat and Protein Delay": "Enable Fat and Protein Entries",
                "Spread Interval": "Enable Fat and Protein Entries",
                "Fat and Protein Percentage": "Enable Fat and Protein Entries",
                "FPU": "Enable Fat and Protein Entries"
            ],
            path: ["Algorithm", "Meal Settings"]
        ),
        SettingItem(
            title: "Shortcuts",
            view: .shortcutsConfig,
            searchContents: ["Allow Bolusing with Shortcuts"],
            path: ["App", "Shortcuts"]
        ),
        SettingItem(
            title: "Remote Control",
            view: .remoteControlConfig,
            searchContents: ["Remote Control"],
            path: ["App", "Remote Control"]
        ),
        SettingItem(
            title: "User Interface",
            view: .userInterfaceSettings,
            searchContents: [
                "Show X-Axis Grid Lines",
                "Show Y-Axis Grid Lines",
                "Show Low and High Thresholds",
                "Low Threshold",
                "High Threshold",
                "eA1c/GMI Display Unit",
                "Show Carbs Required Badge",
                "Carbs Required Threshold",
                "Forecast Display Type",
                "Bolus Display Threshold",
                "Cone",
                "Lines",
                "Appearance",
                "Dark Mode",
                "Light Mode",
                "Dark Scheme",
                "Light Scheme",
                "Glucose Color Scheme",
                "Time in Range Type",
                "Time in Tight Range (TITR)",
                "Time in Normoglycemia (TING)",
                "X-Axis Interval Step",
                "Require Adjustments Confirmation"
            ],
            scrollTargetLabels: [
                "Show Y-Axis Grid Lines": "Show X-Axis Grid Lines",
                "High Threshold": "Low Threshold",
                "Cone": "Forecast Display Type",
                "Lines": "Forecast Display Type",
                "Dark Mode": "Appearance",
                "Light Mode": "Appearance",
                "Time in Tight Range (TITR)": "Time in Range Type",
                "Time in Normoglycemia (TING)": "Time in Range Type",
                "Dark Scheme": "Appearance",
                "Light Scheme": "Appearance",
                "X-Axis Interval Step": "Show X-Axis Grid Lines",
                "Carbs Required Threshold": "Show Carbs Required Badge"
            ],
            path: ["App", "User Interface"]
        ),
        SettingItem(
            title: "App Icons",
            view: .iconConfig,
            searchContents: ["Trio Icon"],
            path: ["App", "App Icons"]
        ),
        SettingItem(
            title: "App Diagnostics",
            view: .appDiagnostics,
            searchContents: ["Anonymized Data Sharing"],
            path: ["Data and Services", "App Diagnostics"]
        ),
        SettingItem(
            title: "Physio Testing",
            view: .physioTesting,
            searchContents: [
                "Physio Test",
                "Absorption Test",
                "Carb Absorption",
                "Meal Test",
                "Absorption Curve",
                "Pure Carbs",
                "Mixed Meal"
            ],
            path: ["Algorithm", "Physio Testing"]
        ),
        SettingItem(
            title: "Smart Sense",
            view: .smartSenseSettings,
            searchContents: [
                "Smart Sense",
                "Garmin",
                "Sensitivity",
                "Garmin Integration",
                "Body Battery",
                "Sleep Score",
                "HRV",
                "Cronometer",
                "Meal Detection",
                "Sensitivity Slider",
                "Factor Weights"
            ],
            path: ["Algorithm", "Smart Sense"]
        )
    ]

    static let notificationItems = [
        SettingItem(title: "Manage iOS Preferences", view: .notificationSettings),
        SettingItem(
            title: "Trio Notifications",
            view: .glucoseNotificationSettings,
            searchContents: [
                "Always Notify Pump",
                "Always Notify CGM",
                "Always Notify Carb",
                "Always Notify Algorithm",
                "Show Glucose App Badge",
                "Glucose Notifications",
                "Add Glucose Source to Alarm",
                "Low Glucose Alarm Limit",
                "High Glucose Alarm Limit"
            ],
            scrollTargetLabels: [
                "Low Glucose Alarm Limit": "Glucose Notifications",
                "High Glucose Alarm Limit": "Glucose Notifications"
            ],
            path: ["Alerts"] // Glucose
        ),
        SettingItem(
            title: "Live Activity",
            view: .liveActivitySettings,
            searchContents: [
                "Enable Live Activity",
                "Lock Screen Widget Style"
            ],
            path: ["Alerts", "How Alerts Arrive", "Live Activity"]
        ),
        SettingItem(
            title: "Calendar Events",
            view: .calendarEventSettings,
            searchContents: [
                "Create Calendar Events",
                "Choose Calendar",
                "Display Emojis as Labels",
                "Display IOB and COB"
            ],
            path: ["Alerts", "How Alerts Arrive", "Calendar Events"]
        )
    ]

    static let serviceItems = [
        SettingItem(
            title: "Nightscout",
            view: .nighscoutConfig,
            searchContents: [
                "Import Settings",
                "Backfill Glucose"
            ],
            path: ["Data and Services", "Nightscout"]
        ),
        SettingItem(
            title: "Nightscout Upload",
            view: .nighscoutConfig,
            searchContents: [
                "Allow Uploading to Nightscout",
                "Upload Glucose"
            ],
            path: ["Data and Services", "Nightscout", "Upload"]
        ),
        SettingItem(
            title: "Nightscout Fetch & Remote Control",
            view: .nighscoutConfig,
            searchContents: [
                "Allow Fetching From Nightscout"
            ],
            path: ["Data and Services", "Nightscout", "Fetch and Remote Control"]
        ),
        SettingItem(title: "Tidepool", view: .serviceSettings, path: ["Data and Services"]),
        SettingItem(title: "Apple Health", view: .healthkit, path: ["Data and Services"]),
        SettingItem(
            title: "AI Analysis",
            view: .aiInsightsConfig,
            searchContents: [
                "Claude",
                "Quick Analysis",
                "Ask Claude",
                "Weekly Report",
                "AI Insights"
            ],
            path: ["Data and Services", "AI Analysis"]
        )
    ]

    static var allItems: [SettingItem] {
        trioConfig + devicesItems + therapyItems + algorithmItems + trioFeaturesItems + notificationItems + serviceItems
    }

    static func filteredItems(searchText: String) -> [FilteredSettingItem] {
        allItems.flatMap { item in
            var results = [FilteredSettingItem]()
            let searchLower = searchText.lowercased()

            let titleLocalized = item.title.localized
            let titleEnglish = item.title.englishLocalized

            if titleLocalized.localizedCaseInsensitiveContains(searchLower) ||
                titleEnglish.localizedCaseInsensitiveContains(searchLower)
            {
                results.append(FilteredSettingItem(settingItem: item, matchedContent: item.title))
            }

            if let contents = item.searchContents {
                let matched = contents.filter {
                    $0.localized.localizedCaseInsensitiveContains(searchLower) ||
                        $0.englishLocalized.localizedCaseInsensitiveContains(searchLower)
                }
                results.append(contentsOf: matched.map { FilteredSettingItem(settingItem: item, matchedContent: $0) })
            }

            return results
        }
    }
}

extension String {
    func localizedString(locale: Locale = .current) -> String {
        if locale.identifier == "en",
           let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return NSLocalizedString(self, bundle: bundle, comment: "")
        }
        return NSLocalizedString(self, comment: "")
    }

    var localized: String { localizedString() }
    var englishLocalized: String { localizedString(locale: Locale(identifier: "en")) }
}
