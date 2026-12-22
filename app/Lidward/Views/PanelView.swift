import SwiftUI

/// The latest state, for the panel and the settings window.
final class AppState: ObservableObject {
    @Published var state = MenuSnapshot()
    var perform: (MenuCommand) -> Void = { _ in }
}

/// Only what people need every day: the state, the lasting choice and the
/// timer. Everything else is in the settings window.
struct PanelView: View {
    static let width: CGFloat = 344
    static let margin: CGFloat = 10
    static let padding: CGFloat = 13
    static let radius: CGFloat = 26

    @ObservedObject var model: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    private var state: MenuSnapshot { model.state }
    private var accent: Color { Palette.accent(scheme).color }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(Self.settings(), systemImage: "gearshape") { model.perform(.settings) }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                    .help(Self.settings())
            }
            .padding(12)
            .frame(height: SkyView.horizon + 30, alignment: .top)
            controls
        }
        .frame(width: Self.width)
        .background {
            SkyView(sky: state.sky).id(state.sky).transition(.opacity)
                .animation(still ? nil : .easeInOut(duration: 0.35), value: state.sky)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
    }

    static let settings = { tr("설정", "Settings") }
    static let timer = { tr("잠깐 켜기", "Keep on for") }
    static let keepAwake = { tr("절전 방지", "Keep awake") }

    // The design check measures text with these same fonts.
    static let title = NSFont.systemFont(ofSize: 15, weight: .bold)
    static let note = NSFont.systemFont(ofSize: 12)
    static let chip = NSFont.systemFont(ofSize: 12, weight: .medium)

    /// The control layer: one sheet of glass, nothing glass on it.
    private var controls: some View {
        VStack(spacing: Self.padding) {
            header
            if state.serviceStep == nil {
                modes
                Divider()
                timers
            }
        }
        .padding(Self.padding)
        .tint(accent)
        .glassEffect(.regular, in: .rect(cornerRadius: Self.radius - Self.margin, style: .continuous))
        .padding(Self.margin)
    }

    private var header: some View {
        HStack(spacing: 10) {
            badge
            VStack(alignment: .leading, spacing: 2) {
                Text(state.status.title).font(Font(Self.title)).lineLimit(1)
                Text(state.note).font(Font(Self.note)).monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.75)).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let step = state.serviceStep {
                Button(step.title) { model.perform(.service) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!step.enabled)
            }
        }
    }

    private var badge: some View {
        // Setup is a next step, not a fault.
        let glyph: MenuBarIcon.Glyph = state.serviceStep == nil ? state.glyph : .off
        let fill: Color =
            switch glyph {
            case .on: accent
            case .alert: Palette.alert(scheme).color
            case .off: .primary.opacity(0.14)
            }
        return Image(nsImage: MenuBarIcon.image(glyph, scale: 1.25)).renderingMode(.template)
            .foregroundStyle(glyph == .off ? Color.primary : .white).frame(width: 38, height: 38)
            .background(Circle().fill(fill))
            .accessibilityHidden(true)
    }

    private var modes: some View {
        let choice = Binding(get: { state.status.mode }, set: { model.perform(.mode($0)) })
        return Picker(Self.keepAwake(), selection: choice) {
            ForEach(KeepMode.allCases, id: \.self) { Text($0.title).help($0.help).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.large).buttonSizing(.flexible)
        // On macOS 26 its own height changes by a point with the state.
        .frame(height: 28)
        // A running timer outranks the choice, which waits in grey.
        .tint(state.pickedTimer == nil ? accent : Palette.waiting.color)
        .disabled(!state.canChoose)
    }

    private var timers: some View {
        HStack(spacing: 6) {
            Text(Self.timer()).font(Font(Self.note))
            Spacer(minLength: 0)
            ForEach(MenuSnapshot.timers, id: \.self) { minutes in
                let picked = minutes == state.pickedTimer
                Button {
                    model.perform(.timer(picked ? nil : minutes))
                } label: {
                    HStack(spacing: 4) {
                        Text(MenuSnapshot.timerTitle(minutes)).font(Font(Self.chip))
                        if picked { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    }
                    .fixedSize()
                    .foregroundStyle(picked ? .white : .primary)
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(Capsule().fill(picked ? accent : .primary.opacity(0.1)))
                    .contentShape(Capsule())
                    .contentShape(.focusEffect, Capsule())
                }
                .buttonStyle(Press())
                .help(Self.timerHelp(minutes, picked: picked, then: state.status.mode))
                .accessibilityLabel(Self.timerHelp(minutes, picked: picked, then: state.status.mode))
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .disabled(!state.canChoose)
    }

    static func timerHelp(_ minutes: Int, picked: Bool, then mode: KeepMode) -> String {
        if picked { return tr("지금 끝내기", "End now") }
        let time = MenuSnapshot.timerTitle(minutes)
        return tr("\(time) 동안 켜기 · 끝나면 \(mode.next)", "On for \(time), then \(mode.next)")
    }

    private struct Press: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .brightness(over && enabled ? 0.06 : 0)
                .opacity(configuration.isPressed ? 0.7 : enabled ? 1 : 0.45)
                .onHover { over = $0 }
        }
    }
}
