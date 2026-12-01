import AppKit
import Foundation

// The "CI of my repos" and "E2E gates" modules: extra columns beside the panel, filled by
// collector/guardian.py into ~/.agent-widget/guardian.json.

/// What collector/guardian.py writes to ~/.agent-widget/guardian.json.
struct GuardianState: Decodable {
    var ci: CIWatch?
    var e2e: E2EWatch?

    static var url: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".agent-widget/guardian.json") }

    static func load() -> GuardianState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GuardianState.self, from: data)
    }

    /// Runs going on now: CI running or queued, e2e launches running (an orange one is still running too).
    func active(ci ciOn: Bool, e2e e2eOn: Bool) -> Int {
        var n = 0
        if ciOn, let ci { n += ci.rows.filter { $0.state == "running" || $0.state == "queued" }.count }
        if e2eOn, let e2e { n += e2e.rows.filter { $0.state == "running" || $0.state == "warning" }.count }
        return n
    }

    /// Reds that need a person: failed PR runs, a red default branch, e2e launches that failed for good.
    func red(ci ciOn: Bool, e2e e2eOn: Bool) -> Int {
        var n = 0
        if ciOn, let ci { n += ci.rows.filter { $0.state == "failed" || $0.lastFailed != nil }.count }
        if e2eOn, let e2e { n += e2e.rows.filter { $0.state == "failed" }.count }
        return n
    }

    /// The reds on master: a red default branch in CI, a failed prod e2e launch.
    func redMasters(ci ciOn: Bool, e2e e2eOn: Bool) -> Int {
        var n = 0
        if ciOn, let ci { n += ci.rows.filter { $0.main && ($0.state == "failed" || $0.lastFailed != nil) }.count }
        if e2eOn, let e2e { n += e2e.rows.filter { $0.prod && $0.state == "failed" }.count }
        return n
    }
}

/// The run open in the preview column.
enum GuardianSelection: Equatable {
    case ci(Int)
    case e2e(String)
}

@MainActor
final class GuardianStore: ObservableObject {
    @Published var state = GuardianState.load()
    @Published var selected: GuardianSelection?
    @Published var refreshing = false
    /// Bumped when the watched repositories change, so the CI column's title redraws.
    @Published var reposChanged = 0

    func select(_ selection: GuardianSelection) {
        selected = selected == selection ? nil : selection
    }
}

struct CIWatch: Decodable {
    var rows: [CIRow]
    var counts: [String: Int]
    var repos: [String]?
    var error: String?
    var at: String?
}

struct CIRow: Decodable, Identifiable {
    var id: Int
    var repo: String
    var state: String  // failed, running, queued, passed
    var main: Bool
    var mainBranch: String?
    var sha: String?
    var workflow: String?
    var attempt: Int?
    var jobs: [CIJob]?
    var title: String
    var branch: String
    var author: String
    var pr: Int?
    var url: String
    var prUrl: String?
    var started: String
    var updated: String
    var reason: String?
    var failedJobs: [String]?
    /// Master only, while a run is going: why the last finished run failed (master is red until this one passes).
    var lastFailed: String?
    var lastUrl: String?
}

struct CIJob: Decodable, Hashable {
    var name: String
    var url: String
    var reason: String
    var excerpt: String
}

struct SuiteDetail: Decodable, Hashable {
    var suite: String
    var url: String
    var tests: [FailedTest]
    var summary: String
}

struct FailedTest: Decodable, Hashable {
    var test: String
    var error: String
}

struct E2EWatch: Decodable {
    var rows: [E2ERow]
    var counts: [String: Int]
    var error: String?
    var at: String?
}

struct E2ERow: Decodable, Identifiable {
    var launch: String
    var state: String  // failed, warning, running, passed, superseded
    var prod: Bool
    var launcher: String
    var title: String
    var started: String
    var updated: String
    var suites: Int
    var done: Int
    var failing: [String]
    var retries: Int
    var running: [String]
    var url: String
    var runUrl: String?
    var suiteDetails: [SuiteDetail]?
    var id: String { launch }
}

/// The repositories whose CI you watch (menu bar → CI repositories), and the ones you added before.
enum Repos {
    private static let watchedKey = "ci.repos", knownKey = "ci.knownRepos"
    static let defaults = ["payhawk/portal"]

    static var watched: [String] {
        get { UserDefaults.standard.stringArray(forKey: watchedKey) ?? defaults }
        set { UserDefaults.standard.set(newValue, forKey: watchedKey) }
    }

    static var known: [String] {
        get { Array(Set((UserDefaults.standard.stringArray(forKey: knownKey) ?? defaults) + watched)).sorted() }
        set { UserDefaults.standard.set(newValue, forKey: knownKey) }
    }

