import CryptoKit
import Foundation
import UIKit

/// Minimal GitHub API client for the telemetry feature. Talks to the REST v3 API.
///
/// What it does:
/// - `initializeBranchIfMissing` — creates an orphan `telemetry` branch (no shared
///   history with main) on first run, with a single README so the branch exists.
/// - `pushFiles` — commits multiple files atomically via the Git Database API
///   (one commit per push, regardless of how many files changed).
/// - `deleteFiles` — removes paths in a single commit, used by the cleanup pass.
///
/// All requests use a Personal Access Token retrieved from the Keychain at call time.
/// The client itself does NOT cache the token — that's the manager's job.
enum AlgorithmTelemetryGitHubError: Error, LocalizedError {
    case missingToken
    case invalidResponse(status: Int, body: String)
    case decodingFailed(String)
    case networkFailure(Error)
    case branchAlreadyExists

    var errorDescription: String? {
        switch self {
        case .missingToken: return "Telemetry GitHub token missing or invalid."
        case let .invalidResponse(status, body): return "GitHub returned HTTP \(status): \(body)"
        case let .decodingFailed(reason): return "GitHub response decode failed: \(reason)"
        case let .networkFailure(err): return "Network error: \(err.localizedDescription)"
        case .branchAlreadyExists: return "Branch already exists."
        }
    }
}

final class AlgorithmTelemetryGitHubClient {
    private let session: URLSession
    private let baseURL = URL(string: "https://api.github.com")!

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Creates `branch` as an orphan (no parent commits) if it doesn't exist. Idempotent.
    /// Initial commit contains README.md (orientation) and ANALYSIS_METHODS.md (the
    /// runbook for what to do with the data) so the branch is immediately
    /// self-documenting.
    func initializeBranchIfMissing(repo: String, branch: String, token: String) async throws {
        if try await branchExists(repo: repo, branch: branch, token: token) { return }

        // 1) One blob per doc
        let readmeSHA = try await createBlob(
            repo: repo,
            content: AlgorithmTelemetryDocs.readme,
            token: token
        )
        let methodsSHA = try await createBlob(
            repo: repo,
            content: AlgorithmTelemetryDocs.analysisMethods,
            token: token
        )

        // 2) Tree containing both docs
        let treeSHA = try await createTree(
            repo: repo,
            entries: [
                TreeEntry(path: "README.md", mode: "100644", type: "blob", sha: readmeSHA),
                TreeEntry(path: "ANALYSIS_METHODS.md", mode: "100644", type: "blob", sha: methodsSHA)
            ],
            baseTree: nil,
            token: token
        )

        // 3) Root commit with NO parents (orphan)
        let commitSHA = try await createCommit(
            repo: repo,
            message: "Initialize telemetry branch",
            tree: treeSHA,
            parents: [],
            token: token
        )

        // 4) Create the ref pointing at our new commit
        try await createRef(repo: repo, ref: "refs/heads/\(branch)", sha: commitSHA, token: token)
    }

    /// Atomic multi-file commit. Each entry is (repo-relative-path, file-bytes).
    /// Returns the new commit SHA on success.
    @discardableResult
    func pushFiles(
        repo: String,
        branch: String,
        files: [(path: String, contents: Data)],
        message: String,
        token: String
    ) async throws -> String {
        guard !files.isEmpty else { return "" }

        // 1) Get current branch HEAD
        let headSHA = try await getRefSHA(repo: repo, branch: branch, token: token)
        // 2) Get its tree SHA
        let headCommit = try await getCommit(repo: repo, sha: headSHA, token: token)
        let baseTreeSHA = headCommit.treeSHA

        // 3) Send only files that changed, and put their contents straight into the
        //    tree request. One request per push instead of one per file: sending every
        //    file as its own blob on every push is what tripped GitHub's secondary
        //    rate limit (HTTP 403).
        let existing = (try? await blobSHAs(repo: repo, treeSHA: baseTreeSHA, token: token)) ?? [:]
        var entries: [TreeEntry] = []
        for file in files {
            if existing[file.path] == Self.gitBlobSHA(file.contents) {
                continue
            }
            // Push as utf-8 text so JSONL is browsable in the GitHub UI.
            let text = String(data: file.contents, encoding: .utf8) ?? ""
            if file.contents.count > Self.inlineContentLimit {
                // Very large files still go as their own blob.
                let blobSHA = try await createBlob(repo: repo, content: text, token: token)
                entries.append(TreeEntry(path: file.path, mode: "100644", type: "blob", sha: blobSHA))
            } else {
                entries.append(TreeEntry(path: file.path, mode: "100644", type: "blob", sha: nil, content: text))
            }
        }
        // Nothing changed since the last push: no commit needed.
        guard !entries.isEmpty else { return "" }

        // 4) Build a new tree based on the current one
        let newTreeSHA = try await createTree(repo: repo, entries: entries, baseTree: baseTreeSHA, token: token)
        // 5) Commit with HEAD as parent
        let commitSHA = try await createCommit(
            repo: repo,
            message: message,
            tree: newTreeSHA,
            parents: [headSHA],
            token: token
        )
        // 6) Move ref forward
        try await updateRef(repo: repo, branch: branch, sha: commitSHA, token: token)
        return commitSHA
    }

    /// Delete multiple paths in a single commit. Used by Phase-3 cleanup.
    @discardableResult
    func deleteFiles(
        repo: String,
        branch: String,
        paths: [String],
        message: String,
        token: String
    ) async throws -> String {
        guard !paths.isEmpty else { return "" }

        let headSHA = try await getRefSHA(repo: repo, branch: branch, token: token)
        let headCommit = try await getCommit(repo: repo, sha: headSHA, token: token)

        // Setting sha to nil in a tree entry tells GitHub to delete the path.
        let entries = paths.map {
            TreeEntry(path: $0, mode: "100644", type: "blob", sha: nil)
        }
        let newTreeSHA = try await createTree(
            repo: repo,
            entries: entries,
            baseTree: headCommit.treeSHA,
            token: token
        )
        let commitSHA = try await createCommit(
            repo: repo,
            message: message,
            tree: newTreeSHA,
            parents: [headSHA],
            token: token
        )
        try await updateRef(repo: repo, branch: branch, sha: commitSHA, token: token)
        return commitSHA
    }

    /// List all file paths in the branch. Used by cleanup to find old `telemetry/YYYY-MM/DD/`
    /// directories to delete.
    func listAllPaths(repo: String, branch: String, token: String) async throws -> [String] {
        let headSHA = try await getRefSHA(repo: repo, branch: branch, token: token)
        // Recursive tree listing
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/trees/\(headSHA)?recursive=1")
        let data = try await get(url: url, token: token)
        struct TreeListResponse: Decodable {
            struct Entry: Decodable {
                let path: String
                let type: String
            }
            let tree: [Entry]
        }
        let response = try JSONDecoder().decode(TreeListResponse.self, from: data)
        return response.tree.filter { $0.type == "blob" }.map { $0.path }
    }

    // MARK: - Low-level helpers

