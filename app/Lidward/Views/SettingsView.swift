import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, screen, safety, status

    var title: String {
        switch self {
        case .general: tr("일반", "General")
        case .screen: tr("화면", "Display")
        case .safety: tr("안전", "Safety")
        case .status: tr("상태", "Status")
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .screen: "display"
        case .safety: "checkmark.shield"
        case .status: "waveform.path.ecg"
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
            case .screen: screen
            case .safety: safety
            case .status: status
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ title: String, _ on: Bool, _ command: MenuCommand) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: { _ in model.perform(command) }))
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        Section {
            toggle(tr("로그인 시 자동 실행", "Open at login"), state.login, .login)
            toggle(tr("중지되면 알림", "Notify when paused"), state.notify, .notify)
        }
        .disabled(state.busy)
        Section {
            toggle(tr("자동 업데이트", "Automatic updates"), state.updateReady && state.automatic, .automatic)
                .disabled(!state.updateReady || state.updateBusy || state.busy)
            LabeledContent {
                Button(state.updateTitle) { model.perform(.update) }
                    .disabled(!state.updateReady || state.updateBusy || state.busy)
            } label: {
                Text(tr("버전 \(appVersion)", "Version \(appVersion)"))
                if let note = state.updateNote { Text(note) }
            }
        }
        Section {
            LabeledContent {
                Button(tr("재시동…", "Restart…")) { model.perform(.restart) }.disabled(!state.adminReady || state.busy)
            } label: {
                Text(tr("FileVault 재시동", "Restart with FileVault"))
                Text(tr("다음 한 번만 디스크 잠금을 자동으로 풉니다.", "Unlocks the disk by itself, just once."))
            }
        }
        Section {
            LabeledContent(tr("Lidward 종료", "Quit Lidward")) {
                Button(tr("종료…", "Quit…")) { model.perform(.quit) }.disabled(state.busy)
            }
        }
    }

    // MARK: Display

    @ViewBuilder private var screen: some View {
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
        } header: {
            Text(tr("열어 뒀을 때", "Lid open"))
        } footer: {
            note(state.screenNote ?? tr("켜져 있는 동안 화면은 꺼지지 않습니다.", "The screen stays on while Lidward is on."))
        }
        .disabled(!state.canDim)
        Section(tr("덮었을 때", "Lid closed")) {
            LabeledContent(tr("밝기", "Brightness"), value: tr("항상 0%", "Always 0%"))
            LabeledContent(tr("다시 열면", "When opened"), value: tr("원래 밝기로", "Back to your level"))
        }
    }

    // MARK: Safety

    @ViewBuilder private var safety: some View {
        Section {
            PercentSlider(
                title: tr("배터리 부족 시 중지", "Pause at low battery"), value: state.status.floor, range: MenuSnapshot.floors
            ) { model.perform(.floor($0)) }
            .disabled(!state.canChoose)
        }
        Section {
            LabeledContent(tr("덮은 채 과열", "Too hot, lid closed"), value: tr("식을 때까지 중지", "Pauses until cool"))
            LabeledContent(
                tr("덮은 채 배터리로 4시간", "4 hours on battery, lid closed"), value: tr("중지", "Pauses"))
        } header: {
            Text(tr("항상 켜져 있음", "Always on"))
        } footer: {
            note(tr("중지돼도 고른 설정은 바뀌지 않습니다.", "A pause never changes your choice."))
        }
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        Section(tr("지금 절전 방지 중", "Keeping your Mac awake")) {
            if state.status.holding {
                app(Bundle.main.bundlePath, "Lidward", tr("덮어도 켜짐", "Even when closed"))
            }
            ForEach(state.others ?? [], id: \.self) { path in
                app(path, OtherApps.name(path), tr("열어 뒀을 때만", "Only while open"))
            }
            if state.others == nil {
                empty(Self.unavailable())
            } else if !state.status.holding && state.others == [] {
                empty(state.recent == nil ? Self.loading() : Self.nothing())
            }
        }
        Section(tr("기록", "Activity")) {
            if let recent = state.recent, !recent.events.isEmpty {
                ForEach(Array(recent.events.enumerated()), id: \.offset) { _, event in
                    row(Image(systemName: event.kind.symbol), event.title, Self.when(event.date))
                }
            } else {
                empty(
                    state.recent == nil
                        ? Self.loading() : state.recent?.complete == true ? Self.nothing() : Self.unavailable())
            }
        }
    }

    private static let loading = { tr("불러오는 중", "Loading") }
    private static let nothing = { tr("없음", "None") }
    private static let unavailable = { tr("읽을 수 없음", "Unavailable") }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func empty(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }

    @ViewBuilder private func app(_ path: String, _ name: String, _ detail: String) -> some View {
        if path.hasSuffix(".app") {
            row(Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable(), name, detail)
        } else {
            row(Image(systemName: "terminal"), name, detail)
        }
    }

    private func row(_ icon: some View, _ title: String, _ detail: String) -> some View {
        LabeledContent {
            Text(detail).monospacedDigit()
        } label: {
            HStack(spacing: 10) {
                icon.foregroundStyle(.secondary).frame(width: 24, height: 24)
                Text(title).lineLimit(1)
            }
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
        case .on: "play.circle"
        case .off: "stop.circle"
        case .paused: "pause.circle"
        case .resumed: "checkmark.circle"
        case .slept: "moon.circle"
        case .woke: "sun.max.circle"
        case .updated: "arrow.down.circle"
        case .trouble: "exclamationmark.circle"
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
