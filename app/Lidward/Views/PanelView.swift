import SwiftUI

final class AppState: ObservableObject {
    @Published var state = MenuSnapshot()
    @Published var panelOpen = false
    var perform: (MenuCommand) -> Void = { _ in }
}

struct Working: View {
    private let name: String

    init(_ name: String) { self.name = name }

    var body: some View {
        ProgressView().progressViewStyle(.circular).controlSize(.small).accessibilityLabel(name)
    }
}

extension MenuSnapshot {
    var pose: MacPose {
        let lid = status.lidClosed == true ? MacPose.Lid.closed : .open
        if status.pause != nil { return MacPose(face: .paused, lid: lid) }
        let staysAnyway =
            status.externalHold || (status.running && !status.wanted && status.clamshellSleeps == false)
        return MacPose(face: status.holding || staysAnyway ? .awake : .asleep, lid: lid)
    }
}

struct PanelView: View {
    static let (width, radius): (CGFloat, CGFloat) = (320, 26)
    static let space: CGFloat = 16
    static let (cell, last): (CGFloat, CGFloat) = (30, 68)
    private static let shade = 0.88

    @ObservedObject var model: AppState
    private var state: MenuSnapshot { model.state }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(spacing: 14) {
            scene
            if let step = state.serviceStep {
                setup(step)
            } else {
                times
            }
        }
        .padding(Self.space)
        .frame(width: Self.width)
        .background(Color(.sRGB, red: 0.085, green: 0.085, blue: 0.095).opacity(Self.shade), in: shape)
        .glassEffect(.regular, in: shape)
        .clipShape(shape)
        .environment(\.appearsActive, true)
    }

    static let settings = { tr("Settings", "설정") }
    static let keep = { tr("Keep Awake", "절전 방지") }
    static let howLong = { tr("Stay on", "켜 둘 시간") }
    static let turnOff = { tr("Turn Off", "끄기") }

    private var scene: some View {
        ZStack(alignment: .bottomTrailing) {
            MacView(pose: state.pose, tour: model.panelOpen && !state.status.installed)
                .frame(width: 188, height: 188 * MacView.ratio)
                .offset(x: 21, y: 8)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if state.serviceStep == nil { toggle }
                    Text(state.serviceStep == nil ? Self.keep() : "Lidward").font(.system(size: 13)).foregroundStyle(
                        Palette.quiet)
                    Spacer(minLength: 0)
                    gear
                }
                .frame(height: 28)
                Spacer(minLength: 0)
                story
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 164)
    }

    private var story: some View {
        let story = state.story
        return VStack(alignment: .leading, spacing: 3) {
            if let digits = story.title.isEmpty ? state.countdown : nil {
                let seconds = Text(digits.suffix(3)).foregroundStyle(digits.hasPrefix("0:") ? .white : Palette.quiet)
                Text("\(Text(digits.dropLast(3)))\(seconds)")
                    .font(.system(size: digits.count > 7 ? 28 : 34)).monospacedDigit().kerning(-0.8).padding(
                        .leading, -2
                    )
                    .padding(.bottom, -2)
            } else {
                Text(story.title).font(.system(size: 19, weight: .semibold)).lineSpacing(1).padding(.bottom, 1)
            }
            ForEach(story.notes, id: \.self) {
                Text($0).font(.system(size: 12)).lineSpacing(3).foregroundStyle(Palette.quiet).monospacedDigit()
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spokenInPanel).accessibilityValue(state.spokenCountdown)
    }

    private var toggle: some View {
        let (wanted, holding) = (state.isOn, state.status.holding)
        return Toggle(
            Self.keep(), isOn: Binding(get: { wanted }, set: { model.perform($0 ? .on(state.span) : .off) })
        )
        .labelsHidden().toggleStyle(.switch).controlSize(.regular).tint(holding ? Palette.on : .clear)
        .overlay {
            if wanted && !holding {
                Capsule().strokeBorder(state.status.pause == nil ? Palette.on : Palette.alert, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .disabled(!state.canChoose)
        .help(wanted ? tr("Turn off", "끄기") : tr("Turn on", "켜기"))
    }

    private var times: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(state.times, id: \.self) { choice(.minutes($0)) }
                choice(.minutes(0)).frame(width: Self.last)
            }
            .modifier(Track())
            choice(.power)
                .disabled(!state.canFollowPower)
                .help(
                    state.canFollowPower
                        ? tr("Turns on whenever you plug in", "전원을 연결할 때마다 켜짐")
                        : tr("Needs external power", "전원 연결 필요")
                )
                .modifier(Track())
        }
        .disabled(!state.canChoose)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.howLong())
    }

    private struct Track: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(2).background(
                .white.opacity(0.07), in: .rect(cornerRadius: PanelView.radius - PanelView.space, style: .continuous))
        }
    }

    private func choice(_ span: Span) -> some View {
        let chosen = span == state.span
        return Button {
            model.perform(.on(span))
        } label: {
            Text(span.title).fontWeight(chosen ? .semibold : .regular).frame(maxWidth: .infinity)
        }
        .buttonStyle(Cell(chosen: chosen))
        .accessibilityLabel(span.spoken).accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private struct Cell: ButtonStyle {
        let chosen: Bool
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: PanelView.radius - PanelView.space - 2, style: .continuous)
            configuration.label
                .font(.system(size: 13)).lineLimit(1)
                .frame(height: PanelView.cell - 2)
                .foregroundStyle(enabled || chosen ? .white : Palette.blocked)
                .background(chosen ? .white.opacity(0.22) : .clear, in: shape)
                .contentShape(shape).contentShape(.focusEffect, shape)
                .modifier(Touch(pressed: configuration.isPressed))
        }
    }

    private func setup(_ step: MenuSnapshot.ServiceStep) -> some View {
        VStack(spacing: 8) {
            if state.installing {
                ProgressView().progressViewStyle(.linear).tint(Palette.on).frame(height: 36)
                    .accessibilityLabel(step.note.oneLine)
            } else {
                Button {
                    model.perform(.service)
                } label: {
                    Text(step.action).fontWeight(.semibold).foregroundStyle(step.enabled ? .black : Palette.blocked)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius: Self.radius - Self.space))
                .controlSize(.extraLarge).tint(step.enabled ? Palette.on : .white.opacity(0.1)).disabled(!step.enabled)
            }
            if state.status.canOnlyTurnOff {
                Button {
                    model.perform(.off)
                } label: {
                    Text(Self.turnOff()).frame(maxWidth: .infinity)
                }
                .buttonStyle(Cell(chosen: false)).modifier(Track()).disabled(state.busy)
            }
        }
    }

    private struct Bare: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.modifier(Touch(pressed: configuration.isPressed))
        }
    }

    private struct Touch: ViewModifier {
        let pressed: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        func body(content: Content) -> some View {
            content.brightness(over && enabled ? 0.06 : 0).opacity(pressed ? 0.7 : 1).onHover { over = $0 }
        }
    }

    private var gear: some View {
        Button {
            model.perform(.settings(state.updateFound ? .general : nil))
        } label: {
            HStack(spacing: 8) {
                if state.updateFound {
                    Text(tr("Update available", "업데이트 있음")).font(.system(size: 12, weight: .medium)).foregroundStyle(
                        Palette.on
                    ).fixedSize()
                }
                Icon.gear.view(16).foregroundStyle(state.updateFound ? Palette.on : .white)
                    .frame(width: 28, height: 28).background(Palette.button, in: .circle)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Bare())
        .accessibilityLabel(state.updateFound ? tr("Settings, update available", "설정, 업데이트 있음") : Self.settings())
        .help(Self.settings())
    }
}
