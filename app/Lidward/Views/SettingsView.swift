import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, awake, status

    var title: String {
        switch self {
        case .general: tr("일반", "General")
        case .awake: PanelView.keepAwake()
        case .status: tr("상태", "Status")
        }
    }
    var image: NSImage? {
        switch self {
        case .general: NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        case .awake: MenuBarIcon.image(.on, scale: 1.15)
        case .status:
            NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: nil)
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
            case .status: status
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ title: String, _ on: Bool, _ command: MenuCommand, note: String? = nil) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { _ in model.perform(command) })) {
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
            toggle(tr("자동 업데이트", "Automatic updates"), state.updateReady && state.automatic, .automatic)
        }
        .disabled(!state.updateReady || state.updateBusy || state.busy)
        Section {
            toggle(tr("로그인 시 실행", "Open at login"), state.login, .login)
            toggle(tr("중지되면 알림", "Notify when paused"), state.notify, .notify)
            toggle(tr("메뉴 막대에 남은 시간 표시", "Show time left in the menu bar"), state.countdown, .countdown)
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

    // MARK: Keep awake

    @ViewBuilder private var awake: some View {
        Section {
            Picker(
                tr("안 쓸 때 화면 어둡게", "Dim when idle"),
                selection: Binding(get: { state.idleMinutes }, set: { model.perform(.idle($0)) })
            ) {
                let kept = MenuSnapshot.delays.contains(state.idleMinutes) ? [] : [state.idleMinutes]
                ForEach(MenuSnapshot.delays + kept, id: \.self) { Text(MenuSnapshot.delayTitle($0)).tag($0) }
            }
            PercentSlider(
                title: tr("최소 밝기", "Minimum brightness"), value: state.idleFloor, range: MenuSnapshot.idleFloors
            ) { model.perform(.idleFloor($0)) }
            .disabled(state.idleMinutes == 0)
        } footer: {
            note(
                state.screenNote
                    ?? tr(
                        "켜져 있는 동안 화면은 꺼지지 않습니다. 덮으면 0%, 열면 원래 밝기가 됩니다.",
                        "The screen never turns off while on. It goes to 0% when closed and back when opened."))
        }
        .disabled(!state.canDim)
        Section {
            PercentSlider(
                title: tr("배터리 부족 시 중지", "Pause at low battery"), value: state.status.floor, range: MenuSnapshot.floors
            ) { model.perform(.floor($0)) }
            Picker(
                tr("덮고 배터리로 쓸 때 중지", "Pause when closed on battery"),
                selection: Binding(get: { state.status.closedHours }, set: { model.perform(.closedHours($0)) })
            ) {
                let kept = MenuSnapshot.closedHours.contains(state.status.closedHours) ? [] : [state.status.closedHours]
                ForEach(MenuSnapshot.closedHours + kept, id: \.self) { Text(MenuSnapshot.hoursTitle($0)).tag($0) }
            }
        } footer: {
            note(
                tr(
                    "덮은 채 과열되어도 중지됩니다. 고른 설정은 바뀌지 않습니다.",
                    "Heat also pauses a closed Mac. Your choice never changes."))
        }
        .disabled(!state.canChoose)
        Section {
            toggle(
                tr("덮개를 열면 화면 잠금", "Lock when the lid opens"),
                state.status.lockOnOpen, .lockOnOpen(!state.status.lockOnOpen),
                note: tr("덮은 동안 켜져 있던 Mac을 열면 암호를 묻습니다.", "Asks for the password if the Mac stayed on while closed.")
            )
            .disabled(!state.canChoose)
            if state.status.lockOnOpen, let answer = state.screenLock, answer != .atOnce {
                LabeledContent {
                    Button(tr("설정 열기…", "Open Settings…")) { model.perform(.lockSettings) }
                } label: {
                    Text(
                        answer == .later
                            ? tr("지금은 암호를 바로 묻지 않습니다", "Your Mac doesn’t ask right away")
                            : tr("암호를 바로 묻는지 확인하지 못했습니다", "Couldn’t check if your Mac asks right away")
                    )
                    .foregroundStyle(Palette.alert)
                    Text(tr("macOS 잠금 화면 설정에서 ‘즉시’를 고르세요.", "Choose “Immediately” in Lock Screen settings."))
                }
            }
            toggle(
                tr("Wi-Fi 다시 연결", "Reconnect Wi-Fi"), state.wifi, .wifi,
                note: tr(
                    "덮은 채 3분 넘게 끊기면 Wi-Fi를 껐다 켭니다.", "Turns Wi-Fi off and on if it’s lost for 3 minutes while closed."))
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
    let value: Int
    let range: ClosedRange<Int>
    let apply: (Int) -> Void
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
                    if Int(draft) != value { apply(Int(draft)) }
                    self.draft = nil
                }
                .labelsHidden().frame(width: 170)
                .accessibilityValue("\(Int(shown))%")
                Text("\(Int(shown))%").monospacedDigit().frame(width: 38, alignment: .trailing)
            }
        }
    }
}
