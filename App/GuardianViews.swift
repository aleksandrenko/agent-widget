import AppKit
import SwiftUI

// The "CI of my repos" and "E2E gates" columns beside the panel, and the preview column that opens
// when you pick a run: what failed, with Open CI and Investigate with AI below.

enum GLook {
    static let width: CGFloat = 400
    static let previewWidth: CGFloat = 460
    /// The columns are at least this tall, even beside a short panel.
    static let minHeight: CGFloat = 560

    static var ink: Color { Palette.ink }
    static var muted: Color { Palette.muted }
    static var red: Color { Palette.onGlass(0xF87171, 0xDC2626) }
    static var orange: Color { Palette.onGlass(0xFB923C, 0xEA580C) }
    static var blue: Color { Palette.onGlass(0x60A5FA, 0x2563EB) }
    static var green: Color { Palette.onGlass(0x4ADE80, 0x16A34A) }
    static var grey: Color { Palette.onGlass(0x6B7486, 0x94A3B8) }
    static var card: Color { Palette.ink.opacity(0.05) }

    static func color(_ state: String) -> Color {
        switch state {
        case "failed": red
        case "warning": orange
        case "running": blue
        case "passed": green
        default: grey
        }
    }

    static func label(_ state: String) -> String {
        switch state {
        case "failed": L("червено", "red")
        case "warning": L("пада, повтаря се", "failing, retrying")
        case "running": L("върви", "running")
        case "queued": L("чака", "queued")
        case "passed": L("минало", "passed")
        case "superseded": L("заменено от по-нов прод", "replaced by a newer prod run")
        default: state
        }
    }
}

/// The CI and e2e columns (whichever modules are on), plus the preview when a run is picked.
struct GuardianColumns: View {
    @ObservedObject var store: Store
    @ObservedObject var guardian: GuardianStore
    let height: CGFloat
    let turnOff: (Module) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if store.isOn(.ciRuns) {
                card {
                    column(title: "CI", subtitle: Repos.watched.count == 1 ? Repos.watched[0] : L("\(Repos.watched.count) репота", "\(Repos.watched.count) repos"),
                           help: Repos.watched.joined(separator: "\n"),
                           counts: [("running", L("вървят", "running")), ("queued", L("чакат", "queued")), ("failed", L("червени", "red"))],
                           values: guardian.state?.ci?.counts ?? [:], error: guardian.state?.ci?.error, module: .ciRuns) {
                        ciRows
                    }
                }
                .frame(width: GLook.width)
            }
            if store.isOn(.e2eGates) {
                card {
                    column(title: L("E2E гейтове", "E2E gates"), subtitle: nil, help: "payhawk/solution e2e_dispatch",
                           counts: [("running", L("вървят", "running")), ("warning", L("падат", "warning")), ("failed", L("червени", "red"))],
                           values: guardian.state?.e2e?.counts ?? [:], error: guardian.state?.e2e?.error, module: .e2eGates) {
                        e2eRows
                    }
                }
                .frame(width: GLook.width)
            }
            if guardian.selected != nil {
                card { GuardianPreview(guardian: guardian, minimized: store.minimized) }.frame(width: GLook.previewWidth)
            }
        }
        // Minimized with the panel: each column shrinks to its header.
        .frame(height: store.minimized ? nil : max(height, GLook.minHeight), alignment: .top)
        .id(store.theme)  // redraw in the new theme's colours
    }

    @ViewBuilder private var ciRows: some View {
        if let rows = guardian.state?.ci?.rows {
            if rows.isEmpty { GEmpty(text: L("Нищо не върви", "Nothing running")) }
            let several = Set(rows.map(\.repo)).count > 1
            ForEach(rows) { row in
                CIRowView(row: row, showRepo: several, selected: guardian.selected == .ci(row.id)) { guardian.select(.ci(row.id)) }
            }
        } else {
            GEmpty(text: L("Събирам данните…", "Collecting data…"))
        }
    }

    @ViewBuilder private var e2eRows: some View {
        if let rows = guardian.state?.e2e?.rows {
            if rows.isEmpty { GEmpty(text: L("Няма e2e гейтове в последните часове", "No e2e gates in the last hours")) }
            ForEach(rows) { row in
                E2ERowView(row: row, selected: guardian.selected == .e2e(row.launch)) { guardian.select(.e2e(row.launch)) }
            }
        } else {
            GEmpty(text: L("Събирам данните…", "Collecting data…"))
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxHeight: store.minimized ? nil : .infinity, alignment: .top)
            .background(Glass())
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.ink.opacity(0.18), lineWidth: 0.5))
    }

    private func column<Rows: View>(title: String, subtitle: String?, help: String, counts: [(String, String)], values: [String: Int],
                                    error: String?, module: Module, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(GLook.ink).help(help)
                if let subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(GLook.muted).lineLimit(1).help(help) }
                ForEach(counts, id: \.0) { key, word in
                    if let n = values[key], n > 0 || key == "running" {
                        Text("\(n) \(word)").font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(key == "running" ? GLook.muted : GLook.color(key))
                    }
                }
                Spacer(minLength: 0)
                if guardian.refreshing { ProgressView().controlSize(.mini) }
                Button { turnOff(module) } label: {
                    Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(GLook.muted)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Спри: колоната се скрива и не се тегли нищо, докато не я пуснеш от Модули", "Stop: the column goes away and nothing is fetched until you turn it on in Modules"))
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, store.minimized ? 12 : 8)
            if !store.minimized {
                Rectangle().fill(Palette.ink.opacity(0.1)).frame(height: 0.5)
                if let error {
                    Text("⚠︎ \(error)").font(.system(size: 11)).foregroundStyle(GLook.orange).lineLimit(2)
                        .padding(.horizontal, 14).padding(.vertical, 4)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { rows() }.padding(.vertical, 4).padding(.horizontal, 4)
                }
            }
        }
        .gesture(WindowDragGesture())
    }
}

