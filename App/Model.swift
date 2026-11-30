import Foundation

/// The UI language: Bulgarian or English, chosen in the menu bar menu (default: the Mac's language).
enum Lang: String, CaseIterable {
    case bg, en
    static let key = "language"

    static var current: Lang {
        if let saved = UserDefaults.standard.string(forKey: key).flatMap(Lang.init(rawValue:)) { return saved }
        return Locale.preferredLanguages.first?.hasPrefix("bg") == true ? .bg : .en
    }

    var name: String { self == .bg ? "Български" : "English" }
}

/// The text in the current language.
func L(_ bg: String, _ en: String) -> String {
    Lang.current == .bg ? bg : en
}

/// The parts of the panel you turn on and off in the menu bar menu → Modules. To add one: a case here with
/// its name, a `store.isOn(.x)` check where the panel draws it, and the same name in the collector's `OFF`
/// check if it fetches something.
enum Module: String, CaseIterable {
    case e2e, portal, mobile, prs, jira, limit, calendar, slack, score, ciRuns, e2eGates, support
    static let offKey = "modulesOff"
    /// Off until you turn them on: the columns beside the panel and the support panel under them.
    static let offByDefault: [Module] = [.ciRuns, .e2eGates, .support]

    var name: String {
        switch self {
        case .e2e: L("Статус на e2e тестовете", "e2e tests status")
        case .portal: L("Последен release на портала", "Portal last release")
        case .mobile: L("Последен release на мобилното", "Mobile last release")
        case .prs: L("Моите PR-и в GitHub", "My GitHub PRs")
        case .jira: L("Моите Jira тикети за месеца", "My monthly Jira tickets")
        case .limit: L("Текущ лимит на Claude", "Claude current limits")
        case .calendar: L("Срещите ми в календара", "My calendar meetings")
        case .slack: L("Известия за Slack съобщения", "Slack message alerts")
        case .score: L("Моите точки за месеца", "My monthly score")
        case .ciRuns: L("CI на репотата (колона)", "CI of my repos (column)")
        case .e2eGates: L("E2E гейтове (колона)", "E2E gates (column)")
        case .support: L("Support канал (панел отдолу)", "Support channel (panel below)")
        }
    }
}

/// Mirrors ~/.agent-widget/tasks.json written by collector/collect.py.
struct Snapshot: Decodable {
    var generatedAt: Double
    var brand: Brand?
    var tasks: [TaskItem]
    var slack: [SlackItem]?
    var stats: Stats
    var errors: [String: String]

    /// From config.json: the name in the header and the accent colour (#RRGGBB).
    struct Brand: Decodable {
        var name: String?
        var accent: String?
    }

    struct Stats: Decodable {
        var prs: Counts?
        var jira: JiraCounts?
        var e2e: E2E?
        var prod: Prod?
        var mobile: Mobile?
        var ai: Usage?
        var score: Score?
    }

    /// My engineering KPI for the month (the Normalized Score): score = 10 × √work points, against `target`.
    /// Written by the collector's background `--score` run every 30 minutes.
    struct Score: Decodable {
        var at: Double
        var target: Double
        var score: Double
        var work: Double
        /// The score at the month end if the pace so far keeps up.
        var forecast: Double
        /// Monday to Friday in the month, and how many of them have started.
        var days: Double
        var elapsed: Double
        var merged: Row
        var bonus: Row
        /// Merged work the score leaves out today: `jira` item not done, `cap` lines over 2,000, `nokey` no Jira key.
        var lost: [Lost]
        var open: Row
        /// false: Jira did not answer, so every named item counts.
        var jira: Bool
        var last: Last?
        /// The last background run failed; the numbers are from the run before.
        var error: String?

        struct Row: Decodable {
            var count: Int
            var points: Double
        }

        struct Lost: Decodable {
            var id: String
            var count: Int
            var points: Double
        }

        struct Last: Decodable {
            var month: String
            var score: Double
            var work: Double
        }

        /// The work points the target needs: (target ÷ 10)².
        var goal: Double { (target / 10) * (target / 10) }
    }

    /// Claude plan limits, from the birdwatcher-usage scheduled task (every 15 min on weekdays).
    struct Usage: Decodable {
        var at: Double
        var fiveHour: Window
        var weekly: Window?
        /// Older than 3 hours: the task has stopped writing it (or it's after hours).
        var stale: Bool?

        struct Window: Decodable {
            var percent: Double
            var resetsAt: String

            var resets: Date? {
                let f = ISO8601DateFormatter()
                f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return f.date(from: resetsAt) ?? ISO8601DateFormatter().date(from: resetsAt)
            }
        }
    }

    /// My open tickets, and the ones I closed this week and this month.
    struct JiraCounts: Decodable {
        var open: Int
        var week: Int
        var month: Int
        /// The most recently updated open tickets, up to 15.
        var openList: [Ticket]?

        struct Ticket: Decodable {
            var key: String
            var title: String
            var status: String
        }
    }

    /// My open PRs, and the ones merged this week and this month.
    struct Counts: Decodable {
        var open: Int
        var week: Int
        var month: Int
        /// My open PRs.
        var openList: [PR]?

        struct PR: Decodable {
            var repo: String
            var number: Int
            var title: String
        }
    }

    struct E2E: Decodable {
        var ok: Bool
        var last: String?
        var lastAt: String?
        var url: String?
        var running: Int
        var passed: Int?
        var recent: Int?
    }

    /// The configured repo's newest production release; `running` while the next one is going out.
    struct Prod: Decodable {
        var tag: String
        var at: String
        var url: String?
        var running: Bool
        /// Mine first, then the first others; `total` counts every PR in the release.
        var prs: [PR]?
        var total: Int?

        struct PR: Decodable {
            var number: Int
            var title: String
            var mine: Bool
        }

        var date: Date? { ISO8601DateFormatter().date(from: at) }
    }

    /// The mobile app's newest store release, the candidate waiting after it, and its e2e runs.
    struct Mobile: Decodable {
        var tag: String
        var at: String
        var url: String?
        var running: Bool
        var candidate: String?
        var e2e: E2E?

        var date: Date? { ISO8601DateFormatter().date(from: at) }
    }

    static var fileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".agent-widget/tasks.json")
    }

    static func load(from url: URL = fileURL) -> Snapshot? {
        try? JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
    }
}

/// An unread Slack DM or mention: who, where (nil for a DM), the first line, how many, and its link.
struct SlackItem: Decodable, Identifiable {
    var id: String
    var name: String
    var channel: String?
    var text: String
    var count: Int
    var url: String
}

struct TaskItem: Decodable, Identifiable {
    var id: String
    var key: String?
    var title: String
    var note: String
    var agent: String
    var lastActivity: Double?
    var url: String
    var jira: Link?
    var github: GitHubLink?
    var stage: Int
    var stageState: String

    struct Link: Decodable {
        var state: String
        var label: String
        var url: String
    }

    struct GitHubLink: Decodable {
        var state: String
        var label: String
        var url: String
        var count: Int
    }
}

enum Stage {
    static var names: [String] { [L("Писане на код", "Writing code"), "Pushed", "AI review", "CI build", "On staging", "On prod"] }

    /// What the stage under the cursor means for a task at `stage` in `state`.
    static func describe(index: Int, stage: Int, state: String) -> String {
        if index < stage { return L("готово", "done") }
        if index > stage { return L("предстои", "to come") }
        switch state {
        case "now": return L("върви сега", "running now")
        case "fail": return L("падна", "failed")
        default: return L("следващ, чака", "next, waiting")
        }
    }
}
