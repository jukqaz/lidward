import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, awake, safety, status

    var title: String {
        switch self {
        case .general: tr("일반", "General")
        case .awake: PanelView.keep()
        case .safety: tr("보호", "Safety")
        case .status: tr("상태", "Status")
        }
    }
    var icon: NSImage? {
        switch self {
        case .general: NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        case .awake: Self.lighthouse
        case .safety: NSImage(systemSymbolName: "shield", accessibilityDescription: nil)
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
            menu(tr("업데이트", "Updates"), option(\.updates), UpdateMode.allCases, \.title)
        }
        .disabled(!state.updateReady || state.updateBusy || state.busy)
        Section {
            toggle(
                tr("로그인 시 실행", "Open at login"),
                Binding(get: { state.login }, set: { _ in model.perform(.login) }))
            toggle(
                tr("메뉴 막대에 켜 둘 시간 표시", "Show how long in the menu bar"), option(\.countdown),
                note: tr("남은 시간, 무제한은 ∞, 전원 연결 동안은 플러그", "The time left, ∞ for no limit, a plug while plugged in"))
            menu(
                tr("알림", "Notifications"), option(\.notices), NoticeLevel.allCases, note: noticeNote, \.title)
            if !state.noticesAllowed, state.options.notices != .never {
                refused(tr("macOS가 Lidward 알림을 막고 있습니다", "macOS blocks notifications from Lidward"), .notices)
            }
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

    private var noticeNote: String? {
        let important = tr(
            "중지, 꺼지기 5분 전, 닫은 채 발열, 무제한 8시간째",
            "Pauses, 5 minutes before it ends, heat while closed, on for 8 hours")
        switch state.options.notices {
        case .never: return nil
        case .important: return important
        case .all: return important + tr(", 켜짐·꺼짐", ", on and off")
        }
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
                note: tr(
                    "전원이 끊기면 20초 뒤 꺼집니다. 직접 켜거나 끈 것이 우선입니다.",
                    "Off 20 seconds after unplugging. Your own choice comes first.")
            )
            .disabled(!state.canChoose)
            menu(tr("켜 둘 시간이 끝나면", "When the time is up"), option(\.ending), Ending.allCases, note: endingNote, \.title)
        }
        Section {
            menu(
                tr("덮개를 닫으면", "When the lid closes"), chosen(\.lid), LidAction.allCases,
                note: state.status.choice.awakeClosed
                    ? tr("켜 두는 동안 화면 밝기는 0%입니다.", "Keeps the screen at 0% brightness.") : nil, \.title)
            if state.status.choice.lid == .lock, let answer = state.screenLock, answer != .atOnce {
                refused(
                    answer == .later
                        ? tr("지금은 암호를 바로 묻지 않습니다", "Your Mac doesn’t ask right away")
                        : tr("암호를 바로 묻는지 확인하지 못했습니다", "Couldn’t check if your Mac asks right away"),
                    note: tr("macOS 잠금 화면 설정에서 ‘즉시’를 고르세요.", "Choose “Immediately” in Lock Screen settings."),
                    .lock)
            }
        }
        .disabled(!state.canChoose)
        Section {
            menu(
                tr("안 쓸 때 화면", "When idle, the screen should"), idle,
                [.on] + (state.canDim ? Options.delays.map(Idle.dim) : []) + [.system], note: state.screenNote, \.title)
            if state.canDim, case .dim = idle.wrappedValue {
                PercentSlider(
                    title: tr("최소 밝기", "Minimum brightness"), value: option(\.idleFloor), range: Options.idleFloors)
            }
        }
        .disabled(!state.canChoose)
    }

    private var endingNote: String? {
        state.options.ending == .nothing
            ? nil : tr("그때 Mac을 쓰고 있으면 하지 않습니다.", "Not if you’re using the Mac at that moment.")
    }

    // MARK: Safety

    @ViewBuilder private var safety: some View {
        Section {
            PercentSlider(
                title: tr("배터리가 부족하면 중지", "Pause when battery is low"), value: chosen(\.floor), range: Choice.floors)
        }
        .disabled(!state.canChoose)
        Section {
            menu(tr("배터리로 쓸 때", "On battery"), chosen(\.closedHours), Choice.hours) {
                $0 == 0 ? LidAction.stay.title : tr("\($0)시간 뒤 중지", "Pause After \($0) hr")
            }
            .disabled(!state.canChoose)
            menu(
                tr("발열", "Heat"), chosen(\.heat), Heat.allCases,
                note: tr(
                    "1분 넘게 이어질 때입니다. 배터리에서는 한 단계 일찍 중지합니다.",
                    "After a minute. One level sooner on battery."), \.title
            )
            .disabled(!state.canChoose)
            toggle(
                tr("끊긴 Wi-Fi 다시 연결", "Reconnect lost Wi-Fi"), option(\.wifi),
                note: tr("3분 넘게 끊기면 Wi-Fi를 껐다 켭니다.", "Turns Wi-Fi off and on after 3 minutes without a connection.")
            )
            .disabled(state.busy)
        } header: {
            Text(tr("덮개를 닫은 동안", "While the lid is closed"))
        }
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        if state.logoutMinutes > 0 {
            Section {
                refused(
                    tr(
                        "\(state.logoutMinutes)분 동안 안 쓰면 macOS가 로그아웃합니다",
                        "macOS logs you out after \(state.logoutMinutes) min"),
                    note: tr(
                        "원격 연결도 끊깁니다. ‘개인정보 보호 및 보안’의 ‘고급’에서 끄세요.",
                        "That ends remote sessions. See Advanced in Privacy & Security."),
                    .logout)
            }
        }
        Section {
            ForEach(state.status.vitals + [state.status.usage].compactMap { $0 }, id: \.title) { reading in
                LabeledContent {
                    Text(reading.full).monospacedDigit().foregroundStyle(reading.alert ? Palette.alert : .secondary)
                } label: {
                    label(Image(systemName: reading.symbol).foregroundStyle(.secondary), reading.title)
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

/// Applies a value once the thumb is let go, in steps of five.
private struct PercentSlider: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    @State private var draft: Double?

    var body: some View {
        let shown = draft ?? Double(value)
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(
                    value: Binding(get: { shown }, set: { draft = ($0 / 5).rounded() * 5 }),
                    in: Double(range.lowerBound)...Double(range.upperBound)
                ) {
                    Text(title)
                } onEditingChanged: { editing in
                    guard !editing, let draft else { return }
                    if Int(draft) != value { value = Int(draft) }
                    self.draft = nil
                }
                .labelsHidden().frame(width: 170)
                .accessibilityValue("\(Int(shown))%")
                Text("\(Int(shown))%").monospacedDigit().frame(width: 38, alignment: .trailing)
            }
        }
    }
}
