import AppKit
import SwiftUI

// The support channel panel, under the panel and its columns: its own width and height, dragged on its right
// edge, bottom edge or corner. One card per message with the whole text, its thread, and Explain / Reply / PR.

struct SupportPanel: View {
    @ObservedObject var store: Store
    @ObservedObject var support: SupportStore
    let pickChannel: () -> Void
    let turnOff: () -> Void

    var body: some View {
        // Minimized with the panel: only the header, and no resizing.
        VStack(alignment: .leading, spacing: 0) {
            header
            if !store.minimized {
                Rectangle().fill(Palette.ink.opacity(0.1)).frame(height: 0.5)
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(width: support.width, height: store.minimized ? nil : support.height)
        .background(Glass())
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.ink.opacity(0.18), lineWidth: 0.5))
        .overlay { if !store.minimized { SupportResize(support: support) } }
        .id(store.theme)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "lifepreserver").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(support.onDuty ? Palette.accent : GLook.muted)
            Text("Support").font(.system(size: 13, weight: .semibold)).foregroundStyle(GLook.ink)
            Button(action: pickChannel) {
                Text(support.channel.isEmpty ? L("избери канал…", "pick a channel…") : "#\(support.state?.channel?.name ?? support.channel.trimmingCharacters(in: CharacterSet(charactersIn: "#")))")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(support.channel.isEmpty ? Palette.accent : GLook.muted)
            }
            .buttonStyle(.plain).help(L("Смени канала", "Change the channel"))
            if support.newCount > 0 {
                Text(L("\(support.newCount) нови", "\(support.newCount) new")).font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.black).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(GLook.orange))
                Button(L("прочетох всичко", "mark all read")) { support.markAllRead() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(GLook.muted)
            }
            Spacer(minLength: 0)
            if support.refreshing { ProgressView().controlSize(.mini) }
            Toggle(isOn: $support.onDuty) {
                Text(support.onDuty ? L("На смяна", "On duty") : L("Не съм на смяна", "Off duty"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(support.onDuty ? Palette.accent : GLook.muted)
            }
            .toggleStyle(.switch).controlSize(.mini).tint(Palette.accent)
            .help(L("На смяна: каналът се чете на всеки 10 секунди и всяко ново съобщение идва като известие",
                    "On duty: the channel is read every 10 seconds and every new message comes as a notification"))
            Button(action: turnOff) {
                Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(GLook.muted)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Скрий панела: модулът се изключва, докато не го пуснеш от Модули", "Hide the panel: the module is off until you turn it on in Modules"))
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, store.minimized ? 12 : 8)
        .gesture(WindowDragGesture())
    }

    @ViewBuilder private var content: some View {
        if support.channel.isEmpty {
            notice(L("Кой канал да следя?", "Which channel should I watch?"),
                   L("Име (support-portal), линк или id на Slack канал.", "A Slack channel's name (support-portal), link or id."),
                   button: L("Избери канал", "Pick a channel"), action: pickChannel)
        } else if support.state?.error == "no-token" {
            notice(L("Трябва Slack token", "A Slack token is needed"),
                   L("Пусни в Terminal:  ~/agent-widget/setup-slack-token.sh\nТой създава Slack app с правата за четене на канали и пази token-а в keychain-а.",
                     "Run in Terminal:  ~/agent-widget/setup-slack-token.sh\nIt creates a Slack app that can read channels and keeps the token in the keychain."),
                   button: nil, action: {})
        } else {
            VStack(spacing: 0) {
                if let error = support.state?.error {
                    Text("⚠︎ \(error)").font(.system(size: 11)).foregroundStyle(GLook.orange).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 4)
                }
                if !support.onDuty {
                    Text(L("Не си на смяна: не се чете и не идват известия. Виждаш последното прочетено.",
                           "Off duty: nothing is read and no notifications come. This is what was read last."))
                        .font(.system(size: 11)).foregroundStyle(GLook.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 4)
                }
                if support.messages.isEmpty {
                    GEmpty(text: support.state == nil ? L("Чета канала…", "Reading the channel…") : L("Няма съобщения в последните 3 дни", "No messages in the last 3 days"))
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(support.messages) { message in
                                    SupportCard(message: message, support: support).id(message.ts)
                                }
                            }
                            .padding(10)
                        }
                        .onChange(of: support.focus) { _, ts in
                            guard let ts else { return }
                            let card = support.messages.first { $0.posts.contains { $0.ts == ts } }?.ts ?? ts
                            withAnimation { proxy.scrollTo(card, anchor: .top) }
                            support.focus = nil
                        }
                    }
                }
            }
        }
    }

    private func notice(_ title: String, _ text: String, button: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(GLook.ink)
            Text(text).font(.system(size: 12)).foregroundStyle(GLook.muted).multilineTextAlignment(.center).textSelection(.enabled)
            if let button {
                Button(action: action) {
                    Text(button).font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.accent))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(20).frame(maxWidth: .infinity)
    }
}