    private func branchExists(repo: String, branch: String, token: String) async throws -> Bool {
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/ref/heads/\(branch)")
        do {
            _ = try await get(url: url, token: token)
            return true
        } catch AlgorithmTelemetryGitHubError.invalidResponse(let status, _) where status == 404 {
            return false
        }
    }

    private struct TreeEntry: Encodable {
        let path: String
        let mode: String
        let type: String
        let sha: String?
        /// File text sent inline; GitHub creates the blob. Used instead of `sha`.
        var content: String?
    }

    /// Files larger than this are uploaded as their own blob instead of inline.
    private static let inlineContentLimit = 700_000

    /// The SHA-1 git gives a file with these bytes, to tell whether the branch already has it.
    private static func gitBlobSHA(_ data: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(data.count)\u{0}".utf8))
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Path -> blob SHA for every file in a tree.
    private func blobSHAs(repo: String, treeSHA: String, token: String) async throws -> [String: String] {
        struct TreeListResponse: Decodable {
            struct Entry: Decodable {
                let path: String
                let type: String
                let sha: String
            }

            let tree: [Entry]
        }
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent("/repos/\(repo)/git/trees/\(treeSHA)"),
            resolvingAgainstBaseURL: false
        ) else { return [:] }
        components.queryItems = [URLQueryItem(name: "recursive", value: "1")]
        guard let url = components.url else { return [:] }
        let data = try await get(url: url, token: token)
        let response = try decode(TreeListResponse.self, from: data)
        var result: [String: String] = [:]
        for entry in response.tree where entry.type == "blob" {
            result[entry.path] = entry.sha
        }
        return result
    }

    private struct CommitInfo {
        let sha: String
        let treeSHA: String
    }

    private func createBlob(repo: String, content: String, token: String) async throws -> String {
        struct Body: Encodable { let content: String; let encoding = "utf-8" }
        struct Resp: Decodable { let sha: String }
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/blobs")
        let body = try JSONEncoder().encode(Body(content: content))
        let data = try await post(url: url, body: body, token: token)
        return try decode(Resp.self, from: data).sha
    }

    private func createTree(
        repo: String,
        entries: [TreeEntry],
        baseTree: String?,
        token: String
    ) async throws -> String {
        struct Body: Encodable {
            let tree: [TreeEntry]
            let base_tree: String?
        }
        struct Resp: Decodable { let sha: String }
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/trees")
        let body = try JSONEncoder().encode(Body(tree: entries, base_tree: baseTree))
        let data = try await post(url: url, body: body, token: token)
        return try decode(Resp.self, from: data).sha
    }

    private func createCommit(
        repo: String,
        message: String,
        tree: String,
        parents: [String],
        token: String
    ) async throws -> String {
        struct Body: Encodable {
            let message: String
            let tree: String
            let parents: [String]
        }
        struct Resp: Decodable { let sha: String }
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/commits")
        let body = try JSONEncoder().encode(Body(message: message, tree: tree, parents: parents))
        let data = try await post(url: url, body: body, token: token)
        return try decode(Resp.self, from: data).sha
    }

    private func createRef(repo: String, ref: String, sha: String, token: String) async throws {
        struct Body: Encodable { let ref: String; let sha: String }
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/refs")
        let body = try JSONEncoder().encode(Body(ref: ref, sha: sha))
        _ = try await post(url: url, body: body, token: token)
    }

    private func updateRef(repo: String, branch: String, sha: String, token: String) async throws {
        struct Body: Encodable { let sha: String; let force: Bool }
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/refs/heads/\(branch)")
        let body = try JSONEncoder().encode(Body(sha: sha, force: false))
        _ = try await patch(url: url, body: body, token: token)
    }

    private func getRefSHA(repo: String, branch: String, token: String) async throws -> String {
        struct RefResp: Decodable {
            struct Object: Decodable { let sha: String }
            let object: Object
        }
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/ref/heads/\(branch)")
        let data = try await get(url: url, token: token)
        return try decode(RefResp.self, from: data).object.sha
    }

    private func getCommit(repo: String, sha: String, token: String) async throws -> CommitInfo {
        struct CommitResp: Decodable {
            struct Tree: Decodable { let sha: String }
            let sha: String
            let tree: Tree
        }
        let url = baseURL.appendingPathComponent("/repos/\(repo)/git/commits/\(sha)")
        let data = try await get(url: url, token: token)
        let resp = try decode(CommitResp.self, from: data)
        return CommitInfo(sha: resp.sha, treeSHA: resp.tree.sha)
    }

    // MARK: - HTTP

    private func get(url: URL, token: String) async throws -> Data {
        try await request(url: url, method: "GET", body: nil, token: token)
    }

    private func post(url: URL, body: Data, token: String) async throws -> Data {
        try await request(url: url, method: "POST", body: body, token: token)
    }

    private func patch(url: URL, body: Data, token: String) async throws -> Data {
        try await request(url: url, method: "PATCH", body: body, token: token)
    }

    private func request(url: URL, method: String, body: Data?, token: String) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("Trio-Telemetry", forHTTPHeaderField: "User-Agent")
        if body != nil {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        // On a rate limit (403 or 429) wait as GitHub asks and try again, a bounded number of times.
        var attempt = 0
        while true {
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw AlgorithmTelemetryGitHubError.invalidResponse(status: 0, body: "no HTTPURLResponse")
                }
                if !(200 ... 299).contains(http.statusCode) {
                    let text = String(data: data, encoding: .utf8) ?? "<binary>"
                    let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) }
                    let rateLimited = (http.statusCode == 403 || http.statusCode == 429)
                        && (retryAfter != nil || text.lowercased().contains("rate limit"))
                    if rateLimited, attempt < 2 {
                        attempt += 1
                        let wait = min(max(retryAfter ?? 30, 5), 90)
                        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                        continue
                    }
                    throw AlgorithmTelemetryGitHubError.invalidResponse(status: http.statusCode, body: text)
                }
                return data
            } catch let err as AlgorithmTelemetryGitHubError {
                throw err
            } catch {
                throw AlgorithmTelemetryGitHubError.networkFailure(error)
            }
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AlgorithmTelemetryGitHubError.decodingFailed(String(describing: error))
        }
    }
}

// MARK: - Firestore upload

//
// Sends the same telemetry to a Firestore database, alongside the GitHub push. The files on
// the phone stay the source of truth; this only copies what is new since the last upload.
//
// It talks to Firestore with plain web requests instead of the Firebase library, so a wrong
// setting can only produce an error message on the telemetry page, never a crash at launch.
//
// Layout, all under users/{uid}:
//   events/{id}, summary/{id}, meals/{id}, garmin/{id}   one record per line of the daily file
//   loop/{yyyy-MM-dd-HH}                                 one record per hour, samples in a list
//   settings/{yyyy-MM-dd}                                the daily settings snapshot
//   settingsFull/{yyyy-MM-dd}                            every setting in the app, as of that day
//   daily/{yyyy-MM-dd}                                   one small summary per day: every glucose
//                                                        value by hour, carbs, insulin and alert
//                                                        counts, so a year can be read in 365 records
//   photos/{file}                                        a small copy of each photo kept with a meal
//   meta/mealDefinitions, meta/connectionTest, meta/photoIndex
//
// Record ids are built from the line itself (time plus a hash), so sending a line twice
// overwrites the same record instead of making a duplicate.

