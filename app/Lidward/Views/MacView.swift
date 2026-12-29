import ImageIO
import SwiftUI

struct MacPose: Hashable {
    enum Face: Hashable { case awake, asleep, paused, locked }
    var face: Face
    var lid = Lid.open
    enum Lid: Hashable { case open, closing, closed }

    fileprivate var still: CGImage? {
        switch (face, lid) {
        case (.awake, .open): MacClip.wake.frames.last
        case (.asleep, .open): MacClip.wake.frames.first
        case (.awake, .closing): MacClip.closeAwake.frames[safe: MacClip.halfway]
        case (.asleep, .closing): MacClip.closeAsleep.frames[safe: MacClip.halfway]
        case (.awake, .closed): MacClip.closeAwake.frames.last
        case (.asleep, .closed): MacClip.closeAsleep.frames.last
        case (.paused, .open): MacClip.paused.frames.first
        case (.paused, _): MacClip.paused.frames.last
        case (.locked, _): MacClip.openLocked.frames.last
        }
    }

    fileprivate func path(from old: MacPose) -> [CGImage] {
        guard old != self else { return [] }
        switch (old.face, old.lid, face, lid) {
        case (.asleep, .open, .awake, .open): return MacClip.wake.frames
        case (.awake, .open, .asleep, .open): return MacClip.wake.frames.reversed()
        case (.awake, .open, .awake, .closed): return MacClip.closeAwake.frames
        case (.awake, .closed, .awake, .open): return MacClip.closeAwake.frames.reversed()
        case (.asleep, .open, .asleep, .closed): return MacClip.closeAsleep.frames
        case (.asleep, .closed, .asleep, .open): return MacClip.closeAsleep.frames.reversed()
        default: return []
        }
    }

    fileprivate var entrance: [CGImage] {
        switch (face, lid) {
        case (.awake, .closing): Array(MacClip.closeAwake.frames.prefix(MacClip.halfway + 1))
        case (.asleep, .closing): Array(MacClip.closeAsleep.frames.prefix(MacClip.halfway + 1))
        case (.locked, _): MacClip.openLocked.frames
        default: []
        }
    }
}

private struct MacClip {
    let frames: [CGImage]

    static let wake = MacClip("wake")
    static let closeAwake = MacClip("close-awake")
    static let closeAsleep = MacClip("close-asleep")
    static let openLocked = MacClip("open-locked")
    static let paused = MacClip("paused")
    static let halfway = 10

    private init(_ name: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "heic"),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else {
            frames = []
            return
        }
        frames = (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

struct MacView: View {
    static let ratio: CGFloat = 510 / 660

    let pose: MacPose
    var enters = false
    var tour = false
    @State private var shown: MacPose?
    @State private var frame: CGImage?
    @Environment(\.accessibilityReduceMotion) private var calm

    private struct Cause: Hashable {
        let pose: MacPose
        let enters, tour, calm: Bool
    }

    var body: some View {
        Group {
            if let image = frame ?? pose.still {
                Image(decorative: image, scale: 2).resizable().interpolation(.high)
            } else {
                Color.clear
            }
        }
        .accessibilityHidden(true)
        .task(id: Cause(pose: pose, enters: enters, tour: tour, calm: calm)) {
            let old = shown
            shown = pose
            guard !calm else { return }
            if tour { return await guide() }
            if enters, old != nil { return await play(pose.entrance) }
            if let old { await play(pose.path(from: old)) }
        }
    }

    private func play(_ frames: [CGImage], keep: Bool = false) async {
        for image in frames {
            frame = image
            try? await Task.sleep(for: .milliseconds(33))
            if Task.isCancelled { break }
        }
        if !keep { frame = nil }
    }

    private func guide() async {
        let steps: [([CGImage], Double)] = [
            (MacClip.wake.frames, 0.7), (MacClip.closeAwake.frames, 1.8), (MacClip.closeAwake.frames.reversed(), 1.2),
            (MacClip.wake.frames.reversed(), 1.4),
        ]
        while !Task.isCancelled {
            for (frames, pause) in steps {
                try? await Task.sleep(for: .seconds(0.3))
                await play(frames, keep: true)
                try? await Task.sleep(for: .seconds(pause))
                if Task.isCancelled { break }
            }
        }
        frame = nil
    }
}
