import SwiftUI

extension ClaudeUsage.Window {
    /// Once its reset time passes, a window has started over at 0%.
    func live(at now: Date) -> (used: Double, resetsAt: Date?, wasReset: Bool) {
        resetsAt > now ? (used, resetsAt, false) : (0, nil, true)
    }
}

extension ClaudeUsage {
    /// A one-line verdict, like the Usage page's: limit reached, or on track for the weekly reset.
    func headline(at now: Date) -> String {
        if let session = session?.live(at: now), session.used >= 100, let reset = session.resetsAt {
            return "Session limit reached. It resets at \(reset.formatted(date: .omitted, time: .shortened))."
        }
        guard let week = self.week else { return "Usage from your last Claude Code session." }
        let live = week.live(at: now)
        let day = (live.resetsAt ?? week.resetsAt.addingTimeInterval(7 * 86_400)).formatted(.dateTime.weekday(.wide))
        if live.used >= 100 { return "Weekly limit reached. It resets \(day)." }
        // How far through the week we are, against how much of the week's allowance is used.
        let start = week.resetsAt.addingTimeInterval(-7 * 86_400)
        let elapsed = min(max(now.timeIntervalSince(start) / (7 * 86_400), 0), 1) * 100
        if live.wasReset || live.used <= elapsed + 5 { return "On track. You should reach \(day)'s reset with room to spare." }
        return "Going faster than usual: \(Int(live.used.rounded()))% used, \(Int(elapsed.rounded()))% of the week gone."
    }
}

/// The usage pages with the exact figures.
@MainActor
enum UsagePages {
    static let claudeBundle = "com.anthropic.claudefordesktop"
    static let geminiBundle = "com.google.GeminiMacOS"

    static var hasClaudeApp: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeBundle) != nil }
    static var hasGeminiApp: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: geminiBundle) != nil }
    /// Says what happened, through the notch's toast.
    static var announce: (String) -> Void = { _ in }

    /// Desktop and Code may be signed into different accounts.
    static func claudeReading(file: ClaudePlanUsage.Sample?, statusLine: ClaudeUsage?, useDesktop: Bool)
        -> (session: Double?, week: Double?, at: Date, resets: ClaudeUsage?)? {
        if useDesktop {
            return file.map { ($0.session, $0.week, $0.at, nil) }
        }
        guard let statusLine else { return nil }
        return (statusLine.session?.used, statusLine.week?.used, statusLine.updated, statusLine)
    }

    /// Settings → "Open usage inside the apps" is off by default: the notch shows the numbers itself.
    static func openClaude() {
        if Prefs.bool(Prefs.usageInAppWindow), AppAutomation.isTrusted, hasClaudeApp,
           NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundle).first != nil {
            AppAutomation.openClaudeUsageInNewWindow(bundleID: claudeBundle,
                                                     link: "claude://claude.ai/settings/usage") { outcome in
                if outcome != .pressed { announce("Opened Claude's usage page") }
            }
            return
        }
        if Prefs.bool(Prefs.claudeUsageInApp) && hasClaudeApp {
            // The Claude app's own link scheme: claude://claude.ai/<page> opens that page in the app.
            open("claude://claude.ai/settings/usage", "Claude (in the app)")
        } else {
            open("https://claude.ai/settings/usage", "Claude")
        }
    }

    static func openCodex() {
        open("https://chatgpt.com/codex/settings/usage", "Codex")
    }

    /// Gemini keeps no usage on this Mac, so the notch opens the app's own Usage limits screen
    /// (⌘, then the sidebar item). The web page is the fallback.
    static func openGemini() {
        if Prefs.bool(Prefs.geminiOpensApp),
           inAppWindow(bundleID: geminiBundle, names: ["Usage limits", "Usage"], appName: "Gemini") { return }
        open("https://gemini.google.com/usage", "Gemini")
    }

    /// ⌘, in the app, then its Usage item. Returns false when that isn't possible (no permission or
    /// the app isn't installed) so the caller falls back to the usage page.
    private static func inAppWindow(bundleID: String, names: [String], appName: String) -> Bool {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil else { return false }
        guard AppAutomation.isTrusted else {
            // Remember the automatic prompt across launches. Settings can still ask explicitly.
            if !Prefs.bool(Prefs.accessibilityPromptShown) {
                AppAutomation.requestTrust()
                announce("Allow Accessibility to open usage inside \(appName)")
                ActivityLog.note("usage window needs Accessibility permission")
            }
            return false
        }
        AppAutomation.openUsage(bundleID: bundleID, itemNames: names) { outcome in
            ActivityLog.note("\(appName) usage window: \(outcome.rawValue)")
            if outcome == .settingsOnly {
                announce("Opened \(appName) settings — pick \(names[0])")
            }
        }
        return true
    }

    /// claude.ai's usage page, for the exact figures and usage credits.
    static func openClaudePage() {
        open(Prefs.bool(Prefs.claudeUsageInApp) && hasClaudeApp
             ? "claude://claude.ai/settings/usage" : "https://claude.ai/settings/usage", "Claude")
    }

    private static func open(_ address: String, _ name: String) {
        ActivityLog.note("opened the \(name) usage page")
        NSWorkspace.shared.open(URL(string: address)!)
    }
}

