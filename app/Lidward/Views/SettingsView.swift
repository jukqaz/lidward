import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, awake, safety, status

    var title: String {
        switch self {
        case .general: tr("General", "일반")
        case .awake: PanelView.keep()
        case .safety: tr("Auto Pause", "자동 중지")
        case .status: tr("Status", "상태")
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
        }
        .formStyle(.grouped)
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
                tr("Updates", "업데이트"), option(\.updates), UpdateMode.allCases, \.title)
        }
        .disabled(!state.updateReady || state.updateBusy || state.busy)
        Section {
            toggle(
                tr("Open at login", "로그인 시 실행"),
                Binding(get: { state.login }, set: { model.perform(.login($0)) }))
            toggle(tr("Show the time left in the menu bar", "메뉴 막대에 남은 시간 표시"), option(\.countdown))
            toggle(
                tr("Play sounds", "소리로 알리기"), option(\.sounds),
                note: tr("On, off, paused, and closing the lid while on", "켜지거나 꺼질 때, 중지될 때, 켜 둔 채 덮개를 닫을 때"))
        }
        .disabled(state.busy)
        Section {
            toggle(tr("When it pauses by itself", "자동으로 중지되면"), option(\.alerts.paused))
            menu(
                tr("Before the time is up", "시간이 끝나기 전"), option(\.alerts.ending), [0] + Alerts.endings,
                note: tr("The time you chose, or closed on battery", "켜 둘 시간, 덮개를 닫고 배터리로 쓰는 시간")
            ) { $0 == 0 ? Self.never() : tr("\($0) min", "\($0)분") }
            menu(
                tr("Battery temperature while closed", "닫은 Mac의 배터리 온도"), option(\.alerts.heat), [0] + Alerts.heats,
                note: state.options.alerts.heat > 0
                    ? tr("\(Choice.sooner)°C lower on battery", "배터리로 쓸 때는 \(Choice.sooner)°C 낮음") : nil
            ) { $0 == 0 ? Self.never() : Self.degrees(state.status.choice.heat - $0, over: true) }
            if !state.noticesAllowed, state.options.alerts.isOn {
                refused(tr("macOS blocks notifications from Lidward", "macOS가 Lidward 알림을 막고 있습니다"), .notices)
            }
        } header: {
            Self.heading(tr("Notifications", "알림"))
        } footer: {
            Button(tr("Quit Lidward", "Lidward 종료")) { model.perform(.quit) }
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

    private static let never = { tr("Never", "안 함") }

    private static func degrees(_ value: Int, over: Bool = false) -> String {
        over ? tr("\(value)°C or More", "\(value)°C 이상") : "\(value)°C"
    }

    private enum Idle: Hashable {
        case on, system
        case dim(Int)
        var title: String {
            switch self {
            case .on: tr("Keep the Screen On", "화면 켜 두기")
            case .dim(let m): tr("Dim the Screen After \(m) min", "\(m)분 뒤 화면 어둡게")
            case .system: tr("Turn the Screen Off as in macOS", "macOS 설정대로 화면 끄기")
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
                        Button(step.action) { model.perform(.service) }.disabled(!step.enabled)
                    }
                } label: {
                    Text(step.name).foregroundStyle(state.installing ? .primary : Palette.alert)
                    Text(step.note)
                }
            }
        }
    }

    @ViewBuilder private var awake: some View {
        service
        Section {
            toggle(
                tr("Turn on while plugged in", "전원 연결 시 자동으로 켜기"), chosen(\.onPower)
            )
            .disabled(!state.canChoose)
            if state.status.choice.onPower {
                menu(tr("After unplugging", "전원이 끊기면"), chosen(\.powerWait), Choice.powerWaits) {
                    $0 == 0
                        ? tr("Turn Off at Once", "바로 끄기")
                        : tr("Turn Off After \(Self.time($0))", "\(Self.time($0)) 뒤 끄기")
                }
                .disabled(!state.canChoose)
            }
            menu(tr("When the time is up", "켜 둘 시간이 끝나면"), option(\.ending), Ending.allCases, note: endingNote, \.title)
        }
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(tr("When the lid closes", "덮개를 닫으면"))
                LidTiles(value: chosen(\.lid))
            }
            .padding(.vertical, 2)
            .disabled(!state.canChoose)
            if state.status.choice.lid == .lock, let answer = state.screenLock, answer != .atOnce {
                refused(
                    answer == .later
                        ? tr("macOS doesn’t ask for the password immediately", "macOS가 암호를 즉시 요구하지 않습니다")
                        : tr("Couldn’t check if macOS asks immediately", "암호를 즉시 요구하는지 확인하지 못했습니다"),
                    note: tr("Choose “Immediately” in Lock Screen settings.", "macOS 잠금 화면 설정에서 ‘즉시’를 고르세요."),
                    .lock)
            }
            if state.status.choice.awakeClosed {
                menu(
                    tr("If Wi-Fi drops while closed", "닫은 채 Wi-Fi가 끊기면"), option(\.wifiMinutes),
                    [0] + Options.wifiDelays
                ) {
                    $0 == 0
                        ? tr("Do Nothing", "그대로 두기") : tr("Restart Wi-Fi After \($0) min", "\($0)분 뒤 Wi-Fi 껐다 켜기")
                }
                .disabled(state.busy)
            }
        }
        Section {
            menu(
                tr("Without input", "입력이 없으면"), idle,
                [.on] + (state.canDim ? Options.delays.map(Idle.dim) : []) + [.system],
                note: state.screenNote, \.title)
            if state.canDim, case .dim = idle.wrappedValue {
                NumberSlider(
                    title: tr("Minimum brightness", "최소 밝기"), value: option(\.idleFloor), range: Options.idleFloors,
                    step: 5
                ) { "\($0)%" }
            }
        }
        .disabled(!state.canChoose)
    }

    private var endingNote: String? {
        state.options.ending == .nothing
            ? nil : tr("Not within a minute of your last input", "1분 안에 입력이 있었으면 하지 않음")
    }

    private static func time(_ seconds: Int) -> String {
        seconds % 60 > 0 ? tr("\(seconds) sec", "\(seconds)초") : tr("\(seconds / 60) min", "\(seconds / 60)분")
    }

    @ViewBuilder private var safety: some View {
        service
        Section {
            StopScale(
                title: tr("Battery level", "배터리 잔량"), stop: { tr("Pauses below \($0)%", "\($0)% 미만이면 중지") },
                saved: chosen(\.floor), range: Choice.floors, step: 5, shown: 0...100, above: false,
                now: reading.battery, peak: nil, unit: "%")
            menu(
                tr("Closed on battery", "덮개를 닫고 배터리로 쓰면"), chosen(\.closedHours), Choice.hours,
                note: tr("Even with an external display", "외장 화면을 써도 적용")
            ) { $0 == 0 ? tr("No Time Limit", "시간 제한 없음") : tr("Pause After \($0) hr", "\($0)시간 뒤 중지") }
        } header: {
            Text(tr("Battery", "배터리"))
        }
        .disabled(!state.canChoose)
        Section {
            StopScale(
                title: tr("Battery temperature", "배터리 온도"),
                stop: { tr("Pauses at \($0)°C", "\($0)°C 이상이면 중지") }, saved: chosen(\.heat), range: Choice.heats,
                step: 1,
                shown: 20...60, above: true, now: reading.celsius, peak: reading.celsiusMax, unit: "°C")
            LabeledContent {
                Text(reading.thermalPressure.map { tr("Level \($0)", "\($0)단계") } ?? Self.unknown()).monospacedDigit()
            } label: {
                Text(tr("macOS heat level", "macOS 발열 단계"))
                Text(tr("Pauses at 3 of 4", "4단계 중 3단계부터 중지"))
            }
        } header: {
            Self.heading(tr("Heat while the lid is closed", "덮개를 닫은 동안의 발열"))
        } footer: {
            Text(
                tr(
                    "It pauses once either lasts a minute. On battery the limits are \(state.status.choice.heat - Choice.sooner)°C and level 2.",
                    "1분 넘게 이어지면 중지합니다. 배터리로 쓸 때는 \(state.status.choice.heat - Choice.sooner)°C, 2단계부터입니다."
                )
            )
            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!state.canChoose)
    }

    private var reading: DaemonStatus { state.status.running ? state.status : DaemonStatus() }

    @ViewBuilder private var status: some View {
        Section {
            if state.status.externalHold {
                label(
                    .trouble, tr("Sleep is turned off in macOS", "macOS의 절전이 꺼져 있습니다"),
                    tr("Turn it on in the app that did this, or in Terminal:", "절전을 끈 앱에서 다시 켜거나 터미널에서 실행하세요.")
                        + "\nsudo pmset -a disablesleep 0"
                )
                .textSelection(.enabled)
            }
            LabeledContent {
                otherApps
            } label: {
                Text(tr("Other apps keeping it awake", "절전 방지 중인 다른 앱"))
                Text(tr("No effect once the lid closes", "덮개를 닫으면 효과 없음"))
            }
        }
        Section {
            HStack(alignment: .top, spacing: 0) {
                figure(tr("On, lid closed", "덮개를 닫고 켜 둔 시간")) { Self.lasted($0.closed) }
                figure(tr("On battery", "배터리로 켜 둔 시간")) { Self.lasted($0.battery) }
                figure(tr("Paused by itself", "자동으로 중지")) {
                    tr($0.pauses == 1 ? "1 time" : "\($0.pauses) times", "\($0.pauses)회")
                }
            }
            .padding(.vertical, 4)
        } header: {
            Self.heading(tr("Last 7 days", "최근 7일"))
        }
        Section {
            activity
            HStack {
                let exporting = tr("Exporting", "내보내는 중")
                titled(
                    tr("Full log", "전체 기록"),
                    state.exporting
                        ? exporting
                        : tr("Last 7 days, without user or network names", "최근 7일, 사용자와 네트워크 이름 제외"))
                Spacer()
                if state.exporting {
                    Working(exporting)
                } else {
                    Button(tr("Export…", "내보내기…")) { model.perform(.export) }
                }
            }
            .disabled(state.busy)
        } header: {
            Self.heading(tr("Recent activity", "최근 기록"))
        }
        if state.canShare {
            Section {
                toggle(
                    tr("Send the log to the developer", "개발자에게 기록 보내기"),
                    Binding(get: { state.shares }, set: { model.perform(.share($0)) }),
                    note: tr("Once a day. Crash reports are always sent.", "하루 한 번. 비정상 종료 기록은 항상 보냅니다.")
                )
                .disabled(state.busy || state.preparing)
            }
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

    private func figure(_ title: String, _ value: (Usage) -> String) -> some View {
        let recent = state.recent ?? .placeholder
        return VStack(alignment: .leading, spacing: 3) {
            Text(recent.complete || !recent.events.isEmpty ? value(recent.usage) : Self.unknown())
                .font(.system(size: 21, weight: .medium)).monospacedDigit().modifier(loading)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
            empty(.log, tr("No activity yet", "아직 기록 없음"), tr("Turning it on or off shows up here", "켜거나 끄면 여기에 표시됨"))
        } else {
            empty(.trouble, tr("Couldn’t read the log", "기록을 읽지 못함"), tr("Checks again every 10 sec", "10초마다 다시 확인"))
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

    private static let none = { tr("None", "없음") }
    private static let unknown = { tr("Unknown", "알 수 없음") }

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

    private func titled(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(note).font(.subheadline).foregroundStyle(.secondary)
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
        complete: true, usage: Usage(closed: 360_300, battery: 36_300, pauses: 1))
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
                .labelsHidden().tint(Color(white: 0.62)).frame(width: 170)
                .accessibilityValue(name(Int(shown)))
                Text(name(Int(shown))).monospacedDigit().frame(width: 38, alignment: .trailing)
            }
        } label: {
            Text(title)
            if let note { Text(note).monospacedDigit() }
        }
    }
}

