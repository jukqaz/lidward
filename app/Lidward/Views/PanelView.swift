import SwiftUI

/// The latest state, for the panel and the settings window.
final class AppState: ObservableObject {
    @Published var state = MenuSnapshot()
    var perform: (MenuCommand) -> Void = { _ in }
}

/// Only what people need every day: the state or the time left, the switch and
/// the times. Everything else is in the settings window.
struct PanelView: View {
    // The proportions. Everything else follows from these.
    static let (width, radius): (CGFloat, CGFloat) = (320, 26)
    /// Around the panel and between its parts, and between things of one kind.
    static let (space, gap): (CGFloat, CGFloat) = (16, 8)
    /// The height of the switch, every button and every time.
    static let control: CGFloat = 28
    /// The height of a line of small text, and of the large one.
    static let (line, large): (CGFloat, CGFloat) = (16, 32)
    /// Between the readings in the last line.
    static let apart: CGFloat = 12
    /// Keeps small text readable on glass in front of a bright desktop.
    private static let shade = 0.52

    @ObservedObject var model: AppState
    private var state: MenuSnapshot { model.state }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(spacing: Self.space) {
            header
            if state.serviceStep == nil {
                times
            } else if state.status.olderOff != nil {
                off
            }
            footer
        }
        .padding(Self.space)
        .frame(width: Self.width)
        .background(.black.opacity(Self.shade), in: shape)
        .glassEffect(.regular, in: shape)
        // The glass has a shadow of its own. In the corners it would become part
        // of the window's outline.
        .clipShape(shape)
    }

    static let settings = { tr("설정", "Settings") }
    static let keep = { tr("절전 방지", "Keep Awake") }
    static let howLong = { tr("켜 둘 시간", "Stay on") }
    static let turnOff = { tr("끄기", "Turn Off") }

    // The panel tests measure text with these same fonts.
    /// Hangul fills more of its size than digits and capitals. All are as tall.
    static var word: NSFont { .systemFont(ofSize: Language.korean ? 22 : 28, weight: .semibold) }
    /// How far a long word may shrink.
    static let shrink = 0.8
    static let time = NSFont.systemFont(ofSize: 28, weight: .medium)
    static let note = NSFont.systemFont(ofSize: 12)
    static let label = NSFont.systemFont(ofSize: 13, weight: .semibold)

    // MARK: State

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(nsImage: MenuBarIcon.image(state.glyph)).foregroundStyle(tone)
                    // Off, both sides are empty.
                    .padding(.horizontal, state.glyph == .off ? -4 : 0)
                Text(Self.keep()).font(Font(Self.label))
            }
            .frame(height: Self.line)
            .accessibilityHidden(true)
            HStack(spacing: 0) {
                // With the line below, so that it comes before the button.
                headline.accessibilityLabel(state.spoken).accessibilityValue(state.spokenCountdown)
                Spacer(minLength: 8)
                if let step = state.serviceStep {
                    Button {
                        model.perform(.service)
                    } label: {
                        Text(step.title).fontWeight(.semibold).foregroundStyle(.black)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    .tint(Palette.on).disabled(!step.enabled).fixedSize()
                } else {
                    toggle
                }
            }
            .frame(height: Self.large)
            Text(note).font(Font(Self.note)).monospacedDigit().foregroundStyle(Palette.quiet)
                .lineLimit(1).frame(height: Self.line).accessibilityHidden(true)
        }
    }

    private var tone: Color {
        switch state.glyph {
        case .on, .onPower: Palette.on
        case .off: Palette.quiet
        case .pause, .alert, .alertOn: Palette.alert
        }
    }

    @ViewBuilder private var headline: some View {
        let text = state.headline
        if text == state.countdown {
            // Only what changes every second needs digits of one width. In the
            // last minute the seconds are all there is.
            let seconds = Text(text.suffix(3)).monospacedDigit()
                .foregroundStyle(.white.opacity(text.hasPrefix("0:") ? 1 : 0.62))
            Text("\(Text(text.dropLast(3)))\(seconds)")
                .font(Font(Self.time)).kerning(-0.6).fixedSize().padding(.leading, -1)
        } else {
            // Shrinks only to fit the width. Capitals start a little further in.
            Text(text).font(Font(Self.word)).lineLimit(1).minimumScaleFactor(Self.shrink)
                .fixedSize(horizontal: false, vertical: true).padding(.leading, Language.korean ? 0 : -1)
        }
    }

    private var note: AttributedString {
        var text = AttributedString(state.note)
        if let quoted = state.quoted, let place = text.range(of: quoted.short) {
            text[place].foregroundColor = Palette.alert
        }
        return text
    }

    /// Filled only while it really is on. An outline is on, but held back.
    private var toggle: some View {
        let (wanted, holding) = (state.isOn, state.status.holding)
        return Toggle(
            Self.keep(), isOn: Binding(get: { wanted }, set: { model.perform($0 ? .on(state.span) : .off) })
        )
        .labelsHidden().toggleStyle(.switch).controlSize(.large).tint(holding ? Palette.on : .clear)
        .background { if !wanted { Capsule().fill(Palette.chosen) } }
        .overlay {
            if !(wanted && holding) {
                Capsule().strokeBorder(wanted ? Palette.on : Palette.edge, lineWidth: wanted ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
        }
        .disabled(!state.canChoose)
        .help(wanted ? tr("끄기", "Turn off") : tr("켜기", "Turn on"))
    }

    // MARK: Times

    /// Hours above, what has no hour below. Picking one turns it on at once.
    private var times: some View {
        VStack(spacing: Self.gap) {
            HStack(spacing: Self.gap) { ForEach(state.times, id: \.self) { chip(.minutes($0)) } }
            HStack(spacing: Self.gap) {
                chip(.minutes(0), symbol: "infinity")
                chip(.power, symbol: "powerplug.fill")
                    .disabled(!state.canFollowPower)
                    .help(
                        state.canFollowPower
                            ? tr("전원을 연결할 때마다 켜짐", "Turns on whenever you plug in")
                            : tr("전원 연결 필요", "Needs external power"))
            }
        }
        .disabled(!state.canChoose)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.howLong())
    }

    private func chip(_ span: Span, symbol: String? = nil) -> some View {
        let chosen = span == state.span
        return Button {
            model.perform(.on(span))
        } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(span.title).fontWeight(chosen ? .semibold : .medium)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(Chip(look: !chosen ? .plain : state.status.holding ? .on : .chosen))
        .accessibilityLabel(span.spoken).accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// All that an older service still does before its update.
    private var off: some View {
        HStack {
            Text(DaemonStatus.on).font(.system(size: 13))
            Spacer(minLength: 0)
            Button {
                model.perform(.off)
            } label: {
                Text(Self.turnOff()).fontWeight(.semibold).padding(.horizontal, 14)
            }
            .buttonStyle(Chip(look: .plain))
        }
        .disabled(state.busy)
    }

    private struct Chip: ButtonStyle {
        enum Look { case plain, chosen, on }
        let look: Look
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 13)).lineLimit(1)
                .frame(height: PanelView.control)
                .foregroundStyle(look == .on ? .black : enabled ? .white : Palette.blocked)
                .background(
                    look == .on
                        ? Palette.on.opacity(enabled ? 1 : 0.7) : look == .chosen ? Palette.chosen : Palette.button,
                    in: .capsule
                )
                .overlay { if look == .chosen { Capsule().strokeBorder(Palette.edge, lineWidth: 1) } }
                .contentShape(.capsule).contentShape(.focusEffect, .capsule)
                .modifier(Touch(pressed: configuration.isPressed))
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

    // MARK: The Mac

    /// One line about the Mac itself, and the way to everything else.
    private var footer: some View {
        HStack(spacing: 0) {
            ForEach(state.status.vitals.filter { $0 != state.quoted }, id: \.title) { reading in
                HStack(spacing: 5) {
                    symbol(reading)
                    Text(reading.short).font(Font(Self.note)).monospacedDigit().fixedSize()
                }
                .foregroundStyle(reading.alert ? Palette.alert : Palette.quiet)
                .help("\(reading.title) \(reading.full)")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(reading.title), \(reading.full)")
                .padding(.trailing, Self.apart)
            }
            Spacer(minLength: 0)
            gear
        }
        .frame(height: Self.line)
    }

    @ViewBuilder private func symbol(_ reading: Reading) -> some View {
        if reading.symbol == "macbook", state.status.lidClosed == true {
            // SF Symbols only has an open one.
            VStack(spacing: 1) {
                UnevenRoundedRectangle(topLeadingRadius: 1.8, topTrailingRadius: 1.8).frame(width: 14, height: 2.5)
                Capsule().frame(width: 17, height: 1.5)
            }
        } else {
            Image(systemName: reading.symbol).font(.system(size: 12))
        }
    }

    private var gear: some View {
        let title = state.updateFound ? tr("설정 · 업데이트 있음", "Settings · Update available") : Self.settings()
        return Button {
            model.perform(.settings(state.updateFound ? .general : nil))
        } label: {
            Image(systemName: "gearshape").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.quiet)
                .overlay(alignment: .topTrailing) {
                    if state.updateFound { Circle().fill(Palette.alert).frame(width: 7, height: 7).offset(x: 2, y: -2) }
                }
                .frame(width: Self.control, height: Self.control).contentShape(.circle)
        }
        .buttonStyle(Bare())
        // Larger than it looks, but it ends where the buttons do.
        .padding(-7)
        .help(title).accessibilityLabel(title)
    }
}
