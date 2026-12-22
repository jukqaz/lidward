import SwiftUI

/// Lists that open from the panel as standard menus.
enum PanelList { case timer, history, gear }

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
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    line(state.status.title, Self.headline, colors.text)
                    line(state.status.summary, Self.detail, colors.secondary)
                }
                Group {
                    if let step = state.serviceStep { service(step) } else { tiles }
                }
                .frame(height: 82)
                remote(state.remote)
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
    static let tileTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let tileNote = NSFont.systemFont(ofSize: 11)
    static let row = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let caption = NSFont.systemFont(ofSize: 12)

    private func line(_ text: String, _ font: NSFont, _ tone: Palette.Tone) -> some View {
        Text(text).font(Font(font)).foregroundStyle(tone.color).lineLimit(1).truncationMode(.tail)
    }

    // MARK: Conditions

    private var tiles: some View {
        HStack(spacing: 8) {
            ForEach(state.tiles, id: \.kind) { tile in
                PanelButton(label: "\(tile.title), \(tile.note)", help: tile.help, selected: tile.mode != .off) {
                    anchor in
                    if let command = tile.command { model.perform(command) } else { model.open(.timer, anchor) }
                } content: {
                    face(tile)
                }
                .disabled(state.busy || !state.status.canChoose)
            }
        }
    }

    private func face(_ tile: Tile) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let live = tile.mode == .live
        let tone = live ? colors.onAmber : tile.mode == .off ? colors.dim : colors.text
        return VStack(alignment: .leading, spacing: 0) {
            Image(systemName: tile.symbol).font(.system(size: 15, weight: .semibold)).frame(height: 18)
                .foregroundStyle(tone.color)
            Spacer(minLength: 0)
            line(tile.title, Self.tileTitle, tone)
            line(tile.note, Self.tileNote, tile.mode == .waiting ? colors.secondary : tone).padding(.top, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(shape.fill(live ? colors.amber.color : colors.fill.color))
        .overlay(shape.strokeBorder(tile.mode == .waiting ? colors.amber.color : .clear, lineWidth: 1.5))
    }

    private func service(_ step: MenuSnapshot.ServiceStep) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelButton(label: step.title, help: step.note) { _ in
                model.perform(step.command)
            } content: {
                line(step.title, Self.tileTitle, colors.onAmber)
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

    // MARK: Remote access and footer

    private func remote(_ remote: MenuSnapshot.Remote) -> some View {
        HStack(spacing: 8) {
            Image(systemName: remote.ready ? "display" : "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle((remote.ready ? colors.amber : colors.warning).color)
                .frame(width: 18)
            line(remote.title, Self.row, colors.text)
            Spacer(minLength: 0)
            line(remote.note, Self.caption, colors.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(colors.fill.color))
        .accessibilityElement(children: .combine)
        .help(
            tr(
                "Mac이 깨어 있고 화면이 잠기지 않는지 표시합니다. 원격 앱의 연결은 확인하지 않습니다.",
                "Shows whether your Mac stays awake and unlocked. It doesn’t check your remote app."))
    }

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
