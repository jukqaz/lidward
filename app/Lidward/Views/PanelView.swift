import SwiftUI

/// Lists that open from the panel as standard menus.
enum PanelList { case power, battery, history, gear }

final class PanelModel: ObservableObject {
    @Published var state = MenuSnapshot()
    var perform: (MenuCommand) -> Void = { _ in }
    var open: (PanelList, NSView) -> Void = { _, _ in }
}

struct PanelView: View {
    static let width: CGFloat = 312
    static let margin: CGFloat = 16
    static let radius: CGFloat = 16

    @ObservedObject var model: PanelModel
    @Environment(\.colorScheme) private var scheme
    private var colors: Palette { .of(scheme) }
    private var state: MenuSnapshot { model.state }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(spacing: 0) {
            Stage(light: state.light).help(state.screenSummary)
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    line(state.status.title, Self.headline, colors.text)
                    line(state.status.summary, Self.detail, colors.secondary)
                }
                Group {
                    if let step = state.serviceStep { service(step) } else { supplies }
                }
                .frame(height: 112, alignment: .top)
                footer
            }
            .padding(Self.margin)
        }
        .frame(width: Self.width)
        .background(colors.background.color)
        .clipShape(shape)
        .overlay(shape.strokeBorder(colors.line.color, lineWidth: 1))
    }

    // The design check measures text with these same fonts.
    static let headline = NSFont.systemFont(ofSize: 18, weight: .semibold)
    static let detail = NSFont.systemFont(ofSize: 12.5)
    static let action = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let value = NSFont.systemFont(ofSize: 13)
    static let badge = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    static let row = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let caption = NSFont.systemFont(ofSize: 12)

    private func line(_ text: String, _ font: NSFont, _ tone: Palette.Tone) -> some View {
        Text(text).font(Font(font)).foregroundStyle(tone.color).lineLimit(1).truncationMode(.tail)
    }

    // MARK: Supplies

    static let question = { tr("덮개를 닫으면", "When the lid closes") }
    static let nowLabel = { tr("지금", "Now") }

    private var supplies: some View {
        VStack(alignment: .leading, spacing: 7) {
            line(Self.question(), Self.caption, colors.secondary).frame(height: 16).padding(.leading, 2)
            VStack(spacing: 0) {
                row(state.supplies[0])
                Rectangle().fill(colors.line.color).frame(height: 1).padding(.leading, 42)
                row(state.supplies[1])
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(colors.fill.color))
        }
    }

    private func row(_ supply: Supply) -> some View {
        let tone = supply.now ? colors.text : colors.secondary
        let spoken = [supply.title, supply.value] + (supply.now ? [Self.nowLabel()] : [])
        return PanelButton(label: spoken.joined(separator: ", "), help: supply.help) {
            model.open(supply.kind == .power ? .power : .battery, $0)
        } content: {
            HStack(spacing: 10) {
                Image(systemName: supply.symbol).font(.system(size: 13, weight: .semibold)).frame(width: 20)
                    .foregroundStyle((supply.now ? colors.amber : colors.dim).color)
                line(supply.title, Self.row, tone)
                if supply.now {
                    line(Self.nowLabel(), Self.badge, colors.onAmber)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(colors.amber.color))
                }
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    line(supply.value, Self.value, tone)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(colors.secondary.color)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
        }
        .disabled(state.busy || !state.status.canChoose)
    }

    private func service(_ step: MenuSnapshot.ServiceStep) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelButton(label: step.title, help: step.note) { _ in
                model.perform(step.command)
            } content: {
                line(step.title, Self.action, colors.onAmber)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(colors.amber.color))
            }
            .frame(height: 40)
            .disabled(!step.enabled)
            Text(step.note).font(Font(Self.caption)).foregroundStyle(colors.secondary.color)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 4) {
            line(state.footer, Self.caption, state.notice == nil ? colors.secondary : colors.warning)
            Spacer(minLength: 0)
            icon("clock.arrow.circlepath", tr("최근 기록", "Recent Activity"), .history)
            icon("gearshape", tr("설정", "Settings"), .gear).padding(.trailing, -6)
        }
        .frame(height: 20)
    }

    private func icon(_ symbol: String, _ label: String, _ list: PanelList) -> some View {
        PanelButton(label: label, help: label) {
            model.open(list, $0)
        } content: {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(colors.secondary.color).frame(width: 26, height: 24)
        }
        .fixedSize()
    }
}

/// A plain button that also hands over its view, to open a menu under it.
struct PanelButton<Content: View>: View {
    let label: String
    let help: String
    var selected = false
    let action: (NSView) -> Void
    @ViewBuilder let content: Content
    @State private var anchor = Anchor()

    var body: some View {
        Button {
            action(anchor.view)
        } label: {
            content.contentShape(Rectangle())
                .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(Press())
        .background(anchor)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private struct Press: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .brightness(over && enabled ? 0.05 : 0)
                .opacity(configuration.isPressed ? 0.7 : enabled ? 1 : 0.5)
                .onHover { over = $0 }
        }
    }

    private struct Anchor: NSViewRepresentable {
        let view = NSView()
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
