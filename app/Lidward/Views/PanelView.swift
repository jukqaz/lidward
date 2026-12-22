import SwiftUI

/// The latest state, for the panel and the settings window.
final class AppState: ObservableObject {
    @Published var state = MenuSnapshot()
    var perform: (MenuCommand) -> Void = { _ in }
}

/// Only what people need every day: the state, the lasting choice, the timer
/// and what limits them. Everything else is in the settings window.
struct PanelView: View {
    static let width: CGFloat = 344
    static let margin: CGFloat = 10
    static let padding: CGFloat = 13
    static let radius: CGFloat = 26
    /// The height of the last row.
    static let line: CGFloat = 16

    @ObservedObject var model: AppState
    @Environment(\.accessibilityReduceMotion) private var still
    private var state: MenuSnapshot { model.state }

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
        .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
    }

    static let settings = { tr("설정", "Settings") }
    static let timer = { tr("잠깐 켜기", "Keep on for") }
    static let keepAwake = { tr("절전 방지", "Keep Awake") }

    // The panel tests measure text with these same fonts.
    static let title = NSFont.systemFont(ofSize: 17, weight: .bold)
    static let note = NSFont.systemFont(ofSize: 12)
    static let chip = NSFont.systemFont(ofSize: 12, weight: .medium)

    /// The control layer: one sheet of glass, nothing glass on it.
    private var controls: some View {
        VStack(spacing: Self.padding) {
            header
            if state.serviceStep == nil {
                modes
                timers
                Divider()
                vitals
            }
        }
        .padding(Self.padding)
        .glassEffect(.regular, in: .rect(cornerRadius: Self.radius - Self.margin, style: .continuous))
        .padding(Self.margin)
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    // Setup is a next step, not a fault.
                    if state.glyph == .alert, state.serviceStep == nil {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 14))
                            .foregroundStyle(Palette.alert)
                    }
                    Text(state.status.title).font(Font(Self.title)).lineLimit(1)
                }
                Text(state.note).font(Font(Self.note)).monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.75)).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let step = state.serviceStep {
                Button {
                    model.perform(.service)
                } label: {
                    Text(step.title).foregroundStyle(.black)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(Palette.sun).disabled(!step.enabled)
            }
        }
        .frame(height: 40)
    }

    private var modes: some View {
        let choice = Binding(get: { state.status.mode }, set: { model.perform(.mode($0)) })
        // A running timer outranks the choice, which waits without colour.
        let on = state.status.holding && state.pickedTimer == nil
        return Picker(Self.keepAwake(), selection: choice) {
            ForEach(KeepMode.allCases, id: \.self) { Text($0.title).help($0.help).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.large).buttonSizing(.flexible)
        .tint(on ? Palette.sun : Palette.plain)
        // On macOS 26 its own height is not always the same.
        .frame(height: 28)
        .disabled(!state.canChoose)
    }

    private var timers: some View {
        HStack(spacing: 6) {
            Text(Self.timer()).font(Font(Self.note)).fixedSize().padding(.trailing, 6)
            ForEach(MenuSnapshot.timers, id: \.self) { minutes in
                let picked = minutes == state.pickedTimer
                Button {
                    model.perform(.timer(picked ? nil : minutes))
                } label: {
                    HStack(spacing: 4) {
                        Text(MenuSnapshot.timerTitle(minutes)).font(Font(Self.chip)).fixedSize()
                        if picked { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    }
                    .foregroundStyle(picked ? .black : .primary)
                    .frame(maxWidth: .infinity).frame(height: 26)
                    .background(Capsule().fill(picked ? Palette.sun : .primary.opacity(0.09)))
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

    /// One line about the Mac itself. The settings window says more.
    private var vitals: some View {
        Button {
            model.perform(.status)
        } label: {
            HStack(spacing: 0) {
                ForEach(state.status.vitals, id: \.title) { reading in
                    HStack(spacing: 5) {
                        Image(systemName: reading.symbol).font(.system(size: 12))
                        Text(reading.short).font(Font(Self.note)).monospacedDigit().fixedSize()
                    }
                    .foregroundStyle(reading.alert ? Palette.alert : .primary.opacity(0.75))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(reading.title), \(reading.full)")
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.5)).accessibilityHidden(true)
            }
            .frame(height: Self.line)
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .help(state.status.vitals.map { "\($0.title) \($0.full)" }.joined(separator: "\n"))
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