    /// "portal", "payhawk/portal" or a GitHub URL → "payhawk/portal"; nil when it can't be a repository.
    static func normalize(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = t.range(of: "github.com/") { t = String(t[range.upperBound...]) }
        let parts = t.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        let name: [String] = parts.count == 1 ? ["payhawk", parts[0]] : Array(parts.prefix(2))
        guard name.count == 2, name.allSatisfy({ $0.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil }) else { return nil }
        return name.joined(separator: "/").replacingOccurrences(of: ".git", with: "")
    }

    /// The local checkout a Claude session opens in: ~/payhawk/<name>, else ~/<name>; nil when there is none.
    static func checkout(for repo: String) -> String? {
        let name = repo.split(separator: "/").last.map(String.init) ?? repo
        let candidates = [NSHomeDirectory() + "/payhawk/" + name, NSHomeDirectory() + "/" + name]
        return candidates.first { FileManager.default.fileExists(atPath: $0 + "/.git") }
    }
}

/// "12m", "2h 5m", "3d" since an ISO time.
func guardianSince(_ iso: String, now: Date = Date()) -> String {
    let f = ISO8601DateFormatter()
    guard let date = f.date(from: iso) else { return "" }
    let s = max(0, Int(now.timeIntervalSince(date)))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    return "\(s / 86400)d"
}

// MARK: Investigate with AI

/// Opens a new Claude Code session in the desktop app (claude://code/new) with what failed as the
/// prompt, in the repo's local checkout. The prompt is only filled in: you read it and press Enter.
enum Investigate {
    static func ci(_ row: CIRow) {
        var lines = [String]()
        let what = row.main ? "\(row.repo) \(row.mainBranch ?? "master") (after \(row.title))" : "\(row.repo) PR #\(row.pr.map(String.init) ?? "?") \"\(row.title)\" (branch \(row.branch), by \(row.author))"
        lines.append("CI failed on \(what).")
        lines.append("Run: \(row.url)")
        for job in row.jobs ?? [] {
            lines.append("")
            lines.append("Failed job: \(job.name) — \(job.reason)")
            lines.append("Job: \(job.url)")
            if !job.excerpt.isEmpty { lines.append("```\n\(job.excerpt)\n```") }
        }
        lines.append("")
        lines.append("Find the cause (`gh run view \(row.id) -R \(row.repo) --log-failed`). Say whether this change caused it, the default branch was already red, or it is a flake.")
        lines.append(row.main
            ? "If a commit on \(row.mainBranch ?? "master") broke it, name it and propose the smallest fix or revert as a PR."
            : "If this PR caused it, fix it on its branch in a worktree and push. If it is a flake, rerun the failed job instead of changing tests. Otherwise tell me what is needed and who should act.")
        open(prompt: lines.joined(separator: "\n"), folder: Repos.checkout(for: row.repo))
    }

    static func e2e(_ row: E2ERow) {
        var lines = [String]()
        lines.append("The e2e gate \(row.title) \(row.state == "failed" ? "failed" : "has failing suites")\(row.prod ? " (the prod deploy, launched by \(row.launcher))" : row.launcher.isEmpty ? "" : " (launched by \(row.launcher))").")
        lines.append("Run: \(row.runUrl ?? row.url)")
        for detail in row.suiteDetails ?? [] {
            lines.append("")
            lines.append("Suite \(detail.suite): \(detail.url)\(detail.summary.isEmpty ? "" : " — \(detail.summary)")")
            for test in detail.tests.prefix(6) {
                lines.append("- \(test.test)")
                if !test.error.isEmpty { lines.append("  \(test.error)") }
            }
        }
        lines.append("")
        lines.append("Find the cause: the environment or SIT, a feature flag, a flaky test, or a code change (portal, a backend service or e2e-tests). If a test or locator in e2e-tests needs fixing, fix it in a worktree and open a PR. If a product change broke it, name the PR and its author and tell me only.")
        open(prompt: lines.joined(separator: "\n"), folder: Repos.checkout(for: "payhawk/e2e-tests"))
    }

    private static func open(prompt: String, folder: String?) {
        var parts = URLComponents()
        parts.scheme = "claude"
        parts.host = "code"
        parts.path = "/new"
        var items = [URLQueryItem(name: "q", value: String(prompt.prefix(12000)))]
        if let folder { items.append(URLQueryItem(name: "folder", value: folder)) }
        parts.queryItems = items
        // URLComponents leaves "+" and "&"-safe characters alone; encode the query value fully.
        parts.percentEncodedQuery = items.map { item in
            "\(item.name)=\(item.value!.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))!)"
        }.joined(separator: "&")
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}