enum AlgorithmTelemetryFirestoreError: Error, LocalizedError {
    case notConfigured(String)
    case signIn(String)
    case http(status: Int, body: String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case let .notConfigured(what): return "Firestore upload is not set up: \(what)"
        case let .signIn(reason): return "Firestore sign-in failed: \(reason)"
        case let .http(status, body): return "Firestore returned HTTP \(status): \(body)"
        case let .network(reason): return "Network error: \(reason)"
        }
    }
}

final class AlgorithmTelemetryFirestoreUploader {
    static let shared = AlgorithmTelemetryFirestoreUploader()

    enum Keys {
        // UserDefaults (not secret)
        static let enabled = "TelemetryFirestore.enabled"
        static let projectId = "TelemetryFirestore.projectId"
        static let apiKey = "TelemetryFirestore.apiKey"
        static let email = "TelemetryFirestore.email"
        static let lastUpload = "TelemetryFirestore.lastUpload"
        static let lastError = "TelemetryFirestore.lastError"
        static let totalRecords = "TelemetryFirestore.totalRecords"
        static let cursors = "TelemetryFirestore.cursors"
        // Keychain
        static let password = "trio.telemetry.firestore.password"
        static let refreshToken = "trio.telemetry.firestore.refreshToken"
    }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.enabled) }

    /// Filled in ahead of time so only the password has to be typed on the phone. These three
    /// identify the project and the account; they are not secret. Access depends on the
    /// password (kept in the Keychain) and the database rules. Each can be changed on the
    /// telemetry page.
    enum Defaults {
        static let projectId = "zackdiadata"
        static let apiKey = "AIzaSyBdLl0ps-LZp5Rj72uGbA3l7APCmcRhl7g"
        static let email = "trio@zackdiadata.com"
    }

    static var projectId: String { stored(Keys.projectId, fallback: Defaults.projectId) }
    static var apiKey: String { stored(Keys.apiKey, fallback: Defaults.apiKey) }
    static var email: String { stored(Keys.email, fallback: Defaults.email) }

    private static func stored(_ key: String, fallback: String) -> String {
        let value = clean(UserDefaults.standard.string(forKey: key))
        return value.isEmpty ? fallback : value
    }

    /// Most records sent in one run. A first run with weeks of files on the phone is spread
    /// over several short runs instead of one long one.
    private static let recordsPerRun = 400

    private struct SignedIn {
        let idToken: String
        let uid: String
        let expiry: Date
    }

    private let session: URLSession
    private let stateQueue = DispatchQueue(label: "AlgorithmTelemetryFirestoreUploader.state")
    private var current: SignedIn?
    private var running = false
    private var runAgain = false

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: Public

    /// Sends whatever is new. Returns true when more is waiting and another run should follow.
    func upload(files: [(localURL: URL, repoPath: String)], keychain: Keychain) async -> Bool {
        guard Self.isEnabled else { return false }
        let begin: Bool = stateQueue.sync {
            if self.running {
                self.runAgain = true
                return false
            }
            self.running = true
            self.runAgain = false
            return true
        }
        guard begin else { return false }

        var more = false
        var failed = false
        // The medication plan set up in Z-Score is read back on the same occasion. Its own
        // failure never stops the upload.
        await syncHealth(keychain: keychain, force: false)
        await fetchFoodEdits(keychain: keychain)
        // Only the main phone sends the telemetry itself (owner, 2026-12-15); a backup sending
        // too would overwrite the main phone's hour, day, settings and meal-list records.
        if PhoneIdentity.uploads {
            do {
                more = try await run(files: files, keychain: keychain)
                UserDefaults.standard.set(Date(), forKey: Keys.lastUpload)
                UserDefaults.standard.removeObject(forKey: Keys.lastError)
            } catch {
                failed = true
                UserDefaults.standard.set(error.localizedDescription, forKey: Keys.lastError)
                debug(.service, "[Telemetry] Firestore upload failed: \(error.localizedDescription)")
            }
        }
        let again: Bool = stateQueue.sync {
            self.running = false
            return self.runAgain
        }
        if failed { return false }
        return more || again
    }

    /// Reads `users/{uid}/meta/foodEdits`: changes to saved meals made on Z-Score, each checked by
    /// the server (the authenticator code, for anything that changes dosing) before it was put
    /// there. Each is applied once, within this phone's own ranges and limits. At most once every
    /// two minutes.
    func fetchFoodEdits(keychain: Keychain) async {
        let defaults = UserDefaults.standard
        let lastTry = defaults.double(forKey: "MealPreset.editsLastTry")
        guard Date().timeIntervalSince1970 - lastTry > 120 else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: "MealPreset.editsLastTry")
        do {
            let projectId = Self.projectId
            guard !projectId.isEmpty else { return }
            let user = try await signedIn(keychain: keychain, forcePassword: false)
            guard let url = URL(
                string: "https://firestore.googleapis.com/v1/projects/\(projectId)/databases/(default)/documents/users/\(user.uid)/meta/foodEdits"
            ) else { return }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue("Bearer \(user.idToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                defaults.set(status == 404 ? "none yet" : "could not read (\(status))", forKey: "MealPreset.editsStatus")
                return
            }
            guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let fields = document["fields"] as? [String: Any],
                  let holder = fields["json"] as? [String: Any],
                  let json = holder["stringValue"] as? String
            else { return }
            let applied = MealPresetStore.shared.apply(dashboardEdits: json)
            for item in applied {
                FoodLog.changed(item.action, meal: item.meal, strategy: item.strategy, changes: item.changes, source: "dashboard")
            }
            defaults.set("read " + AlgorithmTelemetryCoding.dateFormatter.string(from: Date()), forKey: "MealPreset.editsStatus")
        } catch {
            defaults.set("could not reach the database", forKey: "MealPreset.editsStatus")
        }
    }

    /// Reads `users/{uid}/meta/medPlan`, which Z-Score writes: one text field holding the plan.
    /// At most once every two minutes. What happened is kept as a short line for the settings page.
    func fetchMedPlan(keychain: Keychain) async {
        let defaults = UserDefaults.standard
        let lastTry = defaults.double(forKey: "MedPlan.lastTry")
        guard Date().timeIntervalSince1970 - lastTry > 120 else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: "MedPlan.lastTry")
        do {
            let projectId = Self.projectId
            guard !projectId.isEmpty else { return }
            let user = try await signedIn(keychain: keychain, forcePassword: false)
            guard let url = URL(
                string: "https://firestore.googleapis.com/v1/projects/\(projectId)/databases/(default)/documents/users/\(user.uid)/meta/medPlan"
            ) else { return }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue("Bearer \(user.idToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 {
                defaults.set("No plan yet: set up medications in Z-Score", forKey: MedStore.statusKey)
                return
            }
            guard status == 200 else {
                defaults.set(status == 403 ? "Not allowed to read the plan (database rules)" : "Could not read the plan (\(status))", forKey: MedStore.statusKey)
                return
            }
            guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let fields = document["fields"] as? [String: Any],
                  let holder = fields["json"] as? [String: Any],
                  let json = holder["stringValue"] as? String
            else {
                defaults.set("The plan could not be read", forKey: MedStore.statusKey)
                return
            }
            MedStore.save(json: json)
            defaults.removeObject(forKey: MedStore.statusKey)
        } catch {
            defaults.set("Could not reach the database", forKey: MedStore.statusKey)
        }
    }

    /// The record Z-Score and Trio both edit, `users/{uid}/meta/health`: the Health record, the
    /// medication groups and the doses logged on the dashboard, each a text field of its own.
    /// Changes made on this phone are sent first, then the latest copy is read back. At most once
    /// every two minutes unless `force` is set (a page that shows the data was opened, or
    /// something was just changed). If the record does not exist yet, the older plan is read.
    /// Reads the newest Garmin activities (they arrive about twenty seconds after a workout ends)
    /// and keeps the latest end time.
    private func noteLatestWorkout(projectId: String, uid: String, idToken: String) async {
        guard OverrideReminderConfig.workoutEnabled,
              let url = URL(
                  string: "https://firestore.googleapis.com/v1/projects/\(projectId)/databases/(default)/documents/users/\(uid):runQuery"
              )
        else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let query: [String: Any] = [
            "structuredQuery": [
                "from": [["collectionId": "garmin_activities"]],
                "orderBy": [["field": ["fieldPath": "received"], "direction": "DESCENDING"]],
                "limit": 4
            ]
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: query)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return }
        func number(_ value: Any?) -> Double? {
            guard let value = value as? [String: Any] else { return nil }
            if let text = value["integerValue"] as? String { return Double(text) }
            if let double = value["doubleValue"] as? Double { return double }
            if let number = value["doubleValue"] as? NSNumber { return number.doubleValue }
            return nil
        }
        for row in rows {
            guard let document = row["document"] as? [String: Any],
                  let fields = document["fields"] as? [String: Any],
                  fields["part"] == nil,
                  let summary = ((fields["summary"] as? [String: Any])?["mapValue"] as? [String: Any])?["fields"] as? [String: Any],
                  let start = number(summary["startTimeInSeconds"]),
                  let duration = number(summary["durationInSeconds"])
            else { continue }
            let type = (summary["activityType"] as? [String: Any])?["stringValue"] as? String ?? ""
            WorkoutEndStore.shared.noteWorkout(end: Date(timeIntervalSince1970: start + duration), type: type)
        }
    }

    /// Sends a small copy of each photo kept with a meal to users/{uid}/photos/{file}, and the
    /// list of them (id, time, meal) to meta/photoIndex, so Z-Score can show them on the meal's
    /// page (owner, 2026-12-11). Two a pass, newest first; a photo is sent once. The full-size
    /// photo stays on the phone. Nothing is read back.
    private func sendMealPhotos(projectId: String, uid: String, idToken: String) async {
        let defaults = UserDefaults.standard
        let sentKey = "MealPhotos.sent"
        var sent = Set(defaults.stringArray(forKey: sentKey) ?? [])
        let records = MealPresetStore.shared.photoLog.filter { $0.photo != nil }
        let waiting = records.filter { !sent.contains($0.photo ?? "") }
        guard !waiting.isEmpty else { return }
        var wrote = false
        for record in waiting.suffix(2).reversed() {
            guard let file = record.photo else { continue }
            let url = MealPresetStore.photoFolder.appendingPathComponent(file)
            guard let small = Self.smallJPEG(at: url) else {
                // The file is gone or unreadable: stop trying it.
                sent.insert(file)
                continue
            }
            let id = file.replacingOccurrences(of: ".jpg", with: "")
            let fields: [String: Any] = [
                "data": ["bytesValue": small.base64EncodedString()],
                "meal": ["stringValue": record.meal],
                "at": ["integerValue": String(Int(record.date.timeIntervalSince1970 * 1000))],
                "photoGrams": ["doubleValue": record.photoGrams],
                "enteredGrams": ["doubleValue": record.enteredGrams]
            ]
            do {
                try await commit(
                    projectId: projectId, idToken: idToken,
                    writes: [Self.write(projectId: projectId, uid: uid, collection: "photos", id: id, fields: fields)]
                )
                sent.insert(file)
                wrote = true
                defaults.removeObject(forKey: "MealPhotos.lastError")
            } catch {
                defaults.set(error.localizedDescription, forKey: "MealPhotos.lastError")
                break
            }
        }
        defaults.set(Array(sent), forKey: sentKey)
        guard wrote else { return }
        let list: [[String: Any]] = records.compactMap { record in
            guard let file = record.photo, sent.contains(file),
                  FileManager.default.fileExists(atPath: MealPresetStore.photoFolder.appendingPathComponent(file).path)
            else { return nil }
            return [
                "id": file.replacingOccurrences(of: ".jpg", with: ""),
                "at": Int(record.date.timeIntervalSince1970 * 1000),
                "meal": record.meal
            ]
        }
        guard let json = try? JSONSerialization.data(withJSONObject: list), let text = String(data: json, encoding: .utf8) else { return }
        let stamp = AlgorithmTelemetryCoding.dateFormatter.string(from: Date())
        let write = Self.write(
            projectId: projectId, uid: uid, collection: "meta", id: "photoIndex",
            fields: ["list": ["stringValue": text], "updated": ["stringValue": stamp]]
        )
        try? await commit(projectId: projectId, idToken: idToken, writes: [write])
    }

    /// A photo made small enough to keep in one record: at most 1024 points on its long side,
    /// then smaller and more compressed if that is still over 600 kB.
    private static func smallJPEG(at url: URL) -> Data? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        for (side, quality) in [(CGFloat(1024), CGFloat(0.5)), (CGFloat(768), CGFloat(0.4)), (CGFloat(512), CGFloat(0.35))] {
            let longest = max(image.size.width, image.size.height)
            let scale = longest > side ? side / longest : 1
            let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            if let data = drawn.jpegData(compressionQuality: quality), data.count <= 600_000 { return data }
        }
        return nil
    }

    func syncHealth(keychain: Keychain, force: Bool) async {
        let defaults = UserDefaults.standard
        let lastTry = defaults.double(forKey: HealthShared.lastTryKey)
        guard force || Date().timeIntervalSince1970 - lastTry > 120 else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: HealthShared.lastTryKey)
        do {
            let projectId = Self.projectId
            guard !projectId.isEmpty else { return }
            let user = try await signedIn(keychain: keychain, forcePassword: false)
            let name = "projects/\(projectId)/databases/(default)/documents/users/\(user.uid)/meta/health"

            // The last workout Garmin recorded, for the "override still on?" question. Read only;
            // a failure here changes nothing else.
            await noteLatestWorkout(projectId: projectId, uid: user.uid, idToken: user.idToken)

            // 1. Send what was changed here. Only the changed parts are written.
            let pending = HealthShared.pendingParts()
            if !pending.isEmpty {
                let stamp = AlgorithmTelemetryCoding.dateFormatter.string(from: Date())
                var fields: [String: Any] = [:]
                var paths: [String] = []
                for (part, text) in pending {
                    fields[part] = ["stringValue": text]
                    fields[part + "Updated"] = ["stringValue": stamp]
                    paths.append(part)
                    paths.append(part + "Updated")
                }
                let document: [String: Any] = ["name": name, "fields": fields]
                let write: [String: Any] = ["update": document, "updateMask": ["fieldPaths": paths]]
                try await commit(projectId: projectId, idToken: user.idToken, writes: [write])
                HealthShared.noteSent(pending)
            }

            // Names given to meals on this phone ("What I ate"), for Z-Score.
            if let ate = AteNames.shared.pending {
                let stamp = AlgorithmTelemetryCoding.dateFormatter.string(from: Date())
                let document: [String: Any] = [
                    "name": name,
                    "fields": ["ateTrio": ["stringValue": ate], "ateTrioUpdated": ["stringValue": stamp]]
                ]
                let write: [String: Any] = ["update": document, "updateMask": ["fieldPaths": ["ateTrio", "ateTrioUpdated"]]]
                try await commit(projectId: projectId, idToken: user.idToken, writes: [write])
                AteNames.shared.noteSent(ate)
            }

            // Main phone only: the saved-meal list and the photo list are whole-list records,
            // so a backup sending its own copies would replace the main phone's.
            if PhoneIdentity.uploads {
                // The saved meals, if they differ from what was last sent.
                FoodLog.sendListIfChanged()

                // Photos kept with meals, for Z-Score. A failure here changes nothing else.
                await sendMealPhotos(projectId: projectId, uid: user.uid, idToken: user.idToken)
            }

            // 2. Read the latest copy.
            guard let url = URL(string: "https://firestore.googleapis.com/v1/" + name) else { return }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue("Bearer \(user.idToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 {
                // Nothing shared yet: fall back to the plan the dashboard used to hand over.
                defaults.set(0, forKey: "MedPlan.lastTry")
                await fetchMedPlan(keychain: keychain)
                return
            }
            guard status == 200 else {
                defaults.set(
                    status == 403 ? "Not allowed to read the shared record (database rules)" : "Could not read the shared record (\(status))",
                    forKey: MedStore.statusKey
                )
                return
            }
            guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let fields = document["fields"] as? [String: Any]
            else {
                defaults.set("The shared record could not be read", forKey: MedStore.statusKey)
                return
            }
            func field(_ key: String) -> String? {
                (fields[key] as? [String: Any])?["stringValue"] as? String
            }
            HealthShared.apply(record: field("record"), book: field("book"), logged: field("logged"))
            // Names given to meals on Z-Score.
            if let dash = field("ateDash") { AteNames.shared.apply(theirs: dash) }
            // Strategy proposals from the meal judge.
            if let judged = field("judge") { JudgeStore.shared.apply(judged) }
            // Rescue foods named on Z-Score that this phone does not have: added once each, off the watch.
            if let named = field("rescueNames") {
                await MainActor.run {
                    guard var settings = TrioApp.resolver.resolve(SettingsManager.self),
                          let list = RescuePreset.importing(named, into: settings.settings.rescuePresets)
                    else { return }
                    settings.settings.rescuePresets = list
                }
            }
            // Meals named on Z-Score that this phone does not have: added once each, unstarred.
            if let named = field("mealNames") {
                for meal in MealPresetStore.shared.importNamed(named) {
                    FoodLog.changed("added", meal: meal, source: "dashboard")
                }
            }
            defaults.removeObject(forKey: MedStore.statusKey)
        } catch {
            defaults.set(
                HealthShared.pendingParts().isEmpty ? "Could not reach the database" : "Changes are waiting to be sent: could not reach the database",
                forKey: MedStore.statusKey
            )
        }
    }

    /// Signs in fresh with the stored email and password and writes one test record, which
    /// checks the project id, the key, the account and the database rules in one go.
    func testConnection(keychain: Keychain) async -> String {
        stateQueue.sync { self.current = nil }
        keychain.setValue("", forKey: Keys.refreshToken)
        do {
            let projectId = Self.projectId
            guard !projectId.isEmpty else {
                throw AlgorithmTelemetryFirestoreError.notConfigured("no project id")
            }
            let user = try await signedIn(keychain: keychain, forcePassword: true)
            let now = AlgorithmTelemetryCoding.dateFormatter.string(from: Date())
            let write = Self.write(
                projectId: projectId,
                uid: user.uid,
                collection: "meta",
                id: "connectionTest",
                fields: ["ts": ["timestampValue": now], "note": ["stringValue": "Written by the Trio connection test"]]
            )
            try await commit(projectId: projectId, idToken: user.idToken, writes: [write])
            UserDefaults.standard.removeObject(forKey: Keys.lastError)
            return "Connected. Signed in and wrote a test record."
        } catch {
            UserDefaults.standard.set(error.localizedDescription, forKey: Keys.lastError)
            return error.localizedDescription
        }
    }

    /// Forgets what has been sent, so the next run sends every file on the phone again.
    /// Records keep their ids, so nothing is duplicated.
    func resetProgress() {
        UserDefaults.standard.removeObject(forKey: Keys.cursors)
        UserDefaults.standard.removeObject(forKey: Keys.totalRecords)
    }

    // MARK: One run

    private func run(files: [(localURL: URL, repoPath: String)], keychain: Keychain) async throws -> Bool {
        let defaults = UserDefaults.standard
        let projectId = Self.projectId
        guard !projectId.isEmpty else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("no project id")
        }
        guard !files.isEmpty else { return false }

        var cursors = (defaults.dictionary(forKey: Keys.cursors) as? [String: String]) ?? [:]
        // Drop progress notes for files that are no longer on the phone.
        let present = Set(files.map { $0.repoPath })
        let presentDays = Set(files.compactMap { Self.day(ofPath: $0.repoPath) })
        cursors = cursors.filter { entry in
            if entry.key.hasPrefix("daily/") { return presentDays.contains(String(entry.key.dropFirst(6))) }
            return present.contains(entry.key)
        }

        var user: SignedIn?
        var budget = Self.recordsPerRun
        var sent = 0
        var more = false

        // Newest day first, so today's data never waits behind a backlog.
        let ordered = files.sorted { $0.repoPath > $1.repoPath }
        for file in ordered {
            // The per-meal history files repeat the rows of the daily meals file.
            if file.repoPath.hasPrefix("telemetry/meals/history/") { continue }

            let attributes = try? FileManager.default.attributesOfItem(atPath: file.localURL.path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            guard size > 0 else { continue }

            let parts = file.repoPath.split(separator: "/").map { String($0) }
            let name = parts.last ?? ""
            let day: String? = parts.count == 4 ? "\(parts[1])-\(parts[2])" : nil
            let wholeFile = name.hasSuffix(".json")
            let stamp = wholeFile ? "\(size):\(Int(modified))" : "\(size)"
            if cursors[file.repoPath] == stamp { continue }

            if budget <= 0 {
                more = true
                break
            }
            guard let data = try? Data(contentsOf: file.localURL), !data.isEmpty else { continue }
            if user == nil {
                user = try await signedIn(keychain: keychain, forcePassword: false)
            }
            guard let account = user else { continue }

            var writes: [(body: [String: Any], weight: Int)] = []
            var newStamp = stamp

            if wholeFile {
                guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                var fields = Self.fields(from: object)
                let collection: String
                let id: String
                if name == "settings.json", let day {
                    collection = "settings"
                    id = day
                    fields["day"] = ["stringValue": day]
                } else if name == "settings-full.json", let day {
                    collection = "settingsFull"
                    id = day
                    fields["day"] = ["stringValue": day]
                } else if file.repoPath == "telemetry/meals/definitions.json" {
                    collection = "meta"
                    id = "mealDefinitions"
                } else {
                    continue
                }
                writes.append((
                    Self.write(projectId: projectId, uid: account.uid, collection: collection, id: id, fields: fields),
                    data.count
                ))
            } else if name == "loop.jsonl", let day {
                let done = Int(cursors[file.repoPath] ?? "") ?? 0
                // A file shorter than what was already sent has been cleared and started again.
                let start = done > data.count ? 0 : done
                let fresh = Self.completeLines(in: data, from: start, limit: Int.max)
                guard !fresh.lines.isEmpty else { continue }
                let touched = Set(fresh.lines.compactMap { Self.localHour(ofLine: $0) })
                // An hour record holds every sample of that hour, so it is rebuilt from the whole file.
                var byHour: [Int: [[String: Any]]] = [:]
                var weights: [Int: Int] = [:]
                for line in Self.completeLines(in: data, from: 0, limit: Int.max).lines {
                    guard let hour = Self.localHour(ofLine: line), touched.contains(hour),
                          let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
                    else { continue }
                    byHour[hour, default: []].append(object)
                    weights[hour, default: 0] += line.count
                }
                for hour in byHour.keys.sorted() {
                    let samples = byHour[hour] ?? []
                    var fields: [String: Any] = [
                        "day": ["stringValue": day],
                        "hour": ["doubleValue": Double(hour)],
                        "count": ["doubleValue": Double(samples.count)],
                        "samples": ["arrayValue": ["values": samples.map { ["mapValue": ["fields": Self.fields(from: $0)]] }]]
                    ]
                    if let first = Self.timestampValue(samples.first?["timestamp"] as? String) {
                        fields["start"] = first
                    }
                    if let last = Self.timestampValue(samples.last?["timestamp"] as? String) {
                        fields["end"] = last
                    }
                    let id = "\(day)-\(String(format: "%02d", hour))"
                    writes.append((
                        Self.write(projectId: projectId, uid: account.uid, collection: "loop", id: id, fields: fields),
                        weights[hour] ?? 0
                    ))
                }
                newStamp = "\(fresh.end)"
            } else if name.hasSuffix(".jsonl"), let day {
                let collection = String(name.dropLast(6))
                let done = Int(cursors[file.repoPath] ?? "") ?? 0
                let start = done > data.count ? 0 : done
                let fresh = Self.completeLines(in: data, from: start, limit: budget)
                guard fresh.end > start else { continue }
                for line in fresh.lines {
                    guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                    var fields = Self.fields(from: object)
                    fields["day"] = ["stringValue": day]
                    let time = (object["timestamp"] as? String) ?? (object["closedAt"] as? String)
                        ?? (object["startedAt"] as? String)
                    if let stamp = Self.timestampValue(time) {
                        fields["ts"] = stamp
                    }
                    let id = Self.recordId(time: time ?? day, line: line)
                    writes.append((
                        Self.write(projectId: projectId, uid: account.uid, collection: collection, id: id, fields: fields),
                        line.count
                    ))
                }
                newStamp = "\(fresh.end)"
                if fresh.end < data.count, fresh.lines.count >= budget {
                    more = true
                }
            } else {
                continue
            }

            // Send in small batches: at most 100 records or roughly 250 KB of source text each.
            var batch: [[String: Any]] = []
            var weight = 0
            for item in writes {
                if !batch.isEmpty, batch.count >= 100 || weight + item.weight > 250_000 {
                    try await commit(projectId: projectId, idToken: account.idToken, writes: batch)
                    batch = []
                    weight = 0
                }
                batch.append(item.body)
                weight += item.weight
            }
            if !batch.isEmpty {
                try await commit(projectId: projectId, idToken: account.idToken, writes: batch)
            }

            cursors[file.repoPath] = newStamp
            defaults.set(cursors, forKey: Keys.cursors)
            sent += writes.count
            budget -= writes.count
        }

        // Daily summaries: rebuilt for any day whose loop or events file has grown. Newest first,
        // a limited number per run so a backlog cannot hold up fresh data.
        var summariesLeft = 40
        for day in presentDays.sorted(by: >) {
            let loopFile = files.first { $0.repoPath.hasSuffix("/loop.jsonl") && Self.day(ofPath: $0.repoPath) == day }
            let eventsFile = files.first { $0.repoPath.hasSuffix("/events.jsonl") && Self.day(ofPath: $0.repoPath) == day }
            guard let loopFile else { continue }
            let stamp = "\(Self.fileSize(loopFile.localURL)):\(eventsFile.map { Self.fileSize($0.localURL) } ?? 0)"
            if cursors["daily/\(day)"] == stamp { continue }
            if summariesLeft <= 0 {
                more = true
                break
            }
            guard let loopData = try? Data(contentsOf: loopFile.localURL) else { continue }
            let eventsData = eventsFile.flatMap { try? Data(contentsOf: $0.localURL) }
            if user == nil {
                user = try await signedIn(keychain: keychain, forcePassword: false)
            }
            guard let account = user else { break }
            let summary = Self.dailySummary(day: day, loop: loopData, events: eventsData)
            let write = Self.write(
                projectId: projectId, uid: account.uid, collection: "daily", id: day, fields: Self.fields(from: summary)
            )
            try await commit(projectId: projectId, idToken: account.idToken, writes: [write])
            cursors["daily/\(day)"] = stamp
            sent += 1
            summariesLeft -= 1
        }

        defaults.set(cursors, forKey: Keys.cursors)
        if sent > 0 {
            defaults.set(defaults.integer(forKey: Keys.totalRecords) + sent, forKey: Keys.totalRecords)
            if let account = user {
                await checkOtherUploader(projectId: projectId, account: account)
            }
        }
        return more
    }

    /// Reads and then rewrites `meta/uploader` (which phone last sent, and when), at most every four
    /// minutes. When a different phone sent within the last 20 minutes, two phones are uploading:
    /// a warning is kept for the Telemetry page. A failure here changes nothing else.
    private func checkOtherUploader(projectId: String, account: SignedIn) async {
        guard let myId = PhoneIdentity.id else { return }
        let defaults = UserDefaults.standard
        let now = Date()
        guard now.timeIntervalSince1970 - defaults.double(forKey: PhoneIdentity.lastUploaderCheckKey) > 240 else { return }
        defaults.set(now.timeIntervalSince1970, forKey: PhoneIdentity.lastUploaderCheckKey)

        let path = "projects/\(projectId)/databases/(default)/documents/users/\(account.uid)/meta/uploader"
        if let url = URL(string: "https://firestore.googleapis.com/v1/" + path) {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue("Bearer \(account.idToken)", forHTTPHeaderField: "Authorization")
            if let (data, response) = try? await session.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let fields = document["fields"] as? [String: Any]
            {
                func text(_ key: String) -> String? { (fields[key] as? [String: Any])?["stringValue"] as? String }
                let theirId = text("phoneId") ?? ""
                let theirName = text("phoneName") ?? "another phone"
                let at = Double((fields["at"] as? [String: Any])?["integerValue"] as? String ?? "") ?? 0
                let minutesAgo = (now.timeIntervalSince1970 * 1000 - at) / 60000
                if !theirId.isEmpty, theirId != myId, minutesAgo >= 0, minutesAgo < 20 {
                    defaults.set(
                        "\(theirName) also sent data \(Int(minutesAgo)) min ago. Turn Main phone off on the phone that is not wearing your pod.",
                        forKey: PhoneIdentity.otherUploaderKey
                    )
                } else if theirId == myId || minutesAgo >= 60 {
                    defaults.removeObject(forKey: PhoneIdentity.otherUploaderKey)
                }
            }
        }
        let write = Self.write(
            projectId: projectId, uid: account.uid, collection: "meta", id: "uploader",
            fields: ["at": ["integerValue": String(Int(now.timeIntervalSince1970 * 1000))]]
        )
        try? await commit(projectId: projectId, idToken: account.idToken, writes: [write])
    }

    // MARK: Sign-in

    private func signedIn(keychain: Keychain, forcePassword: Bool) async throws -> SignedIn {
        if !forcePassword {
            let cached: SignedIn? = stateQueue.sync { self.current }
            if let cached, cached.expiry > Date().addingTimeInterval(120) {
                return cached
            }
        }
        let apiKey = Self.apiKey
        let email = Self.email
        guard !apiKey.isEmpty else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("no API key")
        }

        if !forcePassword {
            let storedRefresh: String? = keychain.getValue(String.self, forKey: Keys.refreshToken)
            if let refresh = storedRefresh, !refresh.isEmpty,
               let renewed = try? await renew(apiKey: apiKey, refreshToken: refresh, keychain: keychain)
            {
                return renewed
            }
        }

        let storedPassword: String? = keychain.getValue(String.self, forKey: Keys.password)
        guard !email.isEmpty, let password = storedPassword, !password.isEmpty else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("no email or password")
        }
        guard var components = URLComponents(
            string: "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword"
        ) else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("bad sign-in address")
        }
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = components.url else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("bad API key")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["email": email, "password": password, "returnSecureToken": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        do {
            data = try await send(request)
        } catch let AlgorithmTelemetryFirestoreError.http(_, body) {
            throw AlgorithmTelemetryFirestoreError.signIn(body)
        }
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let idToken = reply["idToken"] as? String,
              let uid = reply["localId"] as? String
        else {
            throw AlgorithmTelemetryFirestoreError.signIn("unexpected reply")
        }
        let lifetime = Double((reply["expiresIn"] as? String) ?? "") ?? 3600
        if let refresh = reply["refreshToken"] as? String {
            keychain.setValue(refresh, forKey: Keys.refreshToken)
        }
        let user = SignedIn(idToken: idToken, uid: uid, expiry: Date().addingTimeInterval(lifetime))
        stateQueue.sync { self.current = user }
        return user
    }

    private func renew(apiKey: String, refreshToken: String, keychain: Keychain) async throws -> SignedIn {
        guard var components = URLComponents(string: "https://securetoken.googleapis.com/v1/token") else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("bad token address")
        }
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = components.url else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("bad API key")
        }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken)
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)

        let data = try await send(request)
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let idToken = reply["id_token"] as? String,
              let uid = reply["user_id"] as? String
        else {
            throw AlgorithmTelemetryFirestoreError.signIn("unexpected reply")
        }
        let lifetime = Double((reply["expires_in"] as? String) ?? "") ?? 3600
        if let refresh = reply["refresh_token"] as? String {
            keychain.setValue(refresh, forKey: Keys.refreshToken)
        }
        let user = SignedIn(idToken: idToken, uid: uid, expiry: Date().addingTimeInterval(lifetime))
        stateQueue.sync { self.current = user }
        return user
    }

    // MARK: Requests

    private func commit(projectId: String, idToken: String, writes: [[String: Any]]) async throws {
        guard !writes.isEmpty else { return }
        guard let url = URL(
            string: "https://firestore.googleapis.com/v1/projects/\(projectId)/databases/(default)/documents:commit"
        ) else {
            throw AlgorithmTelemetryFirestoreError.notConfigured("bad project id")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        let payload: [String: Any] = ["writes": writes]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        do {
            _ = try await send(request)
        } catch let AlgorithmTelemetryFirestoreError.http(status, body) {
            if status == 401 {
                // The sign-in went stale: forget it so the next run signs in again.
                stateQueue.sync { self.current = nil }
            }
            throw AlgorithmTelemetryFirestoreError.http(status: status, body: body)
        }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        var req = request
        req.timeoutInterval = 25
        if let bundle = Bundle.main.bundleIdentifier {
            // Lets a key that is limited to this app still be used for plain web requests.
            req.setValue(bundle, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw AlgorithmTelemetryFirestoreError.network("no reply")
            }
            guard (200 ... 299).contains(http.statusCode) else {
                throw AlgorithmTelemetryFirestoreError.http(status: http.statusCode, body: Self.errorText(data))
            }
            return data
        } catch let err as AlgorithmTelemetryFirestoreError {
            throw err
        } catch {
            throw AlgorithmTelemetryFirestoreError.network(error.localizedDescription)
        }
    }

    // MARK: Helpers

    private static func clean(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func errorText(_ data: Data) -> String {
        if let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let error = reply["error"] as? [String: Any],
           let message = error["message"] as? String
        {
            return message
        }
        let text = String(data: data, encoding: .utf8) ?? "<binary>"
        return String(text.prefix(300))
    }

    private static func write(
        projectId: String,
        uid: String,
        collection: String,
        id: String,
        fields: [String: Any]
    ) -> [String: Any] {
        let name = "projects/\(projectId)/databases/(default)/documents/users/\(uid)/\(collection)/\(id)"
        // Every record says which phone wrote it (phoneName, phoneId).
        var tagged = fields
        for (key, value) in PhoneIdentity.firestoreFields where tagged[key] == nil {
            tagged[key] = value
        }
        let document: [String: Any] = ["name": name, "fields": tagged]
        return ["update": document]
    }

    /// Record id: the time with punctuation removed, plus part of a hash of the line.
    private static func recordId(time: String, line: Data) -> String {
        let stamp = String(time.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        let hash = Insecure.SHA1.hash(data: line).map { String(format: "%02x", $0) }.joined()
        return "\(stamp)-\(hash.prefix(10))"
    }

    /// "2026-11-30" for "telemetry/2026-11/30/loop.jsonl"; nil for files that are not in a day folder.
    private static func day(ofPath path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count == 4, parts[1].count == 7, parts[2].count == 2 else { return nil }
        return "\(parts[1])-\(parts[2])"
    }

    private static func fileSize(_ url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// One day in a few kilobytes: every glucose value counted by hour of the day (so time in
    /// range for any limits, and percentiles by hour, can be worked out exactly), plus carbs,
    /// insulin and alert totals from the day's events.
    private static func dailySummary(day: String, loop: Data, events: Data?) -> [String: Any] {
        var byHour: [String: [String: Int]] = [:]
        var sampleTimes: [Double] = []
        var sampleCarbs: [Double] = []
        var readings = 0
        for line in completeLines(in: loop, from: 0, limit: Int.max).lines {
            guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let text = object["timestamp"] as? String,
                  let date = AlgorithmTelemetryCoding.dateFormatter.date(from: text)
            else { continue }
            sampleTimes.append(date.timeIntervalSince1970)
            sampleCarbs.append((object["cob"] as? NSNumber)?.doubleValue ?? 0)
            guard let glucose = (object["bg"] as? NSNumber)?.doubleValue, glucose > 0 else { continue }
            let hour = String(format: "%02d", Calendar.current.component(.hour, from: date))
            let value = String(Int(glucose.rounded()))
            var counts = byHour[hour] ?? [:]
            counts[value] = (counts[value] ?? 0) + 1
            byHour[hour] = counts
            readings += 1
        }

        var mealCarbs = 0.0, rescueCarbs = 0.0
        var manual = 0.0, autoCarbs = 0.0, autoNoCarbs = 0.0, tempBasalDelivered = 0.0
        var lowAlerts: [String: Int] = ["1": 0, "2": 0, "3": 0]
        var highAlerts = 0
        if let events {
            for line in completeLines(in: events, from: 0, limit: Int.max).lines {
                guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                      let kind = object["kind"] as? String
                else { continue }
                let payload = (object["payload"] as? [String: Any]) ?? [:]
                let units = (payload["units"] as? NSNumber)?.doubleValue ?? 0
                switch kind {
                case "carbEntry":
                    let isFatProtein = (payload["isFPU"] as? NSNumber)?.boolValue ?? false
                    let isRescue = (payload["enteredBy"] as? String) == "Trio-RescueCarbs"
                    if !isFatProtein, !isRescue {
                        mealCarbs += (payload["carbs"] as? NSNumber)?.doubleValue ?? 0
                    }
                case "rescueCarbsLogged":
                    rescueCarbs += (payload["carbs"] as? NSNumber)?.doubleValue ?? 0
                case "userBolus", "externalBolus":
                    manual += units
                case "smbDelivered":
                    // Split by whether carbs were on board at the nearest loop sample.
                    var carbsOnBoard = 0.0
                    if let text = object["timestamp"] as? String,
                       let date = AlgorithmTelemetryCoding.dateFormatter.date(from: text)
                    {
                        let time = date.timeIntervalSince1970
                        var best = Double.greatestFiniteMagnitude
                        for (index, sampleTime) in sampleTimes.enumerated() where abs(sampleTime - time) < best {
                            best = abs(sampleTime - time)
                            carbsOnBoard = sampleCarbs[index]
                        }
                    }
                    if carbsOnBoard > 0 { autoCarbs += units } else { autoNoCarbs += units }
                case "pumpTempBasal":
                    if (payload["finished"] as? NSNumber)?.boolValue ?? false {
                        tempBasalDelivered += (payload["deliveredUnits"] as? NSNumber)?.doubleValue ?? 0
                    }
                case "glucoseAlertSent":
                    let type = payload["type"] as? String
                    if type == "low" {
                        let level = String((payload["level"] as? NSNumber)?.intValue ?? 1)
                        lowAlerts[level] = (lowAlerts[level] ?? 0) + 1
                    } else if type == "high" {
                        highAlerts += 1
                    }
                default:
                    break
                }
            }
        }

        let carbs: [String: Any] = ["meal": mealCarbs, "rescue": rescueCarbs]
        let insulin: [String: Any] = [
            "manual": manual, "autoCarbs": autoCarbs, "autoNoCarbs": autoNoCarbs, "tempBasalDelivered": tempBasalDelivered
        ]
        let alerts: [String: Any] = ["low": lowAlerts, "high": highAlerts]
        return [
            "day": day,
            "schema": 1,
            "readings": readings,
            "bg": byHour,
            "carbs": carbs,
            "insulin": insulin,
            "alerts": alerts,
            "timeZone": TimeZone.current.identifier,
            "updated": AlgorithmTelemetryCoding.dateFormatter.string(from: Date())
        ]
    }

    /// Complete lines (ending in a line break) starting at `offset`, at most `limit` of them.
    /// `end` is the offset just after the last line returned.
    private static func completeLines(in data: Data, from offset: Int, limit: Int) -> (lines: [Data], end: Int) {
        var lines: [Data] = []
        var start = data.startIndex + max(0, offset)
        var end = max(0, offset)
        while start < data.endIndex, lines.count < limit, let breakIndex = data[start...].firstIndex(of: 0x0A) {
            let line = data[start ..< breakIndex]
            if !line.isEmpty {
                lines.append(Data(line))
            }
            start = breakIndex + 1
            end = start - data.startIndex
        }
        return (lines, end)
    }

    /// A time as Firestore's timestamp type, only when the text really is a valid time:
    /// one bad value would make Firestore reject the whole batch.
    private static func timestampValue(_ text: String?) -> [String: Any]? {
        guard let text, let date = AlgorithmTelemetryCoding.dateFormatter.date(from: text) else { return nil }
        return ["timestampValue": AlgorithmTelemetryCoding.dateFormatter.string(from: date)]
    }

    private static func localHour(ofLine line: Data) -> Int? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let text = object["timestamp"] as? String,
              let date = AlgorithmTelemetryCoding.dateFormatter.date(from: text)
        else { return nil }
        return Calendar.current.component(.hour, from: date)
    }

    private static func fields(from object: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in object where !key.isEmpty {
            result[key] = firestoreValue(value, insideList: false)
        }
        return result
    }

    /// JSON value to Firestore's typed form. Every number is stored as a double. Firestore
    /// does not allow a list directly inside a list, so an inner list is stored as its JSON text.
    private static func firestoreValue(_ value: Any, insideList: Bool) -> [String: Any] {
        if value is NSNull {
            return ["nullValue": NSNull()]
        }
        if let text = value as? String {
            return ["stringValue": text]
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return ["booleanValue": number.boolValue]
            }
            let double = number.doubleValue
            return double.isFinite ? ["doubleValue": double] : ["nullValue": NSNull()]
        }
        if let list = value as? [Any] {
            if insideList {
                let json = (try? JSONSerialization.data(withJSONObject: list)) ?? Data()
                return ["stringValue": String(data: json, encoding: .utf8) ?? ""]
            }
            return ["arrayValue": ["values": list.map { firestoreValue($0, insideList: true) }]]
        }
        if let map = value as? [String: Any] {
            return ["mapValue": ["fields": fields(from: map)]]
        }
        return ["stringValue": "\(value)"]
    }
}