struct GDot: View {
    let state: String
    @State private var dim = false

    var body: some View {
        let pulses = state == "running" || state == "warning"
        Circle().fill(GLook.color(state)).frame(width: 9, height: 9)
            .opacity(pulses && dim ? 0.35 : 1)
            .onAppear {
                guard pulses else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever()) { dim = true }
            }
    }
}

struct GEmpty: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(GLook.muted).frame(maxWidth: .infinity).padding(.vertical, 20)
    }
}

/// A small rounded label: the repo, ★ master, ★ ПРОД.
struct GBadge: View {
    let text: String
    var fill: Color? = nil

    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .bold)).foregroundStyle(fill == nil ? GLook.muted : GLook.ink)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(fill ?? .clear))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(fill == nil ? GLook.muted.opacity(0.5) : .clear))
    }
}

private struct RowChrome: ViewModifier {
    let selected: Bool
    let tap: () -> Void
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.ink.opacity(selected ? 0.13 : hover ? 0.07 : 0)))
            .overlay(alignment: .leading) { if selected { Capsule().fill(Palette.accent).frame(width: 3).padding(.vertical, 6) } }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: tap)
            .help(L("Покажи какво е станало", "Show what happened"))
    }
}

struct CIRowView: View {
    let row: CIRow
    let showRepo: Bool
    let selected: Bool
    let tap: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            GDot(state: row.state).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if showRepo { GBadge(text: row.repo.split(separator: "/").last.map(String.init) ?? row.repo) }
                    if row.main {
                        GBadge(text: "★ \(row.mainBranch ?? "master")",
                               fill: GLook.color(row.lastFailed != nil ? "failed" : row.state).opacity(0.3))
                    }
                    Text(row.title).font(.system(size: 12, weight: .medium)).foregroundStyle(GLook.ink).lineLimit(1)
                }
                Text(meta).font(.system(size: 11).monospacedDigit()).foregroundStyle(GLook.muted).lineLimit(1)
                if let reason = row.reason, row.state == "failed" {
                    Text(reason).font(.system(size: 11, design: .monospaced)).foregroundStyle(GLook.red).lineLimit(2)
                }
                if let last = row.lastFailed {
                    Text(L("\(row.mainBranch ?? "master") е червен: ", "\(row.mainBranch ?? "master") is red: ") + last)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(GLook.red).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .modifier(RowChrome(selected: selected, tap: tap))
    }

    private var meta: String {
        var parts: [String] = []
        if let pr = row.pr { parts.append("#\(pr)") }
        if !row.author.isEmpty { parts.append(row.author) }
        parts.append(GLook.label(row.state))
        let going = row.state == "running" || row.state == "queued"
        parts.append(going ? guardianSince(row.started) : L("преди \(guardianSince(row.updated))", "\(guardianSince(row.updated)) ago"))
        return parts.joined(separator: " · ")
    }
}

