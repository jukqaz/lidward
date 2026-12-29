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
    var icon: NSImage {
        let (drawing, margin): (Drawing, CGFloat) =
            switch self {
            case .general: (Icon.gear.drawing, 2)
            case .awake: (MenuBarIcon.drawing(.on), 3)
            case .safety: (Icon.pause.drawing, 2)
            case .status: (Icon.gauge.drawing, 2)
            }
        return drawing.image(x: -margin, y: -margin, width: 24, height: 24)
    }
}

struct SettingsView: View {
    static let width: CGFloat = 480

    let pane: SettingsPane
    @ObservedObject var model: AppState
    private var state: MenuSnapshot { model.state }

    var body: some View {
        Form {
            Group {
                switch pane {
                case .general: general
                case .awake: awake
                case .safety: safety
                case .status: status
                }
            }
            .listRowBackground(Palette.group)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, -8)
    }

    private static func heading(_ text: String) -> some View { Text(text).padding(.top, -10) }

    private func chosen<V>(_ path: WritableKeyPath<Choice, V>) -> Binding<V> {
        Binding(
            get: { state.status.choice[keyPath: path] },
            set: {
                var choice = state.status.choice
                choice[keyPath: path] = $0
                model.perform(.choose(choice))
            })
    }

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
        .tint(Palette.on)
    }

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
        .padding(.trailing, -3.5).padding(.vertical, -1.5)
    }

    @ViewBuilder private var general: some View {
        Section {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable()
                    .frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lidward \(appVersion)").font(.headline)
                    if let note = state.updateNote {
                        Text(note).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if state.updateBusy {
                        ProgressView(value: state.updatePercent.map(Double.init), total: 100)
                            .progressViewStyle(.linear).controlSize(.small).tint(Palette.on)
                            .id(state.updatePercent == nil)
                            .accessibilityLabel(state.updateNote ?? Words.checking)
                    }
                }
                if !state.updateBusy {
                    Spacer()
                    Button(state.updateTitle) { model.perform(.update) }
                }
            }
            menu(
                tr("업데이트", "Updates"), option(\.updates), UpdateMode.allCases,
                note: state.options.updates == .never ? nil : tr("하루에 한 번 확인", "Checks once a day"), \.title)
        }
        .disabled(!state.updateReady || state.updateBusy || state.busy)
        Section {
            toggle(
                tr("로그인 시 실행", "Open at login"),
                Binding(get: { state.login }, set: { model.perform(.login($0)) }))
            toggle(tr("메뉴 막대에 남은 시간 표시", "Show the time left in the menu bar"), option(\.countdown))
        }
        .disabled(state.busy)
        Section {
            toggle(tr("자동으로 중지되면", "When it pauses by itself"), option(\.alerts.paused))
            menu(
                tr("시간이 끝나기 전", "Before the time is up"), option(\.alerts.ending), [0] + Alerts.endings,
                note: tr("켜 둘 시간, 덮개를 닫고 배터리로 쓰는 시간", "The time you chose, or closed on battery")
            ) { $0 == 0 ? Self.never() : tr("\($0)분", "\($0) min") }
            menu(
                tr("닫은 Mac의 배터리 온도", "Battery temperature while closed"), option(\.alerts.heat), [0] + Alerts.heats,
                note: state.options.alerts.heat > 0
                    ? tr("배터리로 쓸 때는 \(Choice.sooner)°C 낮음", "\(Choice.sooner)°C less on battery") : nil
            ) { $0 == 0 ? Self.never() : Self.degrees(state.status.choice.heat - $0, over: true) }
            if !state.noticesAllowed, state.options.alerts.isOn {
                refused(tr("macOS가 Lidward 알림을 막고 있습니다", "macOS blocks notifications from Lidward"), .notices)
            }
        } header: {
            Self.heading(tr("알림", "Notifications"))
        } footer: {
            Button(tr("Lidward 종료", "Quit Lidward")) { model.perform(.quit) }
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 6)
        }
        .disabled(state.busy)
    }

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

    @ViewBuilder private var service: some View {
        if let step = state.serviceStep {
            Section {
                LabeledContent {
                    if state.installing {
                        Working(step.note)
                    } else {
                        Button(step.title) { model.perform(.service) }.disabled(!step.enabled)
                    }
                } label: {
                    Text(state.headline).foregroundStyle(state.installing ? .primary : Palette.alert)
                    Text(step.note)
                }
            }
        }
    }

    @ViewBuilder private var awake: some View {
        service
        Section {
            toggle(
                tr("전원 연결 시 자동으로 켜기", "Turn on while plugged in"), chosen(\.onPower),
                note: tr("직접 켜거나 끈 것이 우선", "Turning it on or off yourself comes first")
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
                note: state.status.choice.awakeClosed && state.brightnessAvailable
                    ? tr("켜 두는 동안 화면 밝기 0%", "Keeps the screen at 0% brightness") : nil, \.title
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
                    note: state.options.wifiMinutes > 0 ? tr("Wi-Fi를 껐다 켬", "Turns Wi-Fi off and on") : nil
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
                note: state.screenNote ?? tr("키보드·마우스·트랙패드 입력 기준", "Keyboard, mouse or trackpad"), \.title)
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
            ? nil : tr("1분 안에 입력이 있었으면 하지 않음", "Not within a minute of your last input")
    }

    private static func time(_ seconds: Int) -> String {
        seconds % 60 > 0 ? tr("\(seconds)초", "\(seconds) sec") : tr("\(seconds / 60)분", "\(seconds / 60) min")
    }

    @ViewBuilder private var safety: some View {
        service
        Section {
            NumberSlider(
                title: tr("중지할 배터리 잔량", "Pause below"), value: chosen(\.floor), range: Choice.floors, step: 5
            ) { "\($0)%" }
            menu(
                tr("덮개를 닫고 배터리로 쓰면", "Closed on battery"), chosen(\.closedHours), Choice.hours,
                note: tr("외장 화면을 써도 적용", "Even with an external display")
            ) { $0 == 0 ? tr("시간 제한 없음", "No Time Limit") : tr("\($0)시간 뒤 중지", "Pause After \($0) hr") }
        } header: {
            Text(tr("배터리", "Battery"))
        }
        .disabled(!state.canChoose)
        Section {
            NumberSlider(
                title: tr("중지할 배터리 온도", "Pause at"), note: temperatureNote, value: chosen(\.heat),
                range: Choice.heats, step: 1
            ) { Self.degrees($0) }
            LabeledContent {
                Text(heatLevel.map { tr("\($0)/4", "\($0) of 4") } ?? Self.unknown()).monospacedDigit()
            } label: {
                Text(tr("macOS 발열 단계", "macOS heat level"))
                Text(tr("3부터 중지", "Pauses at 3"))
            }
        } header: {
            Self.heading(tr("발열 · 덮개를 닫은 동안", "Heat while the lid is closed"))
        } footer: {
            Text(
                tr(
                    "둘 중 하나가 1분 동안 이어지면 중지합니다. 배터리로 쓸 때는 \(state.status.choice.heat - Choice.sooner)°C와 2단계가 기준입니다.",
                    "It pauses once either lasts a minute. On battery the limits are \(state.status.choice.heat - Choice.sooner)°C and level 2."
                )
            )
            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!state.canChoose)
    }

    private var heatLevel: Int? { state.status.running ? state.status.thermalPressure : nil }

    private var temperatureNote: String? {
        guard state.status.running else { return nil }
        guard let now = state.status.celsius else {
            return tr("배터리 온도를 읽지 못함", "Couldn’t read the battery’s temperature")
        }
        let current = tr("지금 \(now)°C", "Now \(now)°C")
        return state.status.celsiusMax.map { current + tr(" · 역대 최고 \($0)°C", " · highest ever \($0)°C") } ?? current
    }

    @ViewBuilder private var status: some View {
        Section {
            if state.status.externalHold {
                label(
                    .trouble, tr("macOS의 절전이 꺼져 있습니다", "Sleep is turned off in macOS"),
                    tr("절전을 끈 앱에서 다시 켜거나 터미널에서 실행하세요.", "Turn it on in the app that did this, or in Terminal:")
                        + "\nsudo pmset -a disablesleep 0"
                )
                .textSelection(.enabled)
            }
            LabeledContent {
                otherApps
            } label: {
                label(
                    .apps, tr("절전 방지 중인 다른 앱", "Other apps keeping it awake"),
                    tr("덮개가 열려 있을 때만 유효", "Only while the lid is open"))
            }
        }
        Section {
            figure(.closed, tr("덮개를 닫고 켜 둔 시간", "On with the lid closed")) { Self.lasted($0.closed) }
            figure(.battery(75), tr("배터리로 켜 둔 시간", "On battery power")) { Self.lasted($0.battery) }
            figure(.pause, tr("자동으로 중지된 횟수", "Times it paused by itself")) { usage in
                let pauses = SafetyStop.allCases.compactMap { stop in usage.pauses[stop].map(stop.times) }
                return pauses.isEmpty ? Self.none() : pauses.joined(separator: " · ")
            }
        } header: {
            Self.heading(tr("최근 7일", "Last 7 days"))
        }
        Section {
            activity
            HStack {
                let exporting = tr("내보내는 중", "Exporting")
                label(
                    .log, tr("전체 기록", "Full log"),
                    state.exporting
                        ? exporting
                        : tr("최근 7일 · 사용자와 네트워크 이름 제외", "Last 7 days, without user or network names"))
                Spacer()
                if state.exporting {
                    Working(exporting)
                } else {
                    Button(tr("내보내기…", "Export…")) { model.perform(.export) }
                }
            }
            .disabled(state.busy)
        } header: {
            Self.heading(tr("최근 기록", "Recent activity"))
        }
    }

    @ViewBuilder private var otherApps: some View {
        if let others = state.others, !others.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(others, id: \.self) { path in
                    HStack(spacing: 6) {
                        Text(OtherApps.name(path)).lineLimit(1)
                        if path.hasSuffix(".app") {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
                                .frame(width: 18, height: 18).accessibilityHidden(true)
                        } else {
                            Icon.tool.view(18).frame(width: 18, height: 18).accessibilityHidden(true)
                        }
                    }
                }
            }
        } else {
            Text(state.others == nil ? Self.unknown() : Self.none()).foregroundStyle(.secondary).modifier(loading)
        }
    }

    private func figure(_ symbol: Icon, _ title: String, _ value: (Usage) -> String) -> some View {
        let recent = state.recent ?? .placeholder
        return LabeledContent {
            Text(recent.complete || !recent.events.isEmpty ? value(recent.usage) : Self.unknown())
                .monospacedDigit().modifier(loading)
        } label: {
            label(symbol.view(18).foregroundStyle(.secondary), title)
        }
    }

    private static func lasted(_ seconds: Double) -> String { DaemonStatus.duration(Int(seconds / 60)) }

    @ViewBuilder private var activity: some View {
        let recent = state.recent ?? .placeholder
        if !recent.events.isEmpty {
            let rows = recent.events.count > 5 ? 5.5 : CGFloat(recent.events.count)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(recent.events.enumerated()), id: \.offset) { i, event in
                        HStack {
                            label(event.kind.icon.foregroundStyle(event.kind.color), event.title)
                            Spacer()
                            Text(Self.when(event.date)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .frame(height: Self.row)
                        .overlay(alignment: .top) { if i > 0 { Divider() } }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(height: rows * Self.row)
            .padding(.vertical, -10)
            .modifier(loading)
        } else if recent.complete {
            empty(.log, tr("아직 기록 없음", "No activity yet"), tr("켜거나 끄면 여기에 표시됨", "Turning it on or off shows up here"))
        } else {
            empty(.trouble, tr("기록을 읽지 못함", "Couldn’t read the log"), tr("10초마다 다시 확인", "Checks again every 10 sec"))
        }
    }

    private var loading: Loading { Loading(active: state.recent == nil) }

    private struct Loading: ViewModifier {
        let active: Bool

        func body(content: Content) -> some View {
            if active {
                content.redacted(reason: .placeholder).accessibilityElement(children: .ignore)
                    .accessibilityLabel(Words.checking)
            } else {
                content
            }
        }
    }

    private static let row: CGFloat = 37

    private static let none = { tr("없음", "None") }
    private static let unknown = { tr("알 수 없음", "Unknown") }

    private func empty(_ symbol: Icon, _ title: String, _ note: String) -> some View {
        VStack(spacing: 3) {
            symbol.view(24).padding(.bottom, 3).accessibilityHidden(true)
            Text(title)
            Text(note).font(.subheadline)
        }
        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 14)
    }

    private func label(_ symbol: Icon, _ title: String, _ note: String) -> some View {
        HStack(spacing: 10) {
            symbol.view(18).foregroundStyle(.secondary).frame(width: 24, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(note).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func label(_ icon: some View, _ title: String) -> some View {
        HStack(spacing: 10) {
            icon.frame(width: 24, height: 16).accessibilityHidden(true)
            Text(title).lineLimit(1)
        }
    }

    static func when(_ date: Date, hours: Locale.HourCycle = Locale.current.hourCycle) -> String {
        var parts = Locale.Components(identifier: Language.korean ? "ko_KR" : "en_US")
        parts.hourCycle = hours
        let f = DateFormatter()
        f.locale = Locale(components: parts)
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f.string(from: date)
    }
}

extension LogEvent.ReadResult {
    fileprivate static let placeholder = Self(
        events: (0..<6).map { LogEvent(date: .now, kind: $0 % 2 == 0 ? .on : .display, title: DaemonStatus.on) },
        complete: true, usage: Usage(closed: 360_300, battery: 36_300, pauses: [.heat: 1]))
}

extension LogEvent.Kind {
    @ViewBuilder var icon: some View {
        switch self {
        case .on: Image(nsImage: MenuBarIcon.image(.on))
        case .off: Image(nsImage: MenuBarIcon.image(.off))
        case .paused: Icon.paused.view(18)
        case .trouble: Icon.trouble.view(18)
        case .slept: Icon.slept.view(18)
        case .woke: Icon.woke.view(18)
        case .updated: Icon.update.view(18)
        case .lid(let closed): (closed ? Icon.closed : .open).view(18)
        case .power(let connected): (connected ? Icon.powered : .battery(75)).view(18)
        case .display: Icon.display.view(18)
        }
    }

    var color: Color {
        switch self {
        case .on: Palette.on
        case .paused, .trouble: Palette.alert
        case .off, .slept, .woke, .updated, .lid, .power, .display: .secondary
        }
    }
}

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
                    value: Binding(
                        get: { shown },
                        set: {
                            if draft == nil {
                                value = Int(($0 / step).rounded($0 < shown ? .down : .up) * step)
                            } else {
                                draft = ($0 / step).rounded() * step
                            }
                        }),
                    in: Double(range.lowerBound)...Double(range.upperBound)
                ) {
                    Text(title)
                } onEditingChanged: { editing in
                    if !editing, let draft, Int(draft) != value { value = Int(draft) }
                    draft = editing ? shown : nil
                }
                .labelsHidden().tint(Palette.on).frame(width: 170)
                .accessibilityValue(name(Int(shown)))
                Text(name(Int(shown))).monospacedDigit().frame(width: 38, alignment: .trailing)
            }
        } label: {
            Text(title)
            if let note { Text(note).monospacedDigit() }
        }
    }
}
