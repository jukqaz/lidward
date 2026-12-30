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
    @State private var overGear = false
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.accessibilityReduceTransparency) private var opaque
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
        .background(Color(.sRGB, red: 0.085, green: 0.085, blue: 0.095).opacity(opaque ? 1 : Self.shade), in: shape)
        .glassEffect(.regular, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Palette.edge) }
        .environment(\.appearsActive, true)
    }

    static let settings = { tr("Settings", "설정") }
    static let keep = { tr("Keep Awake", "절전 방지") }
    static let howLong = { tr("Stay on", "켜 둘 시간") }
    static let turnOff = { tr("Turn Off", "끄기") }

    private var scene: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if state.serviceStep == nil { toggle }
                Text(state.serviceStep == nil ? Self.keep() : "Lidward").font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
                gear
            }
            .frame(height: 28)
            mac
            story.frame(height: 48)
        }
    }

    private var mac: some View {
        let closed = state.pose.lid == .closed
        return MacView(pose: state.pose, tour: model.panelOpen && !state.status.installed)
            .frame(width: 188, height: 188 * MacView.ratio)
            .animation(calm ? nil : .easeInOut(duration: 0.7)) {
                $0.visualEffect { mac, _ in mac.offset(x: closed ? 5 : -1, y: closed ? -24 : 4) }
            }
            .frame(height: 134, alignment: .top)
    }

    private var story: some View {
        let story = state.story
        return VStack(spacing: 3) {
            if let digits = story.title.isEmpty ? state.countdown : nil {
                let seconds = Text(digits.suffix(3)).foregroundStyle(digits.hasPrefix("0:") ? .white : Palette.quiet)
                Text("\(Text(digits.dropLast(3)))\(seconds)")
                    .font(.system(size: 30)).monospacedDigit().kerning(-0.8).padding(.bottom, -2)
            } else {
                Text(story.title).font(.system(size: 19, weight: .semibold)).padding(.bottom, 1)
            }
            if !story.notes.isEmpty {
                Text(story.notes.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Palette.quiet)
                    .monospacedDigit()
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spokenInPanel).accessibilityValue(state.spokenCountdown)
    }

    private var toggle: some View {
        let wanted = state.isOn
        let ring = state.status.holding ? nil : state.status.pause == nil ? Palette.on : Palette.alert
        return Toggle(
            Self.keep(), isOn: Binding(get: { wanted }, set: { model.perform($0 ? .on(state.span) : .off) })
        )
        .toggleStyle(Switch(ring: ring, moves: !calm))
        .disabled(!state.canChoose)
        .help(wanted ? tr("Turn off", "끄기") : tr("Turn on", "켜기"))
    }

    private struct Switch: ToggleStyle {
        let ring: Color?
        let moves: Bool
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            let on = configuration.isOn
            Button {
                configuration.isOn.toggle()
            } label: {
                Capsule().fill(on && ring == nil ? Palette.on : .white.opacity(on ? 0 : 0.15))
                    .strokeBorder(on ? ring ?? .clear : Palette.edge, lineWidth: 1.5)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Capsule().fill(.white).frame(width: 32).padding(2).shadow(
                            color: .black.opacity(0.2), radius: 1.5)
                    }
                    .frame(width: 54, height: 24)
                    .contentShape(.capsule).contentShape(.focusEffect, .capsule)
                    .animation(moves ? .snappy(duration: 0.2) : nil, value: on)
            }
            .buttonStyle(Bare()).opacity(enabled ? 1 : 0.5)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        }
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
            let shape = RoundedRectangle(cornerRadius: PanelView.radius - PanelView.space, style: .continuous)
            content.padding(2).background(.white.opacity(0.07), in: shape).overlay { shape.strokeBorder(Palette.edge) }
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
                .background(chosen ? Palette.chosen : .clear, in: shape)
                .contentShape(shape).contentShape(.focusEffect, shape)
                .modifier(Touch(pressed: configuration.isPressed))
        }
    }

    private func setup(_ step: MenuSnapshot.ServiceStep) -> some View {
        VStack(spacing: 8) {
            if state.installing {
                ProgressView().progressViewStyle(.linear).tint(Palette.on).frame(height: 36)
                    .accessibilityLabel(step.note)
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
                Icon.gear.view(17).foregroundStyle(state.updateFound ? Palette.on : overGear ? .white : Palette.quiet)
                    .frame(width: 28, height: 28).background(overGear ? Palette.button : .clear, in: .circle)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Bare()).onHover { overGear = $0 }
        .padding(.trailing, -5.5)
        .accessibilityLabel(state.updateFound ? tr("Settings, update available", "설정, 업데이트 있음") : Self.settings())
        .help(Self.settings())
    }
}
