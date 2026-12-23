import SwiftUI

/// The latest state, for the panel and the settings window.
final class AppState: ObservableObject {
    @Published var state = MenuSnapshot()
    var perform: (MenuCommand) -> Void = { _ in }
}

/// Only what people need every day: the state, a switch and for how long.
/// Everything else is in the settings window.
struct PanelView: View {
    static let width: CGFloat = 344
    static let margin: CGFloat = 10
    static let padding: CGFloat = 13
    static let radius: CGFloat = 26
    /// The height of the last row.
    static let line: CGFloat = 24
    /// The height of the row with the time.
    static let row: CGFloat = 28
    /// Keeps small text readable in front of the evening sky.
    private static let shade = 0.28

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
    static let keep = { tr("절전 방지", "Keep Awake") }
    static let howLong = { tr("켜 둘 시간", "Stay on") }
    private var gear: String {
        state.updateFound ? tr("설정 · 업데이트 있음", "Settings · Update available") : Self.settings()
    }

    // The panel tests measure text with these same fonts.
    static let title = NSFont.systemFont(ofSize: 17, weight: .bold)
    static let note = NSFont.systemFont(ofSize: 12)
    static let text = NSFont.systemFont(ofSize: 13)
    static let label = NSFont.systemFont(ofSize: 13, weight: .semibold)

    /// The control layer: one sheet of glass, nothing glass on it.
    private var controls: some View {
        VStack(spacing: Self.padding) {
            header
            if state.serviceStep == nil {
                time
                Divider()
                vitals
            }
        }
        .padding(Self.padding)
        .background(.black.opacity(Self.shade), in: slab)
        .glassEffect(.regular, in: slab)
        .padding(Self.margin)
    }

    private var slab: some Shape { .rect(cornerRadius: Self.radius - Self.margin, style: .continuous) }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    // Setup is a next step, not a fault.
                    if state.glyph == .alert, state.serviceStep == nil {
                        Image(systemName: LogEvent.Kind.symbol(paused: state.status.pause != nil))
                            .font(.system(size: 14))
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
            } else {
                Toggle(
                    Self.keep(),
                    isOn: Binding(get: { state.isOn }, set: { model.perform($0 ? .on(state.span) : .off) })
                )
                .labelsHidden().toggleStyle(.switch).controlSize(.large).tint(Palette.sun)
                .disabled(!state.canChoose)
                .help(state.isOn ? tr("끄기", "Turn off") : tr("켜기", "Turn on"))
            }
        }
        .frame(height: 40)
    }

    /// Picking a time turns it on at once.
    private var time: some View {
        HStack {
            Text(Self.howLong()).font(Font(Self.text)).accessibilityHidden(true)
            Spacer(minLength: 0)
            Menu {
                ForEach(state.spans, id: \.self) { span in
                    if span == .minutes(0) { Divider() }
                    Toggle(
                        span.title, isOn: Binding(get: { span == state.span }, set: { _ in model.perform(.on(span)) }))
                    if span == .power { Divider() }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(state.span.title).font(Font(Self.label)).fixedSize()
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                }
                .padding(.horizontal, 12).frame(height: Self.row)
                .background(Capsule().fill(.white.opacity(0.14))).contentShape(Capsule())
                .contentShape(.focusEffect, Capsule())
            }
            .menuStyle(.button).buttonStyle(Press()).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(Self.howLong()).accessibilityValue(state.span.title)
        }
        .frame(height: Self.row)
        .disabled(!state.canChoose)
        .opacity(state.canChoose ? 1 : 0.45)
    }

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