/// One message: who and when, the whole text, its thread, the actions and their answers.
struct SupportCard: View {
    let message: SupportMessage
    @ObservedObject var support: SupportStore
    @State private var showThread = false

    var body: some View {
        let new = support.isNew(message)
        VStack(alignment: .leading, spacing: 8) {
            SupportPostView(post: message.post, new: support.isNew(message.post), large: true)
            if let replies = message.replies, !replies.isEmpty {
                Button { showThread.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showThread ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                        Text(replies.count == 1 ? L("1 отговор в треда", "1 reply in the thread") : L("\(replies.count) отговора в треда", "\(replies.count) replies in the thread"))
                        if replies.contains(where: support.isNew) { Text(L("· нови", "· new")).foregroundStyle(GLook.orange) }
                    }
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(GLook.blue)
                }
                .buttonStyle(.plain)
                if showThread || replies.contains(where: support.isNew) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(replies, id: \.ts) { reply in SupportPostView(post: reply, new: support.isNew(reply), large: false) }
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Palette.ink.opacity(0.15)).frame(width: 2) }
                }
            }
            actions
            if let explanation = support.answer(.explain, for: message) {
                SupportAnswerBox(title: L("Обяснение", "Explanation"), answer: explanation, copy: false,
                                 again: { support.ask(.explain, about: message) }, close: { support.forget(.explain, for: message) },
                                 openInClaude: { support.openInClaude(.explain, about: message) })
            }
            if let reply = support.answer(.reply, for: message) {
                SupportAnswerBox(title: L("Чернова на отговор", "Draft reply"), answer: reply, copy: true,
                                 again: { support.ask(.reply, about: message) }, close: { support.forget(.reply, for: message) },
                                 openInClaude: { support.openInClaude(.reply, about: message) }, openThread: message.url)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.ink.opacity(new ? 0.1 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(new ? GLook.orange.opacity(0.7) : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { support.markRead(message) }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            SupportButton(title: L("Обясни ми", "Explain it"), symbol: "sparkles", primary: true,
                          running: support.answer(.explain, for: message)?.running == true) {
                support.markRead(message)
                support.ask(.explain, about: message)
            }
            .help(L("AI чете съобщението и кода на портала и ти обяснява на български какво е и къде да гледаш",
                    "AI reads the message and the portal code and explains what it is and where to look"))
            SupportButton(title: L("Подготви отговор", "Draft a reply"), symbol: "text.bubble", primary: false,
                          running: support.answer(.reply, for: message)?.running == true) {
                support.markRead(message)
                support.ask(.reply, about: message)
            }
            .help(L("AI пише чернова на отговор в треда; копираш я и я пускаш сам", "AI drafts a reply for the thread; you copy and post it yourself"))
            SupportButton(title: L("Направи PR", "Make a PR"), symbol: "arrow.triangle.pull", primary: false, running: false) {
                support.markRead(message)
                SupportAI.makePR(message, channel: support.state?.channel?.name ?? support.channel,
                                 explanation: support.answer(.explain, for: message).flatMap { $0.failed || $0.running ? nil : $0.text })
            }
            .help(L("Отваря нова Claude Code сесия в портала с това съобщение: да намери причината, да я оправи и да отвори PR",
                    "Opens a new Claude Code session in the portal with this message: find the cause, fix it and open a PR"))
            Spacer(minLength: 0)
            SupportButton(title: "Slack", symbol: "arrow.up.right.square", primary: false, running: false) {
                support.markRead(message)
                openLink(message.url)
            }
            .help(L("Отвори съобщението в Slack", "Open the message in Slack"))
        }
    }
}

