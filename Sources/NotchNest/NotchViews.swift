import SwiftUI

enum NotchColor: String, CaseIterable {
    case black = "Black"
    case graphite = "Graphite"
    case midnight = "Midnight Blue"
    case glass = "Glass"

    @ViewBuilder var background: some View {
        switch self {
        case .black: Color.black
        case .graphite: Color(white: 0.12)
        case .midnight: Color(red: 0.06, green: 0.09, blue: 0.16)
        case .glass:
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.42))
        }
    }
}

struct NotchRootView: View {
    let vm: NotchViewModel
    // Read in body so toggling these in Settings refreshes the closed notch immediately.
    @AppStorage(Prefs.musicActivity) private var musicActivity = true
    @AppStorage(Prefs.eventActivity) private var eventActivity = true
    @AppStorage(Prefs.lyrics) private var lyricsEnabled = true

    @AppStorage(Prefs.notchColor) private var notchColor = NotchColor.black.rawValue
    @AppStorage(Prefs.notchCornerRadius) private var cornerRadius = Prefs.defaultNotchCornerRadius
    @AppStorage(Prefs.notchShadow) private var showsShadow = true

    var body: some View {
        let _ = (musicActivity, eventActivity, lyricsEnabled)
        let size = vm.shapeSize
        let shape = NotchShape(size: size, topRadius: vm.isOpen ? NotchViewModel.openFlare : NotchViewModel.closedFlare,
                               bottomRadius: vm.isOpen ? cornerRadius : (vm.detailHeight > 0 ? 14 : 10))
        let expandedColor = NotchColor(rawValue: notchColor) ?? .black

        // The layout stays fixed while one animated silhouette clips the fill and both content layers.
        ZStack(alignment: .top) {
            Color.black.opacity(vm.isOpen && expandedColor == .glass ? 0 : 1)
            expandedColor.background.opacity(vm.isOpen ? 1 : 0)
            if !vm.isOpen {
                closedContent
                    .frame(width: vm.closedShapeSize.width)
                    .transition(.opacity)
                    .zIndex(1)
            }
            if vm.isOpen {
                OpenNotchView(vm: vm)
                    .frame(width: NotchViewModel.openSize.width - 2 * (NotchViewModel.openFlare + 16),
                           height: NotchViewModel.openSize.height)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(shape)
        .compositingGroup()
        .shadow(color: .black.opacity(vm.isOpen && showsShadow ? 0.6 : 0), radius: 18, y: 8)
        .contentShape(shape)
        .overlay(alignment: .top) {
            // Cards can hang below the silhouette like dropdowns.
            if vm.isOpen {
                cards.padding(.trailing, NotchViewModel.openFlare + 8)
                    .frame(width: NotchViewModel.openSize.width, alignment: .trailing)
            }
        }
        .overlay(alignment: .top) {
            // Only the notch row: the row under it (lyrics, Allow/Deny, Add to Tray) takes its own clicks.
            if !vm.isOpen {
                Color.clear
                    .frame(width: size.width, height: vm.geometry.notchSize.height)
                    .contentShape(Rectangle())
                    .onTapGesture { location in closedTap(at: location, width: size.width) }
            }
        }
        .contextMenu {
            if !vm.isOpen && vm.liveActivity != nil {
                Button("Hide Live Activity") { vm.dismissLiveActivity() }
                Divider()
            }
            if !vm.isOpen && vm.miniActivity != nil {
                Button("Show Live Activity") { vm.restoreLiveActivity() }
                Divider()
            }
            Button("Settings…") { vm.openSettings() }
            Divider()
            Button("Quit NotchNest") { NSApp.terminate(nil) }
        }
        .animation(.notch, value: vm.liveActivity)
        .animation(.notch, value: vm.miniActivity)
        .animation(.notch, value: vm.detailHeight)
        .environment(\.colorScheme, .dark)
    }

    /// On the closed notch: the sides of a live activity shrink it (except where they're a button:
    /// mute, Join, back to Claude), the sides of a small one bring it back, anywhere else opens it.
    private func closedTap(at location: CGPoint, width: CGFloat) {
        let flare = NotchViewModel.closedFlare
        let onLeft = location.x < flare + NotchViewModel.wing
        let onRight = location.x > width - flare - NotchViewModel.wing
        if let activity = vm.liveActivity, onLeft || onRight {
            switch activity {
            case .privacy where vm.privacy.micInUse:
                vm.privacy.toggleMute()
            case .event where onRight && vm.calendar.imminentEvent?.meetLink != nil:
                vm.joinImminentEvent()
            case .claudeDone:
                vm.openClaudeHost(vm.claudeDone?.hostApp)
            case .claudeAsk:
                break  // answered with the buttons underneath
            default:
                vm.dismissLiveActivity()
            }
        } else if vm.miniActivity != nil,
                  location.x < flare + NotchViewModel.miniWing || location.x > width - flare - NotchViewModel.miniWing {
            vm.restoreLiveActivity()
        } else {
            vm.open()
        }
    }

    @ViewBuilder private var cards: some View {
        let top = vm.geometry.notchSize.height + 32
        if vm.statusCardShown {
            StatusCard(vm: vm)
                .padding(.top, top)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { vm.statusCardSize = $0 }
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
        } else if let kind = vm.activeUsageCard {
            UsageCard(vm: vm, kind: kind)
                .padding(.top, top)
                .padding(.trailing, 30)
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
        } else if vm.timerCardShown {
            TimerCard(vm: vm)
                .padding(.top, top)
                .padding(.trailing, 46)
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
        }
    }

    @ViewBuilder private var closedContent: some View {
        if let activity = vm.liveActivity {
            LiveActivityView(activity: activity, vm: vm)
                .transition(.opacity)
        } else if let activity = vm.miniActivity {
            MiniActivityView(activity: activity, vm: vm)
                .transition(.opacity)
        }
    }
}

struct OpenNotchView: View {
    let vm: NotchViewModel
    @AppStorage(Prefs.claudeUsageButton) private var claudeUsageButton = true
    @AppStorage(Prefs.geminiUsage) private var geminiEnabled = false
    @AppStorage(Prefs.codexUsage) private var codexEnabled = true

    var body: some View {
        VStack(spacing: 6) {
            // The menu-bar row stays empty; controls sit just below it.
            Color.clear.frame(height: vm.geometry.notchSize.height - 4)
            header.frame(height: 26)
            Group {
                switch vm.tab {
                case .nook: NookView(vm: vm)
                case .tray: TrayView(vm: vm)
                case .tasks: TasksView(tasks: vm.tasks, openSettings: vm.openSettings)
                case .notes: NotesView(requestKeyboard: vm.requestKeyboard, close: vm.close)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 16)
        }
        .overlay(alignment: .bottom) {
            if let request = vm.claudeRequest {
                ClaudeAskBar(request: request, bridge: vm.claude, waiting: vm.claude.pending.count)
                    .padding(.bottom, 2)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let toast = vm.toast {
                ToastView(text: toast).padding(.bottom, 2).transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.2), value: vm.claudeRequest)
    }

    private var header: some View {
        HStack(spacing: 4) {
            TabButton(icon: "house.fill", title: "Nook", selected: vm.tab == .nook) { vm.select(.nook) }
            TabButton(icon: "tray.full.fill", title: "Tray", selected: vm.tab == .tray,
                      badge: vm.tray.items.count) { vm.select(.tray) }
            TabButton(icon: "checklist", title: "Tasks", selected: vm.tab == .tasks) { vm.select(.tasks) }
            TabButton(icon: "note.text", title: "Notes", selected: vm.tab == .notes) { vm.select(.notes) }
            if vm.tab == .tray {
                TrayModeSwitch(vm: vm).padding(.leading, 8).transition(.opacity)
            }
            Spacer()
            if vm.battery.hasBattery { LowPowerModeButton(battery: vm.battery) }
            if claudeUsageButton { UsageIconButton(kind: .claude, claude: vm.claude, vm: vm) }
            if geminiEnabled { UsageIconButton(kind: .gemini, claude: vm.claude, vm: vm) }
            if codexEnabled { UsageIconButton(kind: .codex, claude: vm.claude, vm: vm) }
            TimerButton(vm: vm)
            StatusButton(vm: vm)
            Button(action: vm.openSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
    }
}

/// "Files | Clipboard" — only shown in the header while the Tray tab is open.
struct TrayModeSwitch: View {
    let vm: NotchViewModel

    var body: some View {
        HStack(spacing: 0) {
            segment("Files", .files)
            segment("Clipboard", .clipboard)
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    private func segment(_ title: String, _ mode: TrayMode) -> some View {
        let selected = vm.trayMode == mode
        return Button { withAnimation(.smooth(duration: 0.2)) { vm.trayMode = mode } } label: {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.5))
                .background(Capsule().fill(Color.white.opacity(selected ? 0.16 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Weather and battery in the header; click for the status card.
struct StatusButton: View {
    let vm: NotchViewModel
    @AppStorage(Prefs.weather) private var weatherEnabled = true

    var body: some View {
        Button { vm.toggleStatusCard() } label: {
            HStack(spacing: 8) {
                if vm.keepAwake.isOn {
                    Image(systemName: "cup.and.saucer.fill").font(.system(size: 10)).foregroundStyle(.orange)
                }
                if weatherEnabled, let weather = vm.weather.now {
                    HStack(spacing: 3) {
                        Image(systemName: weather.symbol).symbolRenderingMode(.multicolor).font(.system(size: 11))
                        Text("\(Int(weather.temperature.rounded()))°")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                BatteryBadge(battery: vm.battery)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.white.opacity(vm.statusCardShown ? 0.14 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Weather and system info")
    }
}

private struct LowPowerModeButton: View {
    let battery: BatteryMonitor
    @State private var enabled = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        Button {
            battery.setLowPowerMode(!ProcessInfo.processInfo.isLowPowerModeEnabled)
        } label: {
            Image(systemName: enabled ? "leaf.fill" : "leaf")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(enabled ? Color.yellow : Color.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.yellow.opacity(enabled ? 0.15 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(battery.changingPowerMode)
        .help(enabled ? "Turn Low Power Mode Off" : "Turn Low Power Mode On")
        .accessibilityLabel("Low Power Mode")
        .accessibilityValue(enabled ? "On" : "Off")
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in refresh() }
        .onChange(of: battery.changingPowerMode) { _, changing in
            if !changing { refresh() }
        }
    }

    private func refresh() {
        enabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}

struct StatusCard: View {
    let vm: NotchViewModel
    @AppStorage(Prefs.weather) private var weatherEnabled = true

    var body: some View {
        let stats = vm.stats
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            KeepAwakeRow(keepAwake: vm.keepAwake)
            Divider().overlay(Color.white.opacity(0.08))
            if weatherEnabled {
                if let weather = vm.weather.now {
                    row(weather.symbol, multicolor: true,
                        title: "\(Int(weather.temperature.rounded()))° · \(weather.summary)",
                        detail: (weather.place.isEmpty ? "" : "\(weather.place) · ")
                            + "H \(Int(weather.high.rounded()))°  L \(Int(weather.low.rounded()))°")
                } else if let problem = vm.weather.problem {
                    row("location.slash", title: "Weather", detail: problem)
                }
            }
            row(vm.battery.isCharging ? "battery.100.bolt" : "battery.75",
                title: "Battery \(vm.battery.percent)%" + (vm.battery.isCharging ? " · charging" : ""),
                detail: [stats.batteryHealth.map { "Health \($0)%" }, stats.batteryCondition,
                         stats.cycleCount.map { "\($0) cycles" }].compactMap { $0 }.joined(separator: " · "))
            if let snapshot = stats.snapshot {
                row("cpu", title: "CPU " + (snapshot.cpu.map { "\(Int(($0 * 100).rounded()))%" } ?? "…"),
                    detail: "Memory \(Self.memory(snapshot.memoryUsed)) of \(Self.memory(snapshot.memoryTotal))")
                row("arrow.up.arrow.down", title: "↓ \(SystemSnapshot.rate(snapshot.download))",
                    detail: "↑ \(SystemSnapshot.rate(snapshot.upload))")
            }
            ForEach(vm.bluetoothDevices.prefix(3)) { device in
                row(device.symbol, title: "\(device.name) \(device.level)%", detail: "")
                    .foregroundStyle(device.level <= 20 ? Color.red : Color.primary)
            }
        }
        .padding(12)
        .frame(width: 236, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(shape.fill(Color(white: 0.11)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
    }

    private func row(_ icon: String, multicolor: Bool = false, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .symbolRenderingMode(multicolor ? .multicolor : .monochrome)
                .font(.system(size: 12))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 11, weight: .semibold))
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private static func memory(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}

/// Keep Awake, at the top of the status card so it's always reachable. Two kinds: keep the screen
/// on while you work, or keep the Mac running with the lid shut.
struct KeepAwakeRow: View {
    let keepAwake: KeepAwake
    @State private var mode: KeepAwake.Mode = .screen

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: keepAwake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 12))
                        .foregroundStyle(keepAwake.isOn ? Color.orange : Color.primary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keep Awake").font(.system(size: 11, weight: .semibold))
                        Text(detail(at: context.date))
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 5) {
                    ForEach([KeepAwake.Mode.screen, .lidClosed], id: \.rawValue) { option in
                        chip(option.title, filled: chosen == option) { pick(option) }
                    }
                }
                .padding(.leading, 24)
                HStack(spacing: 5) {
                    if keepAwake.isOn {
                        chip("Turn off", filled: true) { keepAwake.off() }
                        if keepAwake.until != nil { chip("+1h") { keepAwake.on(minutes: 60, mode: chosen) } }
                    } else {
                        chip("15m") { keepAwake.on(minutes: 15, mode: chosen) }
                        chip("1h") { keepAwake.on(minutes: 60, mode: chosen) }
                        chip("4h") { keepAwake.on(minutes: 240, mode: chosen) }
                        chip("Until I turn it off", filled: true) { keepAwake.on(minutes: nil, mode: chosen) }
                    }
                }
                .padding(.leading, 24)
            }
            .onAppear { mode = keepAwake.mode }
        }
    }

    /// While it's running, the mode in use; otherwise the one you've picked for next time.
    private var chosen: KeepAwake.Mode { keepAwake.isOn ? keepAwake.mode : mode }

    private func pick(_ option: KeepAwake.Mode) {
        mode = option
        // Switching while it's running moves the running session over.
        if keepAwake.isOn, keepAwake.mode != option {
            let minutes = keepAwake.remaining().map { Int($0 / 60) + 1 }
            keepAwake.on(minutes: minutes, mode: option)
        }
    }

    private func detail(at now: Date) -> String {
        guard keepAwake.isOn else {
            return chosen == .lidClosed
                ? "Keeps running with the lid shut (asks for your password)"
                : "Stops the screen from sleeping"
        }
        let what = keepAwake.mode == .lidClosed ? "Lid closed" : "Screen on"
        guard let left = keepAwake.remaining(at: now), let until = keepAwake.until else {
            return "\(what) · until you turn it off"
        }
        let minutes = Int(left / 60) + 1
        return "\(what) · \(minutes < 60 ? "\(minutes) min" : "\(minutes / 60)h \(minutes % 60)m") left, until \(until.formatted(date: .omitted, time: .shortened))"
    }

    private func chip(_ title: String, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .foregroundStyle(filled ? Color.black : Color.white)
                .background(Capsule().fill(filled ? Color.orange : Color.white.opacity(0.14)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color(white: 0.22)))
    }
}

/// Compact content either side of the physical notch while it's closed, plus the lyric line.
struct LiveActivityView: View {
    let activity: LiveActivity
    let vm: NotchViewModel
    @AppStorage(Prefs.lyrics) private var lyricsEnabled = true

    var body: some View {
        let height = vm.geometry.notchSize.height
        let side = NotchViewModel.wing - 8
        let wantsLyrics = activity == .music && lyricsEnabled
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                leading.frame(width: side, height: height, alignment: .leading)
                Spacer(minLength: vm.geometry.notchSize.width)
                trailing.frame(width: side, height: height, alignment: .trailing)
            }
            detailRow.transition(.opacity)
        }
        .padding(.horizontal, NotchViewModel.closedFlare + 8)
        .task(id: "\(vm.media.trackIdentity)|\(wantsLyrics)") {
            if wantsLyrics {
                vm.lyrics.load(title: vm.media.title, artist: vm.media.artist, duration: vm.media.duration)
            }
        }
    }

    /// The row under the notch (see `NotchViewModel.detailHeight`).
    @ViewBuilder private var detailRow: some View {
        switch activity {
        case .music where vm.showsLyrics:
            LyricLineView(lyrics: vm.lyrics, media: vm.media)
                .frame(height: NotchViewModel.lyricsHeight - 4)
                .contentShape(Rectangle())
                .onTapGesture { vm.open() }
        case .claudeAsk:
            if let request = vm.claudeRequest {
                ClaudeAskRow(request: request, bridge: vm.claude).frame(height: 32)
            }
        case .download:
            if let notice = vm.downloadNotice { DownloadRow(notice: notice, vm: vm).frame(height: 22) }
        case .claudeDone:
            if let done = vm.claudeDone {
                Text(done.message.isEmpty ? "Finished its turn" : done.message)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 22)
                    .contentShape(Rectangle())
                    .onTapGesture { vm.openClaudeHost(done.hostApp) }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var leading: some View {
        switch activity {
        case .music:
            ArtworkView(media: vm.media, size: 22, corner: 6)
        case .timer:
            Image(systemName: vm.timer.isPaused ? "pause.circle.fill" : "timer")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(vm.timer.tint)
        case .timerDone:
            HStack(spacing: 4) {
                Image(systemName: "bell.fill").font(.system(size: 11, weight: .bold))
                Text(vm.timerAlert?.title ?? "Time's up").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.orange)
            .fixedSize()
        case .privacy:
            HStack(spacing: 5) {
                if vm.privacy.cameraInUse {
                    Image(systemName: "video.fill").font(.system(size: 11)).foregroundStyle(.green)
                }
                if vm.privacy.micInUse {
                    Image(systemName: "mic.fill").font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
        case .download:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 15)).foregroundStyle(.blue)
        case .claudeAsk, .claudeDone:
            HStack(spacing: 4) {
                Image(systemName: "sparkle").font(.system(size: 11, weight: .bold))
                Text(activity == .claudeAsk ? "Claude" : "Done").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.claude)
            .fixedSize()
        case .charging:
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill").font(.system(size: 11, weight: .bold))
                Text("Charging").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.green)
            .fixedSize()
        case .headphones:
            Image(systemName: vm.headphones?.symbol ?? "headphones")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
        case .event:
            Image(systemName: "calendar").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(vm.calendar.imminentEvent?.color ?? .blue)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch activity {
        case .music:
            if vm.timerBesideMusic {
                TimerText(timer: vm.timer)
            } else {
                WaveformView(color: vm.media.accent, playing: vm.media.isPlaying).frame(width: 20, height: 14)
            }
        case .timer:
            TimerText(timer: vm.timer)
        case .timerDone:
            Text(vm.timerAlert?.detail ?? "")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        case .privacy:
            if vm.privacy.micInUse {
                HStack(spacing: 3) {
                    Image(systemName: vm.privacy.micMuted ? "mic.slash.fill" : "mic.fill").font(.system(size: 11))
                    Text(vm.privacy.micMuted ? "Muted" : "Mute").font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(vm.privacy.micMuted ? Color.red : Color.white.opacity(0.8))
                .fixedSize()
                .help(vm.privacy.micMuted ? "Click to unmute your microphone" : "Click to mute your microphone")
            } else {
                Text("Camera on").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).fixedSize()
            }
        case .download:
            if let notice = vm.downloadNotice { FileIcon(url: notice.url, size: 20) }
        case .claudeAsk:
            Text(vm.claude.pending.count > 1 ? "\(vm.claude.pending.count) waiting" : (vm.claudeRequest?.project ?? ""))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .claudeDone:
            Text(vm.claudeDone?.project ?? "")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .charging:
            HStack(spacing: 4) {
                Text("\(vm.battery.percent)%").font(.system(size: 11, weight: .semibold).monospacedDigit())
                Image(systemName: "battery.100.bolt").font(.system(size: 14))
            }
            .foregroundStyle(.green)
            .fixedSize()
        case .headphones:
            if let battery = vm.headphones?.battery {
                HStack(spacing: 3) {
                    Text("\(battery)%").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    Image(systemName: battery <= 20 ? "battery.25" : "battery.100").font(.system(size: 13))
                }
                .foregroundStyle(battery <= 20 ? Color.red : Color.green)
                .fixedSize()
            } else {
                Text("Connected").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).fixedSize()
            }
        case .event:
            HStack(spacing: 5) {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(vm.calendar.imminentEvent.map { countdown(to: $0.start, now: context.date) } ?? "")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(vm.calendar.imminentEvent?.color ?? .blue)
                }
                if vm.calendar.imminentEvent?.meetLink != nil {
                    Text("Join")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.green))
                        .help("Join the video call")
                }
            }
            .fixedSize()
        }
    }

    private func countdown(to start: Date, now: Date) -> String {
        let minutes = Int(ceil(start.timeIntervalSince(now) / 60))
        return minutes <= 0 ? "now" : "\(minutes)m"
    }
}

/// The current line of a song's lyrics, sliding up as the song moves on.
struct LyricLineView: View {
    let lyrics: LyricsService
    let media: MediaController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { context in
            let index = lyrics.index(at: media.elapsed(at: context.date))
            let line = index.map { lyrics.lines[$0].text } ?? ""
            ZStack {
                Text(line.isEmpty ? "♪" : line)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
                    .id(index ?? -1)
                    .transition(.push(from: .bottom))
            }
            .animation(.smooth(duration: 0.35), value: index)
            .clipped()
        }
    }
}

/// A tucked-away live activity: tiny artwork and waveform (or a dot) hugging the notch.
struct MiniActivityView: View {
    let activity: LiveActivity
    let vm: NotchViewModel

    var body: some View {
        let height = vm.geometry.notchSize.height
        HStack(spacing: 0) {
            leading.frame(width: NotchViewModel.miniWing - 4, height: height)
            Spacer(minLength: vm.geometry.notchSize.width)
            trailing.frame(width: NotchViewModel.miniWing - 4, height: height)
        }
        .padding(.horizontal, NotchViewModel.closedFlare + 2)
        .help("Click or swipe to bring it back")
    }

    @ViewBuilder private var leading: some View {
        switch activity {
        case .music:
            ArtworkView(media: vm.media, size: 14, corner: 4)
        case .privacy:
            Circle().fill(vm.privacy.micInUse ? Color.orange : Color.green).frame(width: 6, height: 6)
        case .timer:
            Image(systemName: "timer").font(.system(size: 9, weight: .semibold)).foregroundStyle(vm.timer.tint)
        default:
            Circle().fill(vm.calendar.imminentEvent?.color ?? .blue).frame(width: 6, height: 6)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch activity {
        case .music:
            WaveformView(color: vm.media.accent, playing: vm.media.isPlaying, barWidth: 2, barHeight: 9)
                .frame(width: 14, height: 10)
        case .privacy:
            Image(systemName: vm.privacy.micMuted ? "mic.slash.fill" : (vm.privacy.micInUse ? "mic.fill" : "video.fill"))
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(vm.privacy.micMuted ? Color.red : (vm.privacy.micInUse ? Color.orange : Color.green))
        case .timer:
            Circle().fill(vm.timer.tint).frame(width: 5, height: 5)
        default:
            Image(systemName: "calendar").font(.system(size: 9, weight: .semibold))
                .foregroundStyle(vm.calendar.imminentEvent?.color ?? .blue)
        }
    }
}

struct TabButton: View {
    let icon: String
    let title: String
    let selected: Bool
    var badge = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .semibold))
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 4)
                        .background(Capsule().fill(Color.white.opacity(0.2)))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.5))
            .background(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ArtworkView: View {
    let media: MediaController
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        Group {
            if let art = media.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
            } else if let icon = media.appIcon {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .semibold))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

struct WaveformView: View {
    let color: Color
    let playing: Bool
    var barWidth: CGFloat = 3
    var barHeight: CGFloat = 14

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !playing)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: barWidth * 0.7) {
                ForEach(0..<4, id: \.self) { i in
                    let phase = t * (3.1 + Double(i) * 0.9) + Double(i) * 1.7
                    let level = playing ? 0.3 + 0.7 * abs(sin(phase) * cos(phase * 0.37 + Double(i))) : 0.2
                    Capsule().fill(color).frame(width: barWidth, height: max(barWidth, barHeight * level))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

struct BatteryBadge: View {
    let battery: BatteryMonitor

    var body: some View {
        if battery.hasBattery {
            HStack(spacing: 4) {
                Text("\(battery.percent)%")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(battery.pluggedIn ? Color.green : (battery.percent <= 20 ? Color.red : Color.white))
            }
        }
    }

    private var symbol: String {
        if battery.isCharging { return "battery.100.bolt" }
        switch battery.percent {
        case 88...: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 13..<38: return "battery.25"
        default: return "battery.0"
        }
    }
}