/// A shortcut to a provider’s usage information.
struct UsageIconButton: View {
    enum Kind { case claude, gemini, codex }

    let kind: Kind
    let claude: ClaudeBridge
    var vm: NotchViewModel?
    
    @State private var hovering = false

    var body: some View {
        Button { press() } label: {
            icon
                .font(.system(size: 11, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.14 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(kind == .codex ? "" : help)
        .accessibilityLabel(help)
    }

    @ViewBuilder private var icon: some View {
        switch kind {
        case .claude:
            Image(systemName: "sparkle").foregroundStyle(Color.claude)
        case .gemini:
            Image(systemName: "sparkles").foregroundStyle(
                LinearGradient(colors: [Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.62, green: 0.45, blue: 0.93)],
                               startPoint: .bottomLeading, endPoint: .topTrailing))
        case .codex:
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .foregroundStyle(Color(white: 0.9))
        }
    }

    /// For --usagetest: the same thing a click does.
    func pressForTest() { press() }

    private func press() {
        if kind == .codex {
            vm?.toggleUsageCard(.codex)
        } else if kind == .claude, Prefs.bool(Prefs.usageInAppWindow) {
            UsagePages.openClaude()
        } else if kind == .gemini, Prefs.bool(Prefs.geminiOpensApp) {
            UsagePages.openGemini()  // for people who'd rather jump into Gemini itself
        } else {
            vm?.toggleUsageCard()
        }
    }

    private var help: String {
        switch kind {
        case .codex:
            return "Codex usage"
        case .gemini:
            return "Gemini usage"
        case .claude:
            // If a Terminal session has reported usage, the tooltip carries it.
            guard let session = claude.usage?.session?.live(at: .now), let reset = session.resetsAt else { return "Claude usage" }
            return "Claude usage · session \(Int(session.used.rounded()))%, resets \(reset.formatted(date: .omitted, time: .shortened))"
        }
    }
}

/// Usage cards shown inside the notch.
struct UsageCard: View {
    let vm: NotchViewModel
    let kind: UsageCardKind
    private static let codexRowsMaxHeight: CGFloat = 176
    @State private var codexRowsHeight: CGFloat = 0
    @AppStorage(Prefs.geminiUsage) private var geminiEnabled = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 8) {
                switch kind {
                case .claude:
                    claude(now: context.date)
                    if geminiEnabled {
                        Divider().overlay(Color.white.opacity(0.08))
                        gemini(now: context.date)
                    }
                case .codex:
                    codex(now: context.date)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 272, alignment: .leading)
        .background(shape.fill(Color(white: 0.11)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
    }

    // MARK: Claude

    @ViewBuilder private func claude(now: Date) -> some View {
        let desktop = UsagePages.hasClaudeApp
        let reading = UsagePages.claudeReading(file: vm.planUsage.latest, statusLine: vm.claude.usage,
                                               useDesktop: desktop)
        usageHeader(desktop ? "Claude" : "Claude Code", icon: "sparkle", tint: .claude,
                    at: reading?.at, now: now) {
            if desktop {
                refreshButton(help: "Re-read the latest Claude Desktop sample") {
                    vm.planUsage.reload()
                    UsagePages.announce(vm.planUsage.latest == nil
                                        ? "Claude Desktop has no usage sample yet"
                                        : "Re-read Claude Desktop’s latest saved sample")
                }
            }
            link(desktop && Prefs.bool(Prefs.claudeUsageInApp) ? "Open Claude" : "claude.ai") {
                UsagePages.openClaudePage()
            }
        }
        if let reading {
            if let session = reading.session {
                UsageProgressRow(title: "Current session", used: session, resets: reading.resets?.session?.resetsAt, now: now)
            }
            if let week = reading.week {
                UsageProgressRow(title: "This week", used: week, resets: reading.resets?.week?.resetsAt, now: now)
            }
            if now.timeIntervalSince(reading.at) > 30 * 60 {
                Text("Saved reading. Open Claude for current usage.")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(desktop ? "Open Claude Desktop to check your account’s usage."
                         : "Claude Code hasn’t reported usage yet.")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Codex

    @ViewBuilder private func codex(now: Date) -> some View {
        let usage = CodexUsage.shared
        usageHeader("Codex", icon: "chevron.left.forwardslash.chevron.right", tint: Color(white: 0.9),
                    at: usage.updatedAt, now: now) {
            refreshButton(help: "Refresh Codex usage") { usage.refresh(force: true) }
                .disabled(usage.loading)
            link("chatgpt.com", action: UsagePages.openCodex)
        }
        ScrollView {
            codexRows(usage, now: now)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { codexRowsHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(codexRowsHeight, Self.codexRowsMaxHeight))
    }

    private func codexRows(_ usage: CodexUsage, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(usage.rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case let .window(title, used, resets):
                    UsageProgressRow(title: title, used: used, resets: resets, now: now)
                case let .detail(text):
                    Text(text).font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            if !usage.message.isEmpty {
                Text(usage.message)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Gemini

    @ViewBuilder private func gemini(now: Date) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.gemini)
            Text("Gemini").font(.system(size: 11, weight: .semibold)).fixedSize()
            if let reading = vm.gemini.latest {
                Text("· \(age(reading.at, now: now))").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            Spacer()
            if vm.gemini.isReading {
                ProgressView().controlSize(.mini)
            } else {
                refreshButton(help: "Read Gemini's usage again (nothing appears on screen)") { vm.gemini.refresh() }
            }
            link("open") { UsagePages.openGemini() }
        }
        if let reading = vm.gemini.latest {
            UsageProgressRow(title: "Current usage", used: reading.session, now: now, note: reading.sessionResets)
            UsageProgressRow(title: "Weekly limit", used: reading.week, now: now, note: reading.weekResets)
        } else {
            Text(vm.gemini.isReading ? "Reading Gemini's usage…"
                 : "Open Gemini once and these fill in; NotchNest reads them quietly after that.")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Pieces

    private func usageHeader<Actions: View>(_ title: String, icon: String, tint: Color, at: Date?,
                                            now: Date, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
            Text(title).font(.system(size: 11, weight: .semibold)).fixedSize()
            if let at { Text("· \(age(at, now: now))").font(.system(size: 9)).foregroundStyle(.secondary) }
            Spacer()
            actions()
        }
    }

    private func refreshButton(help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Text(title)
                Image(systemName: "arrow.up.right")
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "live" while an app is writing, otherwise how old the numbers are.
    private func age(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 2 { return "live" }
        if minutes < 60 { return "\(minutes) min ago" }
        if minutes < 1440 { return "\(minutes / 60)h ago" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

extension Color {
    /// Gemini's blue-purple, for its icon and bars.
    static let gemini = Color(red: 0.32, green: 0.55, blue: 0.98)
}

private struct UsageProgressRow: View {
    let title: String
    let used: Double
    var resets: Date? = nil
    let now: Date
    var note = ""

    var body: some View {
        let colour = used >= 90 ? Color(red: 0.87, green: 0.33, blue: 0.30) : Color(red: 0.33, green: 0.52, blue: 0.93)
        let caption = resets.map { reset in
            let dateStyle: Date.FormatStyle.DateStyle = Calendar.current.isDate(reset, inSameDayAs: now) ? .omitted : .abbreviated
            return reset > now ? "Resets \(reset.formatted(date: dateStyle, time: .shortened))" : ""
        } ?? note
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 11, weight: .medium))
                Spacer()
                Text("\(Int(used.rounded()))% used")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(used >= 90 ? colour : Color.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(colour).frame(width: max(used > 0 ? 4 : 0, geo.size.width * min(used, 100) / 100))
                }
            }
            .frame(height: 5)
            if !caption.isEmpty {
                Text(caption).font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }
}
