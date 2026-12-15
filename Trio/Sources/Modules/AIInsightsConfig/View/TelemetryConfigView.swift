import SwiftUI
import Swinject

/// Settings screen for the telemetry feature. Lives under AI Analysis → Configuration.
///
/// What the user does here:
/// 1. Generate a fine-grained Personal Access Token on github.com scoped to
///    `Contents: Read and Write` on the trio repo.
/// 2. Paste it into the PAT field (stored in iOS Keychain, not UserDefaults).
/// 3. (Optional) Edit repo / branch fields. Defaults are correct for most cases.
/// 4. Tap "Initialize Branch" once on first setup — creates the orphan telemetry branch.
/// 5. Toggle "Enable Telemetry" on. Pushes happen automatically on meal-window close
///    and app foreground.
struct TelemetryConfigView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    @StateObject private var vm = ViewModel()
    @State private var showResetConfirm = false

    var body: some View {
        Form {
            // MARK: This phone (owner, 2026-12-15)
            Section(
                header: Text("This phone"),
                footer: Text(
                    "Turn Main phone on only on the phone that is wearing your pod. When it is off, this phone sends nothing automatically to Z-Score, the telemetry repo or Nightscout, but it still reads your meals and medications. Everything this phone sends carries its name."
                )
            ) {
                HStack {
                    Text("Name")
                    Spacer()
                    TextField("Name this phone", text: $vm.phoneName)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .onChange(of: vm.phoneName) { _, _ in vm.savePhone() }
                }
                Toggle("Main phone: send data", isOn: $vm.phoneUploads)
                    .onChange(of: vm.phoneUploads) { _, _ in vm.savePhone() }
                    .disabled(vm.phoneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let warning = vm.otherUploader {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.footnote)
                }
            }
            .listRowBackground(Color.chart)

            // MARK: PAT input
            Section(
                header: Text("GitHub Personal Access Token"),
                footer: Text(
                    "Create a fine-grained PAT scoped to the trio repo with Contents: Read and Write permission. Stored securely in the iOS Keychain."
                )
            ) {
                HStack {
                    if vm.isTokenVisible {
                        TextField("github_pat_...", text: $vm.tokenInput)
                            .textContentType(.password)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } else {
                        SecureField("github_pat_...", text: $vm.tokenInput)
                            .textContentType(.password)
                    }
                    Button(action: { vm.isTokenVisible.toggle() }) {
                        Image(systemName: vm.isTokenVisible ? "eye.slash" : "eye")
                            .foregroundColor(.secondary)
                    }
                }

                Button(action: { vm.saveToken() }) {
                    HStack {
                        Image(systemName: "checkmark.circle")
                        Text("Save Token")
                    }
                }
                .disabled(vm.tokenInput.isEmpty)

                if vm.isTokenConfigured {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text("Token Configured")
                            .foregroundColor(.green)
                    }
                }
            }
            .listRowBackground(Color.chart)

            // MARK: Repo + branch
            Section(
                header: Text("Destination"),
                footer: Text("Telemetry commits land here. Repo must be private; the branch will be created as an orphan on first initialization.")
            ) {
                HStack {
                    Text("Repo")
                    Spacer()
                    TextField("owner/repo", text: $vm.repo)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: vm.repo) { _, new in vm.saveRepo(new) }
                }
                HStack {
                    Text("Branch")
                    Spacer()
                    TextField("telemetry", text: $vm.branch)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: vm.branch) { _, new in vm.saveBranch(new) }
                }
            }
            .listRowBackground(Color.chart)

            // MARK: One-time branch init
            Section(
                header: Text("Branch Setup"),
                footer: Text("Run this once on first setup. Creates the orphan telemetry branch on the repo above. Safe to re-run — does nothing if the branch already exists.")
            ) {
                Button(action: { vm.initializeBranch() }) {
                    HStack {
                        if vm.isInitializing {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.triangle.branch")
                        }
                        Text(vm.isInitializing ? "Initializing..." : "Initialize Telemetry Branch")
                    }
                }
                .disabled(vm.isInitializing || !vm.isTokenConfigured)
            }
            .listRowBackground(Color.chart)

            // MARK: Enable toggle
            Section(footer: Text("When enabled, meal-window events, loop decisions during active windows, daily settings snapshots, and per-meal outcome summaries are pushed to the destination branch on app foreground and after each meal-window close.")) {
                Toggle("Enable Telemetry", isOn: $vm.enabled)
                    .onChange(of: vm.enabled) { _, new in vm.saveEnabled(new) }
                    .disabled(!vm.isTokenConfigured)
            }
            .listRowBackground(Color.chart)

            // MARK: Garmin privacy gate
            Section(footer: Text("Garmin context is personal health data: sleep, HR, HRV, stress, body battery, fitness age. When ON, a curated subset is included in meal-window activation events + the daily garmin.jsonl snapshot. Doesn't affect SmartSense's use of the same data for dosing — only the export. Pod site age is always included; it's not health data and has direct dosing relevance.")) {
                Toggle("Include Garmin context in telemetry", isOn: $vm.includeGarmin)
                    .onChange(of: vm.includeGarmin) { _, new in vm.saveIncludeGarmin(new) }
            }
            .listRowBackground(Color.chart)

            // MARK: Status + manual push
            Section(header: Text("Status")) {
                HStack {
                    Text("Last Successful Push")
                    Spacer()
                    Text(vm.lastPushString).foregroundStyle(.secondary)
                }
                if let err = vm.lastError {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Last Error").foregroundStyle(.red)
                        Text(err).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button(action: { vm.pushNow() }) {
                    HStack {
                        if vm.isPushing {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.up.circle")
                        }
                        Text(vm.isPushing ? "Pushing..." : "Push Now")
                    }
                }
                .disabled(vm.isPushing || !vm.enabled)
            }
            .listRowBackground(Color.chart)

            // MARK: Firestore
            Section(
                header: Text("Firestore Upload"),
                footer: Text(
                    "Sends the same data to a Firestore database as small, frequent uploads. Runs alongside the GitHub push. Needs Enable Telemetry on. The password is stored in the iOS Keychain."
                )
            ) {
                Toggle("Upload to Firestore", isOn: $vm.fsEnabled)
                    .onChange(of: vm.fsEnabled) { _, new in vm.saveFirestoreEnabled(new) }
                HStack {
                    Text("Project ID")
                    Spacer()
                    TextField("my-project-id", text: $vm.fsProjectId)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                HStack {
                    Text("Web API Key")
                    Spacer()
                    TextField("AIza...", text: $vm.fsApiKey)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                HStack {
                    Text("Email")
                    Spacer()
                    TextField("name@example.com", text: $vm.fsEmail)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                }
                HStack {
                    Text("Password")
                    Spacer()
                    SecureField(vm.fsPasswordStored ? "Saved" : "Password", text: $vm.fsPassword)
                        .multilineTextAlignment(.trailing)
                }
                Button(action: { vm.saveAndTestFirestore() }) {
                    HStack {
                        if vm.fsTesting {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Image(systemName: "checkmark.circle")
                        }
                        Text(vm.fsTesting ? "Testing..." : "Save and Test Connection")
                    }
                }
                .disabled(vm.fsTesting)
                if let result = vm.fsTestResult {
                    Text(result).font(.caption).foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Color.chart)

            Section(header: Text("Firestore Status")) {
                HStack {
                    Text("Last Successful Upload")
                    Spacer()
                    Text(vm.fsLastUploadString).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Records Sent")
                    Spacer()
                    Text("\(vm.fsTotalRecords)").foregroundStyle(.secondary)
                }
                if let err = vm.fsLastError {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Last Error").foregroundStyle(.red)
                        Text(err).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button(action: { vm.resendFirestore() }) {
                    HStack {
                        Image(systemName: "arrow.clockwise")
                        Text("Send Everything Again")
                    }
                }
                .disabled(!vm.fsEnabled)
            }
            .listRowBackground(Color.chart)

            // MARK: Reset
            Section(footer: Text("Wipes all on-device telemetry files and clears push status. Does NOT touch the remote branch.")) {
                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    HStack {
                        Image(systemName: "trash")
                        Text("Clear Local Telemetry Data")
                    }
                }
            }
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Telemetry")
        .onAppear { vm.reload() }
        .alert("Clear local telemetry data?", isPresented: $showResetConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { vm.resetLocal() }
        } message: {
            Text("Removes all queued data from the device. Remote data is unaffected.")
        }
    }
}

@MainActor
private final class ViewModel: ObservableObject {
    // Inputs
    @Published var tokenInput: String = ""
    @Published var isTokenVisible: Bool = false
    @Published var repo: String = ""
    @Published var branch: String = ""
    @Published var enabled: Bool = false

    // Status / outputs
    @Published var isTokenConfigured: Bool = false
    @Published var isInitializing: Bool = false
    @Published var isPushing: Bool = false
    @Published var lastPushString: String = "—"
    @Published var lastError: String?
    @Published var includeGarmin: Bool = true

    // This phone
    @Published var phoneName: String = ""
    @Published var phoneUploads: Bool = false
    @Published var otherUploader: String?

    // Firestore
    @Published var fsEnabled: Bool = false
    @Published var fsProjectId: String = ""
    @Published var fsApiKey: String = ""
    @Published var fsEmail: String = ""
    @Published var fsPassword: String = ""
    @Published var fsPasswordStored: Bool = false
    @Published var fsTesting: Bool = false
    @Published var fsTestResult: String?
    @Published var fsLastUploadString: String = "—"
    @Published var fsLastError: String?
    @Published var fsTotalRecords: Int = 0

    private let resolver: Resolver = TrioApp.resolver
    private lazy var settingsManager: SettingsManager? = resolver.resolve(SettingsManager.self)
    private lazy var keychain: Keychain? = resolver.resolve(Keychain.self)
    private lazy var telemetry: AlgorithmTelemetryManager? = resolver.resolve(AlgorithmTelemetryManager.self)

    func reload() {
        guard let settings = settingsManager?.settings else { return }
        repo = settings.telemetryRepo
        branch = settings.telemetryBranch
        enabled = settings.telemetryEnabled
        includeGarmin = settings.telemetryIncludeGarmin
        lastError = settings.telemetryLastError
        if let date = settings.telemetryLastSuccessfulPushDate {
            let f = DateFormatter()
            f.dateStyle = .short
            f.timeStyle = .short
            lastPushString = f.string(from: date)
        } else {
            lastPushString = "—"
        }
        isTokenConfigured = hasStoredToken()
        reloadFirestore(includingFields: true)
        phoneName = PhoneIdentity.name ?? ""
        phoneUploads = PhoneIdentity.uploads
        otherUploader = UserDefaults.standard.string(forKey: PhoneIdentity.otherUploaderKey)
    }

    func savePhone() {
        let trimmed = phoneName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        PhoneIdentity.save(name: trimmed, uploads: phoneUploads)
        otherUploader = UserDefaults.standard.string(forKey: PhoneIdentity.otherUploaderKey)
        if phoneUploads {
            // Send what waited while this phone was not the main phone.
            Task { await telemetry?.pushNow() }
        }
    }

    private func reloadFirestore(includingFields: Bool) {
        let defaults = UserDefaults.standard
        let keys = AlgorithmTelemetryFirestoreUploader.Keys.self
        if includingFields {
            fsEnabled = defaults.bool(forKey: keys.enabled)
            fsProjectId = AlgorithmTelemetryFirestoreUploader.projectId
            fsApiKey = AlgorithmTelemetryFirestoreUploader.apiKey
            fsEmail = AlgorithmTelemetryFirestoreUploader.email
        }
        let storedPassword: String? = keychain?.getValue(String.self, forKey: keys.password)
        fsPasswordStored = storedPassword?.isEmpty == false
        fsLastError = defaults.string(forKey: keys.lastError)
        fsTotalRecords = defaults.integer(forKey: keys.totalRecords)
        if let date = defaults.object(forKey: keys.lastUpload) as? Date {
            let f = DateFormatter()
            f.dateStyle = .short
            f.timeStyle = .short
            fsLastUploadString = f.string(from: date)
        } else {
            fsLastUploadString = "—"
        }
    }

    func saveFirestoreEnabled(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: AlgorithmTelemetryFirestoreUploader.Keys.enabled)
        if value {
            Task {
                await telemetry?.pushNow()
            }
        }
    }

    func saveAndTestFirestore() {
        let defaults = UserDefaults.standard
        let keys = AlgorithmTelemetryFirestoreUploader.Keys.self
        fsProjectId = fsProjectId.trimmingCharacters(in: .whitespacesAndNewlines)
        fsApiKey = fsApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        fsEmail = fsEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(fsProjectId, forKey: keys.projectId)
        defaults.set(fsApiKey, forKey: keys.apiKey)
        defaults.set(fsEmail, forKey: keys.email)
        if !fsPassword.isEmpty {
            keychain?.setValue(fsPassword, forKey: keys.password)
            fsPassword = ""
        }
        guard let keychain else {
            fsTestResult = "Keychain not available."
            return
        }
        fsTesting = true
        fsTestResult = nil
        Task {
            let result = await AlgorithmTelemetryFirestoreUploader.shared.testConnection(keychain: keychain)
            fsTestResult = result
            fsTesting = false
            reloadFirestore(includingFields: false)
        }
    }

    func resendFirestore() {
        AlgorithmTelemetryFirestoreUploader.shared.resetProgress()
        fsTestResult = "Sending everything on the phone again. This takes a few minutes."
        Task {
            await telemetry?.pushNow()
            reloadFirestore(includingFields: false)
        }
    }

    func saveToken() {
        guard !tokenInput.isEmpty else { return }
        // KeyValueStorage's `setValue<T: Codable>(_:forKey:)` returns Void, overriding
        // the Keychain protocol's `Result`-returning version via overload resolution.
        keychain?.setValue(tokenInput, forKey: AlgorithmTelemetryKeychainKey.githubPAT)
        tokenInput = ""
        isTokenConfigured = hasStoredToken()
    }

    func saveRepo(_ value: String) {
        guard var s = settingsManager?.settings else { return }
        s.telemetryRepo = value
        settingsManager?.settings = s
    }

    func saveBranch(_ value: String) {
        guard var s = settingsManager?.settings else { return }
        s.telemetryBranch = value
        settingsManager?.settings = s
    }

    func saveEnabled(_ value: Bool) {
        guard var s = settingsManager?.settings else { return }
        s.telemetryEnabled = value
        settingsManager?.settings = s
    }

    func saveIncludeGarmin(_ value: Bool) {
        guard var s = settingsManager?.settings else { return }
        s.telemetryIncludeGarmin = value
        settingsManager?.settings = s
    }

    func initializeBranch() {
        isInitializing = true
        Task {
            do {
                try await telemetry?.initializeBranch()
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
            isInitializing = false
            reload()
        }
    }

    func pushNow() {
        isPushing = true
        Task {
            await telemetry?.pushNow()
            isPushing = false
            reload()
            // The Firestore upload starts a few seconds after the trigger; show its result.
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            reloadFirestore(includingFields: false)
        }
    }

    func resetLocal() {
        telemetry?.resetLocalData()
        reload()
    }

    private func hasStoredToken() -> Bool {
        guard let keychain else { return false }
        let token: String? = keychain.getValue(String.self, forKey: AlgorithmTelemetryKeychainKey.githubPAT)
        return token?.isEmpty == false
    }
}
