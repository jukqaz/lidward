import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, awake, safety, status

    var title: String {
        switch self {
        case .general: tr("일반", "General")
        case .awake: PanelView.keep()
        case .safety: tr("자동 중지", "Auto Pause")
        case .status: tr("상태", "Status")
        }
    }
    var icon: NSImage? {
        switch self {
        case .general: NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        case .awake: Self.lighthouse
        case .safety: NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
        case .status: NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: nil)
        }
    }

    /// With room around it, or the toolbar makes it larger than the symbols.
    private static let lighthouse = {
        let image = NSImage(size: NSSize(width: 30, height: 30), flipped: false) { frame in
            MenuBarIcon.image(.on).draw(in: frame.insetBy(dx: 4, dy: 6))
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// One pane of the settings window: standard grouped forms and controls.
struct SettingsView: View {
    static let width: CGFloat = 480

    let pane: SettingsPane
    @ObservedObject var model: AppState
    private var state: MenuSnapshot { model.state }

    var body: some View {
        Form {
            switch pane {
            case .general: general
            case .awake: awake
            case .safety: safety
            case .status: status
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Rows

    /// A value the service follows.
    private func chosen<V>(_ path: WritableKeyPath<Choice, V>) -> Binding<V> {
        Binding(
            get: { state.status.choice[keyPath: path] },
            set: {
                var choice = state.status.choice
                choice[keyPath: path] = $0
                model.perform(.choose(choice))
            })
    }

    /// A value the app follows.
    private func option<V>(_ path: WritableKeyPath<Options, V>) -> Binding<V> {
        Binding(
            get: { state.options[keyPath: path] },
            set: {
                var options = state.options
                options[keyPath: path] = $0
                model.perform(.set(options))
            })
    }

    private func toggle(_ title: String, _ on: Binding<Bool>, note: String? = nil) -> some View {
        Toggle(isOn: on) {
            Text(title)
            if let note { Text(note) }
        }
    }

    /// A value set elsewhere stays in the menu.
    private func menu<V: Hashable>(
        _ title: String, _ value: Binding<V>, _ values: [V], note: String? = nil, _ name: @escaping (V) -> String
    ) -> some View {
        Picker(selection: value) {
            let kept = values.contains(value.wrappedValue) ? [] : [value.wrappedValue]
            ForEach(values + kept, id: \.self) { Text(name($0)).tag($0) }
        } label: {
            Text(title)
            if let note { Text(note) }
        }
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        Section {
            LabeledContent {
                Button(state.updateTitle) { model.perform(.update) }
            } label: {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable()
                        .frame(width: 44, height: 44).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lidward \(appVersion)").font(.headline)
                        if let note = state.updateNote {
                            Text(note).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            menu(
                tr("업데이트", "Updates"), option(\.updates), UpdateMode.allCases,
                note: state.options.updates == .never ? nil : tr("하루에 한 번 확인합니다.", "Checks once a day."), \.title)
        }
        .disabled(!state.updateReady || state.updateBusy || state.busy)
        Section {
            toggle(
                tr("로그인 시 실행", "Open at login"),
                Binding(get: { state.login }, set: { _ in model.perform(.login) }))
            toggle(
                tr("메뉴 막대에 켜 둘 시간 표시", "Show how long in the menu bar"), option(\.countdown),
                note: tr("남은 시간, 무제한은 ∞, 전원 연결 동안은 플러그", "The time left, ∞ for no limit, a plug while plugged in"))
        }
        .disabled(state.busy)
        Section {
            toggle(tr("자동으로 중지되면", "When it pauses by itself"), option(\.alerts.paused))
            menu(tr("켜 둘 시간이 끝나기 전", "Before the time is up"), option(\.alerts.ending), [0] + Alerts.endings) {
                $0 == 0 ? Self.never() : tr("\($0)분", "\($0) min")
            }
            menu(tr("무제한으로 켜 둔 지", "On without a limit"), option(\.alerts.long), [0] + Alerts.longs) {
                $0 == 0 ? Self.never() : tr("\($0)시간", "After \($0) hr")
            }
            menu(
                tr("닫은 Mac의 배터리 온도", "Battery temperature while closed"), option(\.alerts.heat), [0] + Alerts.heats,
                note: state.options.alerts.heat > 0 ? soonerNote : nil
            ) { $0 == 0 ? Self.never() : Self.degrees(state.status.choice.heat - $0, over: true) }
            if !state.noticesAllowed, state.options.alerts.isOn {
                refused(tr("macOS가 Lidward 알림을 막고 있습니다", "macOS blocks notifications from Lidward"), .notices)
            }
        } header: {
            Text(tr("알림", "Notifications"))
        }
        .disabled(state.busy)
        Section {
            LabeledContent {
                Button(tr("재시동…", "Restart…")) { model.perform(.restart) }.disabled(!state.adminReady || state.busy)
            } label: {
                Text(FileVaultRestart.title())
                Text(FileVaultRestart.effect())
            }
        } footer: {
            Button(tr("Lidward 종료", "Quit Lidward")) { model.perform(.quit) }.disabled(state.busy)
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 6)
        }
    }

    /// Something macOS decides, and the way there.
    private func refused(_ text: String, note: String? = nil, _ pane: SystemPane) -> some View {
        LabeledContent {
            Button(Words.systemSettings) { model.perform(.open(pane)) }
        } label: {
            Text(text).foregroundStyle(Palette.alert)
            if let note { Text(note) }
        }
    }

    private static let never = { tr("안 함", "Never") }

    private static func degrees(_ value: Int, over: Bool = false) -> String {
        over ? tr("\(value)°C 이상", "\(value)°C or More") : "\(value)°C"
    }

    private var soonerNote: String? {
        state.status.choice.heatSooner
            ? tr("배터리로 쓸 때는 \(Choice.sooner)°C 낮습니다.", "\(Choice.sooner)°C less on battery.") : nil
    }

    // MARK: Keep Awake

    private enum Idle: Hashable {
        case on, system
        case dim(Int)
        var title: String {
            switch self {
            case .on: tr("켜 두기", "Stay On")
            case .dim(let m): tr("\(m)분 뒤 어둡게", "Dim After \(m) min")
            case .system: tr("macOS 설정대로 끄기", "Turn Off as in macOS")
            }
        }
    }

    private var idle: Binding<Idle> {
        let minutes = state.options.idleMinutes
        return Binding(
            get: { !state.status.choice.display ? .system : minutes > 0 ? .dim(minutes) : .on },
            set: { next in
                if state.status.choice.display != (next != .system) { chosen(\.display).wrappedValue = next != .system }
                let wanted = if case .dim(let m) = next { m } else { 0 }
                if wanted != minutes { option(\.idleMinutes).wrappedValue = wanted }
            })
    }

    @ViewBuilder private var awake: some View {
        Section {
            toggle(
                tr("전원 연결 시 자동으로 켜기", "Turn on while plugged in"), chosen(\.onPower),
                note: tr("직접 켜거나 끈 것이 우선입니다.", "Turning it on or off yourself comes first.")
            )
            .disabled(!state.canChoose)
            if state.status.choice.onPower {
                menu(tr("전원이 끊기면", "After unplugging"), chosen(\.powerWait), Choice.powerWaits) {
                    $0 == 0
                        ? tr("바로 끄기", "Turn Off at Once")
                        : tr("\(Self.time($0)) 뒤 끄기", "Turn Off After \(Self.time($0))")
                }
                .disabled(!state.canChoose)
            }
            menu(tr("켜 둘 시간이 끝나면", "When the time is up"), option(\.ending), Ending.allCases, note: endingNote, \.title)
        }
        Section {
            menu(
                tr("덮개를 닫으면", "When the lid closes"), chosen(\.lid), LidAction.allCases,
                note: state.status.choice.awakeClosed
                    ? tr("켜 두는 동안 화면 밝기는 0%입니다.", "Keeps the screen at 0% brightness.") : nil, \.title
            )
            .disabled(!state.canChoose)
            if state.status.choice.lid == .lock, let answer = state.screenLock, answer != .atOnce {
                refused(
                    answer == .later
                        ? tr("macOS가 암호를 즉시 요구하지 않습니다", "macOS doesn’t ask for the password immediately")
                        : tr("암호를 즉시 요구하는지 확인하지 못했습니다", "Couldn’t check if macOS asks immediately"),
                    note: tr("macOS 잠금 화면 설정에서 ‘즉시’를 고르세요.", "Choose “Immediately” in Lock Screen settings."),
                    .lock)
            }
            if state.status.choice.awakeClosed {
                menu(
                    tr("닫은 채 Wi-Fi가 끊기면", "If Wi-Fi drops while closed"), option(\.wifiMinutes),
                    [0] + Options.wifiDelays,
                    note: state.options.wifiMinutes > 0 ? tr("Wi-Fi를 껐다 켭니다.", "Turns Wi-Fi off and on.") : nil
                ) {
                    $0 == 0
                        ? tr("다시 연결 안 함", "Don’t Reconnect") : tr("\($0)분 뒤 다시 연결", "Reconnect After \($0) min")
                }
                .disabled(state.busy)
            }
        }
        Section {
            menu(
                tr("입력이 없을 때 화면", "Screen without input"), idle,
                [.on] + (state.canDim ? Options.delays.map(Idle.dim) : []) + [.system],
                note: state.screenNote ?? tr("키보드·마우스·트랙패드 입력 기준입니다.", "Keyboard, mouse or trackpad."), \.title)
            if state.canDim, case .dim = idle.wrappedValue {
                NumberSlider(
                    title: tr("최소 밝기", "Minimum brightness"), value: option(\.idleFloor), range: Options.idleFloors,
                    step: 5
                ) { "\($0)%" }
            }
        }
        .disabled(!state.canChoose)
    }

    private var endingNote: String? {
        state.options.ending == .nothing
            ? nil : tr("1분 안에 입력이 있었으면 하지 않습니다.", "Not within a minute of your last input.")
    }

    /// Seconds in the unit people say: “30초”, “1분”.
    private static func time(_ seconds: Int) -> String {
        seconds < 60 ? tr("\(seconds)초", "\(seconds) sec") : tr("\(seconds / 60)분", "\(seconds / 60) min")
    }

    // MARK: Auto Pause

    @ViewBuilder private var safety: some View {
        Section {
            NumberSlider(
                title: tr("중지할 배터리 잔량", "Pause below"), value: chosen(\.floor), range: Choice.floors, step: 5
            ) { "\($0)%" }
            menu(tr("덮개를 닫고 배터리로 쓰면", "Closed on battery"), chosen(\.closedHours), Choice.hours) {
                $0 == 0 ? tr("시간 제한 없음", "No Time Limit") : tr("\($0)시간 뒤 중지", "Pause After \($0) hr")
            }
        } header: {
            Text(tr("배터리", "Battery"))
        }
        .disabled(!state.canChoose)
        Section {
            NumberSlider(
                title: tr("중지할 배터리 온도", "Pause at"), note: temperatureNote, value: chosen(\.heat),
                range: Choice.heats, step: 1
            ) { Self.degrees($0) }
            menu(tr("이 온도가 이어지면", "Once it lasts"), chosen(\.heatSeconds), Choice.heatTimes) {
                tr("\(Self.time($0)) 뒤 중지", "Pause After \(Self.time($0))")
            }
            toggle(
                tr("배터리로 쓸 때 \(Choice.sooner)°C 낮게", "\(Choice.sooner)°C less on battery"), chosen(\.heatSooner),
                note: state.status.choice.heatSooner
                    ? tr(
                        "\(state.status.choice.heat - Choice.sooner)°C에서 중지합니다.",
                        "Pauses at \(state.status.choice.heat - Choice.sooner)°C.") : nil)
        } header: {
            Text(tr("발열 · 덮개를 닫은 동안", "Heat while the lid is closed"))
        } footer: {
            Text(
                tr(
                    "macOS가 과열로 경고하면 이 온도보다 낮아도 중지합니다.",
                    "If macOS itself reports overheating, it pauses below that, too.")
            )
            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!state.canChoose)
    }

    /// What the battery measures, to choose by.
    private var temperatureNote: String? {
        guard let now = state.status.celsius else {
            return tr("배터리 온도를 읽지 못했습니다.", "Couldn’t read the battery’s temperature.")
        }
        let current = tr("지금 \(now)°C", "Now \(now)°C")
        return state.status.celsiusMax.map { current + tr(" · 역대 최고 \($0)°C", " · highest ever \($0)°C") } ?? current
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        if state.logoutMinutes > 0 {
            Section {
                refused(
                    tr(
                        "\(state.logoutMinutes)분 동안 입력이 없으면 macOS가 로그아웃합니다",
                        "macOS logs you out after \(state.logoutMinutes) min"),
                    note: tr(
                        "원격 연결도 끊깁니다. ‘개인정보 보호 및 보안’의 ‘고급’에서 끄세요.",
                        "That ends remote sessions. See Advanced in Privacy & Security."),
                    .logout)
            }
        }
        Section {
            // The rest is in the panel.
            if let usage = state.status.usage {
                LabeledContent {
                    Text(usage.full).monospacedDigit()
                } label: {
                    label(Image(systemName: usage.symbol).foregroundStyle(.secondary), usage.title)
                }
            }
            LabeledContent {
                otherApps
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "macwindow.on.rectangle").foregroundStyle(.secondary).frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("절전 방지 중인 다른 앱", "Other apps keeping it awake"))
                        Text(tr("덮개가 열려 있을 때만 유효합니다.", "Only while the lid is open."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section {
            activity
        } header: {
            Text(tr("최근 기록", "Recent activity"))
        }
    }

    /// Asked for only while this pane is open; the first answer takes a moment.
    @ViewBuilder private var otherApps: some View {
        if let others = state.others, !others.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(others, id: \.self) { path in
                    HStack(spacing: 6) {
                        Text(OtherApps.name(path)).lineLimit(1)
                        if path.hasSuffix(".app") {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(
                                width: 18, height: 18)
                        } else {
                            Image(systemName: "terminal").frame(width: 18, height: 18)
                        }
                    }
                }
            }
        } else {
            empty(state.others == nil ? Self.unknown() : state.recent == nil ? Words.checking : Self.none())
        }
    }

    @ViewBuilder private var activity: some View {
        if let recent = state.recent, !recent.events.isEmpty {
            ForEach(Array(recent.events.enumerated()), id: \.offset) { _, event in
                LabeledContent {
                    Text(Self.when(event.date)).monospacedDigit()
                } label: {
                    label(event.kind.icon.foregroundStyle(event.kind.color), event.title)
                }
            }
        } else {
            empty(state.recent.map { $0.complete ? Self.none() : Self.unknown() } ?? Words.checking)
        }
    }

    private static let none = { tr("없음", "None") }
    private static let unknown = { tr("알 수 없음", "Unknown") }

    private func empty(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }

    private func label(_ icon: some View, _ title: String) -> some View {
        HStack(spacing: 10) {
            icon.frame(width: 24, height: 24)
            Text(title).lineLimit(1)
        }
    }

    /// “오늘 오후 1:45”.
    static func when(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: Language.korean ? "ko_KR" : "en_US")
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f.string(from: date)
    }
}

extension LogEvent.Kind {
    /// The menu bar's lighthouse for on and off, one symbol for each other kind.
    var icon: Image {
        switch self {
        case .on: Image(nsImage: MenuBarIcon.image(.on))
        case .off: Image(nsImage: MenuBarIcon.image(.off))
        case .paused, .trouble: Image(systemName: Self.symbol(paused: self == .paused))
        case .slept: Image(systemName: "sleep")
        case .woke: Image(systemName: "wake")
        case .updated: Image(systemName: "arrow.down.circle")
        }
    }
    static func symbol(paused: Bool) -> String { paused ? "pause.circle.fill" : "exclamationmark.triangle.fill" }

    var color: Color {
        switch self {
        case .on: Palette.sun
        case .paused, .trouble: Palette.alert
        case .off, .slept, .woke, .updated: .secondary
        }
    }
}

/// Applies a value once the thumb is let go.
private struct NumberSlider: View {
    let title: String
    var note: String?
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Double
    let name: (Int) -> String
    @State private var draft: Double?

    var body: some View {
        let shown = draft ?? Double(value)
        LabeledContent {
            HStack(spacing: 10) {
                Slider(
                    value: Binding(get: { shown }, set: { draft = ($0 / step).rounded() * step }),
                    in: Double(range.lowerBound)...Double(range.upperBound)
                ) {
                    Text(title)
                } onEditingChanged: { editing in
                    guard !editing, let draft else { return }
                    if Int(draft) != value { value = Int(draft) }
                    self.draft = nil
                }
                .labelsHidden().frame(width: 170)
                .accessibilityValue(name(Int(shown)))
                Text(name(Int(shown))).monospacedDigit().frame(width: 38, alignment: .trailing)
            }
        } label: {
            Text(title)
            if let note { Text(note).monospacedDigit() }
        }
    }
}