struct E2ERowView: View {
    let row: E2ERow
    let selected: Bool
    let tap: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            GDot(state: row.state).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if row.prod { GBadge(text: "★ ПРОД", fill: GLook.color(row.state).opacity(0.35)) }
                    Text(row.launcher.isEmpty ? "e2e gate" : row.launcher).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(GLook.ink).lineLimit(1)
                    Text(row.launch).font(.system(size: 11, design: .monospaced)).foregroundStyle(GLook.muted)
                }
                Text(meta).font(.system(size: 11).monospacedDigit()).foregroundStyle(GLook.muted).lineLimit(1)
                if !row.failing.isEmpty, row.state != "passed" {
                    Text(L("\(row.failing.count) паднали: ", "\(row.failing.count) failed: ") + row.failing.joined(separator: ", "))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(row.state == "failed" ? GLook.red : row.state == "warning" ? GLook.orange : GLook.muted)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
        .opacity(row.state == "superseded" ? 0.55 : 1)
        .modifier(RowChrome(selected: selected, tap: tap))
    }

    private var meta: String {
        var parts = [GLook.label(row.state)]
        if row.suites > 0 {
            parts.append(row.done < row.suites ? L("\(row.done)/\(row.suites) suite-а", "\(row.done)/\(row.suites) suites")
                                               : L("\(row.suites) suite-а", "\(row.suites) suites"))
        }
        if !row.running.isEmpty, row.running != ["all"] { parts.append(L("пак: ", "re-running ") + row.running.joined(separator: ", ")) }
        if row.retries > 0 { parts.append(L("\(row.retries) повторения", "\(row.retries) retries")) }
        let going = row.state == "running" || row.state == "warning"
        parts.append(going ? guardianSince(row.started) : L("преди \(guardianSince(row.updated))", "\(guardianSince(row.updated)) ago"))
        return parts.joined(separator: " · ")
    }
}

// MARK: - Preview

struct GuardianPreview: View {
    @ObservedObject var guardian: GuardianStore
    /// Minimized with the panel: only the preview's header.
    var minimized = false

    var body: some View {
        let close = { guardian.selected = nil }
        if minimized {
            GPreviewHeader(title: title, close: close, bottom: 12)
        } else {
            full(close)
        }
    }

    private var title: String {
        switch guardian.selected {
        case .ci(let id):
            guard let row = guardian.state?.ci?.rows.first(where: { $0.id == id }) else { return L("Преглед", "Preview") }
            return CIPreview.title(row)
        case .e2e(let launch):
            guard let row = guardian.state?.e2e?.rows.first(where: { $0.launch == launch }) else { return L("Преглед", "Preview") }
            return E2EPreview.title(row)
        case nil:
            return L("Преглед", "Preview")
        }
    }

    private func full(_ close: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch guardian.selected {
            case .ci(let id):
                if let row = guardian.state?.ci?.rows.first(where: { $0.id == id }) { CIPreview(row: row, close: close) } else { gone(close) }
            case .e2e(let launch):
                if let row = guardian.state?.e2e?.rows.first(where: { $0.launch == launch }) { E2EPreview(row: row, close: close) } else { gone(close) }
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func gone(_ close: @escaping () -> Void) -> some View {
        VStack {
            GPreviewHeader(title: L("Преглед", "Preview"), close: close)
            Spacer()
            GEmpty(text: L("Този run вече не е в списъка.", "This run is no longer in the list."))
            Spacer()
        }
    }
}

struct GPreviewHeader: View {
    let title: String
    let close: () -> Void
    var bottom: CGFloat = 8

    var body: some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(GLook.ink).lineLimit(1)
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(GLook.muted)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(L("Затвори прегледа", "Close the preview"))
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, bottom)
        .gesture(WindowDragGesture())
    }
}

