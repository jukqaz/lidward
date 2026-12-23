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
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .awake: "sun.max"
        case .safety: "shield"
        case .status: "gauge.with.dots.needle.50percent"
        }
    }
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
            menu(tr("새 버전", "New versions"), option(\.updates), UpdateMode.allCases, \.title)
        }
        .disabled(!state.updateReady || state.updateBusy || state.busy)
        Section {
            toggle(
                tr("로그인 시 실행", "Open at login"),
                Binding(get: { state.login }, set: { _ in model.perform(.login) }))
            toggle(tr("메뉴 막대에 남은 시간 표시", "Show time left in the menu bar"), option(\.countdown))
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
                Text(tr("FileVault 재시동", "Restart with FileVault"))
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
            Button(tr("설정 열기…", "Open Settings…")) { model.perform(.open(pane)) }
        } label: {
            Text(text).foregroundStyle(Palette.alert)
            if let note { Text(note) }
        }
    }

    private var noticeNote: String? {
        let important = tr(
            "중지, 끝나기 5분 전, 덮은 채 발열, 무제한 8시간째",
            "When it pauses, ends in 5 minutes, gets hot while closed, or has been on for 8 hours")
        switch state.options.notices {
        case .never: return nil
        case .important: return important
        case .all: return important + tr(", 켜짐·꺼짐", ", and when it turns on or off")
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
                    "뽑으면 20초 뒤 꺼집니다. 직접 켜거나 끈 것이 우선입니다.",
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
            menu(tr("덮고 배터리로 쓸 때 중지", "Pause when closed on battery"), chosen(\.closedHours), Choice.hours) {
                $0 == 0 ? tr("안 함", "Never") : tr("\($0)시간 후", "After \($0) hr")
            }
        }
        .disabled(!state.canChoose)
        Section {
            menu(
                tr("덮은 채 발열", "Heat while closed"), chosen(\.heat), Heat.allCases,
                note: tr(
                    "1분 넘게 이어질 때입니다. 배터리에서는 한 단계 일찍 중지합니다.",
                    "After a minute. One level sooner on battery."), \.title)
        }
        .disabled(!state.canChoose)
        Section {
            toggle(
                tr("덮었을 때 끊긴 Wi-Fi 다시 연결", "Reconnect Wi-Fi lost while closed"), option(\.wifi),
                note: tr("3분 넘게 끊기면 Wi-Fi를 껐다 켭니다.", "Turns Wi-Fi off and on after 3 minutes without a connection."))
        }
        .disabled(state.busy)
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
                        Text(tr("덮으면 풀립니다.", "Only while the lid is open."))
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
            empty(state.others == nil ? Self.unknown() : state.recent == nil ? Self.checking() : Self.none())
        }
    }

    @ViewBuilder private var activity: some View {
        if let recent = state.recent, !recent.events.isEmpty {
            ForEach(Array(recent.events.enumerated()), id: \.offset) { _, event in
                LabeledContent {
                    Text(Self.when(event.date)).monospacedDigit()
                } label: {
                    label(Image(systemName: event.kind.symbol).foregroundStyle(event.kind.color), event.title)
                }
            }
        } else {
            empty(state.recent.map { $0.complete ? Self.none() : Self.unknown() } ?? Self.checking())
        }
    }

    private static let checking = { tr("확인 중", "Checking") }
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
    var symbol: String {
        switch self {
        case .on: "sun.max.fill"
        case .off: "moon.fill"
        case .paused: "pause.circle.fill"
        case .slept: "powersleep"
        case .woke: "power"
        case .updated: "arrow.down.circle"
        case .trouble: "exclamationmark.triangle.fill"
        }
    }
    var color: Color {
        switch self {
        case .on: Palette.sun
        case .off: Palette.plain
        case .paused, .trouble: Palette.alert
        case .slept, .woke, .updated: .secondary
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
