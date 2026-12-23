import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, triggers, screen, safety, status

    var title: String {
        switch self {
        case .general: tr("일반", "General")
        case .triggers: tr("트리거", "Triggers")
        case .screen: tr("화면", "Screen")
        case .safety: tr("보호", "Safety")
        case .status: tr("상태", "Status")
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .triggers: "bolt"
        case .screen: "sun.max"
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
    /// The trigger in the editor.
    @State private var edited: Trigger?
    private var state: MenuSnapshot { model.state }

    var body: some View {
        Form {
            switch pane {
            case .general: general
            case .triggers: triggers
            case .screen: screen
            case .safety: safety
            case .status: status
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(item: $edited) { TriggerEditor(model: model, draft: $0) }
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
        _ title: String, _ value: Binding<V>, _ values: [V], _ name: @escaping (V) -> String
    ) -> some View {
        Picker(title, selection: value) {
            let kept = values.contains(value.wrappedValue) ? [] : [value.wrappedValue]
            ForEach(values + kept, id: \.self) { Text(name($0)).tag($0) }
        }
    }

    private static func minutes(_ count: Int) -> String { tr("\(count)분", "\(count) min") }
    private static func later(_ count: Int) -> String { tr("\(count)분 후", "\(count) min") }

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
        }
        .disabled(state.busy)
        Section(tr("알림", "Notifications")) {
            toggle(tr("보호 기능으로 중지될 때", "When it pauses for safety"), option(\.notifyPause))
            toggle(tr("끝나기 5분 전", "5 minutes before it ends"), option(\.notifyEnd))
            toggle(tr("켜지고 꺼질 때", "When it turns on or off"), option(\.notifyChange))
            if !state.noticesAllowed, state.options.notifies || state.status.choice.asksForNotice {
                refused(tr("macOS가 Lidward 알림을 막고 있습니다", "macOS blocks notifications from Lidward"), .noticeSettings)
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
    private func refused(_ text: String, note: String? = nil, _ command: MenuCommand) -> some View {
        LabeledContent {
            Button(tr("설정 열기…", "Open Settings…")) { model.perform(command) }
        } label: {
            Text(text).foregroundStyle(Palette.alert)
            if let note { Text(note) }
        }
    }

    // MARK: Triggers

    @ViewBuilder private var triggers: some View {
        Section {
            Toggle(isOn: chosen(\.onPower)) {
                label(
                    Image(systemName: Trigger.Condition.power.symbol).foregroundStyle(.secondary),
                    Trigger.Condition.power.title)
            }
            ForEach(state.options.triggers) { trigger in
                HStack(spacing: 10) {
                    Image(systemName: trigger.symbol).foregroundStyle(.secondary).frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trigger.title).lineLimit(1)
                        if let summary = trigger.summary {
                            Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Button(tr("\(trigger.title) 편집", "Edit \(trigger.title)"), systemImage: "info.circle") {
                        edited = trigger
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).imageScale(.large).help(tr("편집", "Edit"))
                    Toggle(trigger.title, isOn: on(trigger))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
            }
        } header: {
            Text(tr("하나라도 걸리면 켜짐", "Any of these turns it on"))
        } footer: {
            HStack(alignment: .top, spacing: 12) {
                note(
                    state.options.watches
                        ? tr(
                            "전원 연결 외에는 Lidward가 실행 중일 때만 걸립니다.",
                            "Except for power, triggers need Lidward to be open.")
                            + (state.login ? "" : tr(" ‘로그인 시 실행’도 켜 두세요.", " Turn on “Open at login”, too."))
                        : tr("수동으로 켠 동안에는 수동이 우선합니다.", "Manual always comes first."))
                add
            }
            .padding(.top, 2)
        }
        .disabled(!state.canChoose)
        Section {
            menu(tr("트리거가 풀리면", "When a trigger ends"), chosen(\.linger), Choice.lingers) {
                let time = DaemonStatus.span($0)
                return $0 == 0 ? tr("바로 해제", "Turn off at once") : tr("\(time) 뒤 해제", "Turn off after \(time)")
            }
        }
        .disabled(!state.canChoose)
    }

    private func on(_ trigger: Trigger) -> Binding<Bool> {
        Binding(
            get: { trigger.on },
            set: { on in
                var options = state.options
                for i in options.triggers.indices where options.triggers[i].id == trigger.id {
                    options.triggers[i].on = on
                }
                model.perform(.set(options))
            })
    }

    /// A new trigger, or a preset that was deleted.
    private var add: some View {
        let missing = Trigger.presets.filter { p in !state.options.triggers.contains { $0.id == p.id } }
        return Menu(tr("추가", "Add")) {
            ForEach(missing) { preset in
                Button(preset.title, systemImage: preset.symbol) {
                    var options = state.options
                    options.triggers.append(preset)
                    model.perform(.set(options))
                }
            }
            if !missing.isEmpty { Divider() }
            Button(tr("새 트리거…", "New Trigger…"), systemImage: "plus") { edited = Trigger(on: true) }
        }
        .fixedSize()
        .disabled(state.options.triggers.count >= Trigger.most)
    }

    // MARK: Screen

    private enum Idle: CaseIterable {
        case on, dim, system
        var title: String {
            switch self {
            case .on: tr("켜 두기", "Stay On")
            case .dim: tr("어둡게", "Dim")
            case .system: tr("macOS 설정대로 끄기", "Turn Off as in macOS")
            }
        }
    }

    private var idle: Binding<Idle> {
        Binding(
            get: { !state.status.choice.display ? .system : state.options.idleMinutes > 0 ? .dim : .on },
            set: { next in
                if state.status.choice.display != (next != .system) { chosen(\.display).wrappedValue = next != .system }
                let minutes = next == .dim ? 5 : 0
                if (state.options.idleMinutes > 0) != (minutes > 0) { option(\.idleMinutes).wrappedValue = minutes }
            })
    }

    @ViewBuilder private var screen: some View {
        Section {
            menu(tr("안 쓸 때 화면", "When idle, the screen should"), idle, Idle.allCases, \.title)
            if idle.wrappedValue == .dim {
                menu(tr("어두워질 때까지", "Dim after"), option(\.idleMinutes), Options.delays, Self.minutes)
                PercentSlider(
                    title: tr("최소 밝기", "Minimum brightness"), value: option(\.idleFloor), range: Options.idleFloors)
            }
        } footer: {
            note(
                state.screenNote
                    ?? (idle.wrappedValue == .system
                        ? tr("화면이 꺼지면 macOS 설정에 따라 잠깁니다.", "macOS may lock when the screen turns off.")
                        : tr(
                            "절전 방지가 켜진 동안 씁니다. 덮으면 0%, 열면 원래 밝기가 됩니다.",
                            "Used while Lidward is on. The screen goes to 0% when closed and back when opened.")))
        }
        .disabled(!state.canDim || !state.canChoose)
        Section {
            toggle(
                tr("덮개를 열면 화면 잠금", "Lock when the lid opens"), chosen(\.lockOnOpen),
                note: tr("덮은 동안 켜져 있던 Mac을 열면 암호를 묻습니다.", "Asks for the password if the Mac stayed on while closed.")
            )
            if state.status.choice.lockOnOpen {
                menu(tr("잠그는 때", "Lock"), chosen(\.lockAfter), Choice.lockAfters) {
                    let time = DaemonStatus.span($0)
                    return $0 == 0
                        ? tr("열 때마다", "Every time") : tr("\(time) 넘게 덮었을 때", "After \(time) closed")
                }
                if let answer = state.screenLock, answer != .atOnce {
                    refused(
                        answer == .later
                            ? tr("지금은 암호를 바로 묻지 않습니다", "Your Mac doesn’t ask right away")
                            : tr("암호를 바로 묻는지 확인하지 못했습니다", "Couldn’t check if your Mac asks right away"),
                        note: tr("macOS 잠금 화면 설정에서 ‘즉시’를 고르세요.", "Choose “Immediately” in Lock Screen settings."),
                        .lockSettings)
                }
            }
        }
        .disabled(!state.canChoose)
    }

    // MARK: Safety

    @ViewBuilder private var safety: some View {
        Section(tr("배터리", "Battery")) {
            PercentSlider(title: tr("부족하면 중지", "Pause when low"), value: chosen(\.floor), range: Choice.floors)
            menu(tr("덮고 배터리로 쓸 때 중지", "Pause when closed on battery"), chosen(\.closedHours), Choice.hours) {
                $0 == 0 ? tr("안 함", "Never") : tr("\($0)시간 후", "After \($0) hr")
            }
        }
        .disabled(!state.canChoose)
        Section {
            let warm = state.status.choice.heatWarm
            menu(tr("따뜻할 때", "Warm"), chosen(\.heatWarm), Heat.allCases, \.title)
            menu(
                tr("뜨거울 때", "Hot"),
                Binding(get: { max(warm, state.status.choice.heatHot) }, set: { chosen(\.heatHot).wrappedValue = $0 }),
                Heat.allCases.filter { $0 >= warm }, \.title)
            LabeledContent(tr("과열될 때", "Too hot"), value: tr("항상 중지", "Always Pause"))
            menu(tr("이어지는 시간", "If it lasts"), chosen(\.heatAfter), Choice.heatAfters) {
                let time = DaemonStatus.span($0)
                return tr("\(time) 이상", time)
            }
            toggle(
                tr("배터리에서는 한 단계 일찍", "One level sooner on battery"), chosen(\.heatEarly),
                note: tr("가방 속에서는 열이 잘 빠지지 않습니다.", "Heat builds up in a bag."))
        } header: {
            Text(tr("덮은 채 발열", "Heat while closed"))
        } footer: {
            note(tr("중지되어도 고른 설정은 바뀌지 않습니다.", "A pause never changes your choice."))
        }
        .disabled(!state.canChoose)
        Section {
            toggle(
                tr("끊긴 Wi-Fi 다시 연결", "Reconnect lost Wi-Fi"), option(\.wifi),
                note: tr("켜져 있는 동안 Wi-Fi를 껐다 켭니다.", "Turns Wi-Fi off and on while Lidward is on."))
            if state.options.wifi {
                menu(tr("끊긴 지", "Lost for"), option(\.wifiAfter), Options.wifiAfters, Self.later)
                menu(tr("안 되면 다시", "Try again after"), option(\.wifiAgain), Options.wifiAgains, Self.later)
                toggle(tr("덮었을 때만", "Only while closed"), option(\.wifiClosedOnly))
            }
        }
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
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

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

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