struct GFact: View {
    let label: String
    let value: String
    var link: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(GLook.muted).frame(width: 84, alignment: .leading)
            if let link, let url = URL(string: link) {
                Text(value).font(.system(size: 12)).foregroundStyle(GLook.blue).underline()
                    .onTapGesture { NSWorkspace.shared.open(url) }
            } else {
                Text(value).font(.system(size: 12)).foregroundStyle(GLook.ink).textSelection(.enabled)
            }
        }
    }
}

struct GLogBox: View {
    let text: String
    var body: some View {
        ScrollView(.horizontal) {
            Text(text).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(GLook.ink.opacity(0.9))
                .textSelection(.enabled).fixedSize(horizontal: true, vertical: false).padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(Theme.current.dark ? 0.35 : 0.06)))
    }
}

struct GActionBar: View {
    let openURL: String?
    var prURL: String? = nil
    let investigate: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            button(L("Отвори CI", "Open CI"), symbol: "arrow.up.right.square", fill: Palette.ink.opacity(0.12), text: GLook.ink) { open(openURL) }
                .disabled(openURL == nil)
            if prURL != nil {
                button(L("Отвори PR", "Open PR"), symbol: "arrow.triangle.pull", fill: Palette.ink.opacity(0.12), text: GLook.ink) { open(prURL) }
            }
            Spacer()
            button("Investigate with AI", symbol: "sparkles", fill: investigate == nil ? GLook.grey.opacity(0.25) : Palette.accent,
                   text: investigate == nil ? GLook.muted : .black) { investigate?() }
                .disabled(investigate == nil)
                .help(investigate == nil
                      ? L("Само за паднали run-ове", "Only for runs that failed")
                      : L("Отваря нова Claude Code сесия с това, което е паднало, за да намери причината и да я оправи",
                          "Opens a new Claude Code session with what failed, to find the cause and fix it"))
        }
        .padding(12)
        .background(Palette.ink.opacity(0.05))
    }

    private func open(_ url: String?) {
        guard let url, let u = URL(string: url) else { return }
        NSWorkspace.shared.open(u)
    }

    private func button(_ title: String, symbol: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(fill))
                .foregroundStyle(text)
        }
        .buttonStyle(.plain)
    }
}

private struct StateLine: View {
    let state: String
    var body: some View {
        HStack(spacing: 8) {
            GDot(state: state)
            Text(GLook.label(state).capitalized).font(.system(size: 12, weight: .semibold)).foregroundStyle(GLook.color(state))
        }
    }
}

struct CIPreview: View {
    let row: CIRow
    let close: () -> Void

