import SwiftUI

/// The latest state, for the panel and the settings window.
final class AppState: ObservableObject {
    @Published var state = MenuSnapshot()
    var perform: (MenuCommand) -> Void = { _ in }
    var pickApps: () -> [String] = Dialogs.pickApps
}

/// Only what people need every day: the state, on by hand, and off.
/// Everything else is in the settings window.
struct PanelView: View {
    static let width: CGFloat = 344
    static let margin: CGFloat = 10
    static let padding: CGFloat = 13
    static let radius: CGFloat = 26
    /// The height of the last row.
    static let line: CGFloat = 16
    static let button: CGFloat = 36
    static let gap: CGFloat = 8

    @ObservedObject var model: AppState
    @Environment(\.accessibilityReduceMotion) private var still
    private var state: MenuSnapshot { model.state }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(gear, systemImage: "gearshape") { model.perform(.settings(state.updateFound ? .general : nil)) }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                    .overlay(alignment: .topTrailing) {
                        if state.updateFound { Circle().fill(Palette.alert).frame(width: 8, height: 8) }
                    }
                    .help(gear)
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
    static let manual = { tr("수동", "Manual") }
    static let off = { tr("해제", "Off") }
    private var gear: String {
        state.updateFound ? tr("설정 · 새 버전 있음", "Settings · New version") : Self.settings()
    }

    // The panel tests measure text with these same fonts.
    static let title = NSFont.systemFont(ofSize: 17, weight: .bold)
    static let note = NSFont.systemFont(ofSize: 12)
    static let label = NSFont.systemFont(ofSize: 13, weight: .semibold)

    /// The control layer: one sheet of glass, nothing glass on it.
    private var controls: some View {
        VStack(spacing: Self.padding) {
            header
            if state.serviceStep == nil {
                buttons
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

    /// Neither is lit while a trigger keeps it on; the line above names it.
    private var buttons: some View {
        HStack(spacing: Self.gap) {
            HStack(spacing: 0) {
                let help = Self.help(state.time, then: state.status.next)
                Button {
                    model.perform(.manual(state.time))
                } label: {
                    Text(Self.manual()).font(Font(Self.label)).fixedSize()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .help(help).accessibilityLabel("\(Self.manual()), \(help)")
                .accessibilityAddTraits(state.manual ? .isSelected : [])
                Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 16)
                time
            }
            .foregroundStyle(state.manual ? .black : .primary)
            .environment(\.colorScheme, state.manual ? .light : .dark)
            .frame(maxWidth: .infinity).frame(height: Self.button)
            .background(Capsule().fill(state.manual ? Palette.sun : .white.opacity(0.1)))
            .clipShape(Capsule())
            Button {
                model.perform(.off)
            } label: {
                Text(Self.off()).font(Font(Self.label)).fixedSize()
                    .foregroundStyle(state.off ? .black : .primary)
                    .frame(maxWidth: .infinity).frame(height: Self.button)
                    .background(Capsule().fill(state.off ? Palette.plain : .white.opacity(0.1)))
                    .contentShape(Capsule()).contentShape(.focusEffect, Capsule())
            }
            .buttonStyle(Press())
            .help(Self.offHelp())
            .accessibilityAddTraits(state.off ? .isSelected : [])
        }
        .disabled(!state.canChoose)
        .opacity(state.canChoose ? 1 : 0.45)
    }

    /// Picking a time turns it on at once.
    private var time: some View {
        Menu {
            ForEach(Options.times, id: \.self) { minutes in
                if minutes == 0 { Divider() }
                Toggle(
                    MenuSnapshot.timeTitle(minutes),
                    isOn: Binding(get: { minutes == state.time }, set: { _ in model.perform(.manual(minutes)) }))
            }
        } label: {
            HStack(spacing: 4) {
                Text(MenuSnapshot.timeTitle(state.time)).font(Font(Self.note)).fixedSize()
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .padding(.horizontal, Self.inset).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(Press()).menuIndicator(.hidden)
        .help(tr("시간 고르기", "Choose how long"))
        .accessibilityLabel(tr("시간", "Time")).accessibilityValue(MenuSnapshot.timeTitle(state.time))
    }
    static let inset: CGFloat = 12

    /// One line about the Mac itself. The settings window says more.
    private var vitals: some View {
        Button {
            model.perform(.settings(.status))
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

    static func help(_ minutes: Int, then next: String) -> String {
        if minutes == 0 { return tr("해제할 때까지 켜기", "On until you turn it off") }
        let time = MenuSnapshot.timeTitle(minutes)
        return tr("\(time) 동안 켜기 · 끝나면 \(next)", "On for \(time), then \(next)")
    }
    static let offHelp = { tr("지금 끄기 · 트리거가 다시 걸리면 켜짐", "Turn off until the next trigger") }

    private struct Press: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .brightness(over && enabled ? 0.06 : 0)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .onHover { over = $0 }
        }
    }
}