struct SupportPostView: View {
    let post: SupportPost
    let new: Bool
    let large: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(post.name).font(.system(size: large ? 12.5 : 12, weight: .semibold)).foregroundStyle(GLook.ink)
                if post.mine { GBadge(text: L("ти", "you")) }
                Text(when).font(.system(size: 11).monospacedDigit()).foregroundStyle(GLook.muted)
                if new {
                    Text(L("НОВО", "NEW")).font(.system(size: 9.5, weight: .heavy)).foregroundStyle(.black)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(GLook.orange))
                }
            }
            if !post.text.isEmpty {
                Text(post.text).font(.system(size: large ? 13 : 12)).foregroundStyle(GLook.ink.opacity(large ? 1 : 0.9))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if !post.files.isEmpty {
                Text("📎 " + post.files.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(GLook.muted)
            }
        }
    }

    private var when: String {
        let date = post.date
        let time = date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
        let ago = Int(Date().timeIntervalSince(date))
        let since = ago < 60 ? L("сега", "now") : ago < 3600 ? L("преди \(ago / 60) мин", "\(ago / 60)m ago")
            : ago < 86400 ? L("преди \(ago / 3600) ч", "\(ago / 3600)h ago") : ""
        return since.isEmpty ? time : "\(time) · \(since)"
    }
}

struct SupportButton: View {
    let title: String
    let symbol: String
    let primary: Bool
    let running: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if running { ProgressView().controlSize(.mini) } else { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(primary ? Palette.accent : Palette.ink.opacity(0.12)))
            .foregroundStyle(primary ? Color.black : GLook.ink)
        }
        .buttonStyle(.plain)
        .disabled(running)
    }
}

/// An AI answer under a card: a spinner while it runs, then the text, with Copy for a draft reply.
struct SupportAnswerBox: View {
    let title: String
    let answer: SupportAnswer
    let copy: Bool
    let again: () -> Void
    let close: () -> Void
    let openInClaude: () -> Void
    var openThread: String? = nil
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: copy ? "text.bubble" : "sparkles").font(.system(size: 11)).foregroundStyle(Palette.accent)
                Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(GLook.ink)
                Spacer()
                if !answer.running {
                    if copy, !answer.failed {
                        small(copied ? L("копирано ✓", "copied ✓") : L("Копирай", "Copy")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(answer.text, forType: .string)
                            copied = true
                        }
                        if let openThread { small(L("Към треда", "Open thread")) { openLink(openThread) } }
                    }
                    if answer.failed { small(L("Отвори в Claude Code", "Open in Claude Code"), action: openInClaude) }
                    small(L("Пак", "Again"), action: again)
                }
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(GLook.muted).frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
            }
            if answer.running {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L("Claude чете съобщението и кода…", "Claude is reading the message and the code…")).font(.system(size: 11.5)).foregroundStyle(GLook.muted)
                }
            } else {
                Text(markdown(answer.text)).font(.system(size: 12.5))
                    .foregroundStyle(answer.failed ? GLook.red : GLook.ink)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(Theme.current.dark ? 0.3 : 0.05)))
    }

    private func small(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(GLook.blue)
        }
        .buttonStyle(.plain)
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// The panel's right edge, bottom edge and corner: dragging them sets the panel's own size; the window
/// follows its content, so the panel and its columns above keep theirs.
struct SupportResize: View {
    @ObservedObject var support: SupportStore
    @State private var start: (mouse: NSPoint, size: CGSize)?

    var body: some View {
        ZStack {
            handle(x: true, y: false).frame(width: 6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            handle(x: false, y: true).frame(height: 5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            handle(x: true, y: true).frame(width: 16, height: 16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }

    private func handle(x: Bool, y: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: x && y ? .bottomTrailing : x ? .trailing : .bottom))
            .highPriorityGesture(DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    let from = start ?? (mouse, CGSize(width: support.width, height: support.height))
                    start = from
                    if x { support.width = min(SupportStore.widths.upperBound, max(SupportStore.widths.lowerBound, from.size.width + mouse.x - from.mouse.x)) }
                    if y { support.height = min(SupportStore.heights.upperBound, max(SupportStore.heights.lowerBound, from.size.height - (mouse.y - from.mouse.y))) }
                }
                .onEnded { _ in start = nil })
    }
}

func openLink(_ link: String) {
    if let url = URL(string: link) { NSWorkspace.shared.open(url) }
}
