enum Cue: String, CaseIterable { case on, off, closed, paused }

struct Cues {
    private var last: DaemonStatus?

    mutating func next(_ s: DaemonStatus) -> Cue? {
        guard s.holding || (s.running && !s.wantsHold) else { return nil }
        defer { last = s }
        guard let last else { return nil }
        if s.holding != last.holding { return s.holding ? .on : s.pause == nil ? .off : .paused }
        return s.holding && last.lidClosed == false && s.lidClosed == true ? .closed : nil
    }
}