    var body: some View {
        let going = row.state == "running" || row.state == "queued"
        VStack(alignment: .leading, spacing: 0) {
            GPreviewHeader(title: Self.title(row), close: close)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    StateLine(state: row.state)
                    Text(row.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(GLook.ink)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    VStack(alignment: .leading, spacing: 4) {
                        if let pr = row.pr { GFact(label: "PR", value: "#\(pr)", link: row.prUrl) }
                        GFact(label: L("Клон", "Branch"), value: row.branch)
                        if !row.author.isEmpty { GFact(label: L("От", "By"), value: row.author) }
                        if let workflow = row.workflow { GFact(label: "Workflow", value: workflow) }
                        GFact(label: going ? L("Върви от", "Running") : L("Свършил", "Finished"),
                              value: going ? guardianSince(row.started) : L("преди \(guardianSince(row.updated))", "\(guardianSince(row.updated)) ago"))
                    }
                    if row.lastFailed != nil {
                        Text(L("\(row.mainBranch ?? "master") е червен: последният завършил run е паднал и остава червен, докато този не мине.",
                               "\(row.mainBranch ?? "master") is red: the last finished run failed, and it stays red until this run passes."))
                            .font(.system(size: 12)).foregroundStyle(GLook.red).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(row.jobs ?? [], id: \.self) { job in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(job.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(GLook.ink)
                            Text(job.reason).font(.system(size: 12, design: .monospaced)).foregroundStyle(GLook.red)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            if !job.excerpt.isEmpty { GLogBox(text: job.excerpt) }
                        }
                        .padding(.top, 4)
                    }
                    if going, row.lastFailed == nil {
                        Text(L("Още нищо не е паднало.", "Nothing has failed yet.")).font(.system(size: 12)).foregroundStyle(GLook.muted)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GActionBar(openURL: row.jobs?.first?.url ?? row.url, prURL: row.prUrl,
                       investigate: row.jobs?.isEmpty == false ? { Investigate.ci(row) } : nil)
        }
    }

    static func title(_ row: CIRow) -> String { row.main ? "\(row.repo) · \(row.mainBranch ?? "master")" : row.repo }
}

struct E2EPreview: View {
    let row: E2ERow
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GPreviewHeader(title: Self.title(row), close: close)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    StateLine(state: row.state)
                    Text(row.title).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).foregroundStyle(GLook.ink).textSelection(.enabled)
                    VStack(alignment: .leading, spacing: 4) {
                        GFact(label: L("Пуснат от", "Launched by"), value: row.launcher.isEmpty ? "?" : row.launcher)
                        GFact(label: "Suites", value: row.done < row.suites ? L("\(row.done) от \(row.suites)", "\(row.done) of \(row.suites) done") : "\(row.suites)")
                        if row.retries > 0 { GFact(label: L("Повторения", "Retries"), value: "\(row.retries)") }
                        if !row.running.isEmpty { GFact(label: L("Вървят", "Running"), value: row.running.joined(separator: ", ")) }
                        GFact(label: L("Започнал", "Started"), value: L("преди \(guardianSince(row.started))", "\(guardianSince(row.started)) ago"))
                    }
                    if row.state == "warning" {
                        Text(L("Има паднали suite-ове, но не е свършило: върви повторение или ще започне до минути.",
                               "Suites failed, but it is not over: a retry is running or about to start."))
                            .font(.system(size: 12)).foregroundStyle(GLook.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(row.suiteDetails ?? [], id: \.self) { detail in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(detail.suite).font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(row.state == "failed" ? GLook.red : GLook.orange)
                                Image(systemName: "arrow.up.right.square").font(.system(size: 11)).foregroundStyle(GLook.muted)
                            }
                            .onTapGesture { URL(string: detail.url).map { NSWorkspace.shared.open($0) } }
                            if !detail.summary.isEmpty { Text(detail.summary).font(.system(size: 11)).foregroundStyle(GLook.muted) }
                            ForEach(detail.tests, id: \.self) { test in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(test.test).font(.system(size: 11, weight: .medium)).foregroundStyle(GLook.ink)
                                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                    if !test.error.isEmpty {
                                        Text(test.error).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(GLook.ink.opacity(0.75))
                                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(Theme.current.dark ? 0.3 : 0.05)))
                            }
                        }
                        .padding(.top, 4)
                    }
                    if (row.suiteDetails ?? []).isEmpty, row.state == "running" {
                        Text(L("Още нищо не е паднало.", "Nothing has failed yet.")).font(.system(size: 12)).foregroundStyle(GLook.muted)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GActionBar(openURL: row.state == "failed" ? row.url : row.runUrl ?? row.url,
                       investigate: row.state == "failed" || row.state == "warning" ? { Investigate.e2e(row) } : nil)
        }
    }

    static func title(_ row: E2ERow) -> String { row.prod ? "E2E gate · ★ ПРОД" : "E2E gate" }
}

/// The window's content: the panel, beside it the CI and e2e columns, and under them the support panel,
/// whichever modules are on. It reports the size of the whole, so the window grows as parts open.
struct WatcherRoot: View {
    @ObservedObject var store: Store
    @ObservedObject var guardian: GuardianStore
    @ObservedObject var support: SupportStore
    let meetings: Meetings
    let open: (String) -> Void
    let resized: (CGSize) -> Void
    let refresh: () -> Void
    let turnOff: (Module) -> Void
    let pickChannel: () -> Void
    @State private var panelHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                PanelView(store: store, meetings: meetings, open: open, resized: { _ in }, refresh: refresh)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { panelHeight = $0 }
                if store.isOn(.ciRuns) || store.isOn(.e2eGates) {
                    GuardianColumns(store: store, guardian: guardian, height: panelHeight, turnOff: turnOff)
                }
            }
            if store.isOn(.support) {
                SupportPanel(store: store, support: support, pickChannel: pickChannel, turnOff: { turnOff(.support) })
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            store.extraWidth = max(0, size.width - store.width)
            store.extraHeight = max(0, size.height - panelHeight)
            resized(size)
        }
    }
}