private struct LidTiles: View {
    @Binding var value: LidAction

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(LidAction.allCases, id: \.self) { action in
                let chosen = action == value
                Button {
                    value = action
                } label: {
                    VStack(spacing: 7) {
                        MacView(pose: action.pose, enters: chosen)
                            .frame(width: 114, height: 114 * MacView.ratio).offset(y: 2)
                            .frame(maxWidth: .infinity).frame(height: 104)
                            .background(Color(white: 0.09), in: .rect(cornerRadius: 9, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(
                                        chosen ? Palette.on : Palette.outline, lineWidth: chosen ? 2.5 : 1)
                            }
                        Text(action.title).multilineTextAlignment(.center).font(
                            .system(size: 12, weight: chosen ? .semibold : .regular)
                        )
                        .foregroundStyle(chosen ? .primary : .secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}

extension LidAction {
    fileprivate var pose: MacPose {
        switch self {
        case .stay: MacPose(face: .awake, lid: .closing)
        case .lock: MacPose(face: .locked)
        case .sleep: MacPose(face: .asleep, lid: .closing)
        }
    }
}

private struct StopScale: View {
    let title: String
    let stop: (Int) -> String
    @Binding var saved: Int
    let range: ClosedRange<Int>
    let step: Int
    let shown: ClosedRange<Int>
    let above: Bool
    let now: Int?
    let peak: Int?
    let unit: String
    @State private var draft: Int?
    private var value: Int { draft ?? saved }
    private var nowText: String {
        now.map { tr("Now \($0)\(unit)", "지금 \($0)\(unit)") } ?? tr("Now unknown", "지금 값 모름")
    }
    private var peakText: String? { peak.map { tr("Highest \($0)\(unit)", "최고 \($0)\(unit)") } }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                Spacer()
                Text(stop(value)).foregroundStyle(Palette.alert).monospacedDigit()
            }
            GeometryReader { g in
                let width = g.size.width
                let at = { (v: Int) in
                    CGFloat(min(max(v, shown.lowerBound), shown.upperBound) - shown.lowerBound)
                        / CGFloat(shown.count - 1) * width
                }
                ZStack(alignment: .topLeading) {
                    Canvas { c, size in
                        let track = CGRect(x: 0, y: 7, width: size.width, height: 6)
                        c.clip(
                            to: Path(roundedRect: track, cornerRadius: 3).union(
                                Path(CGRect(x: 0, y: 14, width: size.width, height: 10))))
                        c.fill(Path(track), with: .color(.white.opacity(0.13)))
                        if let now {
                            c.fill(
                                Path(CGRect(x: 0, y: 7, width: at(now), height: 6)), with: .color(.white.opacity(0.62)))
                        }
                        let limit = at(value)
                        c.fill(
                            Path(
                                above
                                    ? CGRect(x: limit, y: 7, width: size.width - limit, height: 6)
                                    : CGRect(x: 0, y: 7, width: limit, height: 6)),
                            with: .color(Palette.alert.opacity(0.75)))
                        for v in stride(
                            from: shown.lowerBound, through: shown.upperBound, by: shown.count > 50 ? 10 : 5)
                        {
                            c.fill(
                                Path(CGRect(x: min(at(v), size.width - 1), y: 17, width: 1, height: 4)),
                                with: .color(.white.opacity(0.26)))
                        }
                    }
                    .frame(height: 24)
                    if let peak { Capsule().fill(.white).frame(width: 2, height: 12).offset(x: at(peak) - 1, y: 4) }
                    Capsule().fill(.white).shadow(color: .black.opacity(0.4), radius: 1.5, y: 0.5)
                        .frame(width: 8, height: 20).offset(x: at(value) - 4)
                    mark(nowText, now.map(at) ?? 0, width)
                    if let peak, let peakText, let now, abs(peak - now) > 8 { mark(peakText, at(peak), width) }
                }
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { drag in
                        let raw = Double(shown.lowerBound) + drag.location.x / width * Double(shown.count - 1)
                        draft = kept(Int((raw / Double(step)).rounded()) * step)
                    }
                    .onEnded { _ in
                        if let draft, draft != saved { saved = draft }
                        draft = nil
                    })
            }
            .frame(height: 38)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
        .accessibilityValue([stop(value), nowText, peakText].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAdjustableAction { way in
            saved = kept(saved + (way == .increment ? step : -step))
        }
    }

    private func kept(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    private func mark(_ text: String, _ x: CGFloat, _ width: CGFloat) -> some View {
        Text(text).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            .frame(width: 90).offset(x: min(max(x - 45, -18), width - 72), y: 24)
    }
}
