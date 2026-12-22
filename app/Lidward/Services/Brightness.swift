import CoreGraphics
import Foundation

/// Built-in panel brightness through private DisplayServices, loaded at run
/// time so a missing symbol only disables the feature.
///
/// macOS has no public API for this, so this file (with FileSwap.swift) is
/// one of two in the app that use unsafe code: the symbol lookup, the C calls,
/// and the CoreGraphics display lists. Each use is marked `unsafe`; the
/// stored closures are safe.
final class Brightness: BrightnessPanel {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private let getFn: ((CGDirectDisplayID) -> Float?)?
    private let setFn: ((CGDirectDisplayID, Float) -> Bool)?

    init() {
        let h = unsafe dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        // The signatures match DisplayServices' exported C functions.
        let get = unsafe h.flatMap { unsafe dlsym($0, "DisplayServicesGetBrightness") }
            .map { unsafe unsafeBitCast($0, to: GetFn.self) }
        let set = unsafe h.flatMap { unsafe dlsym($0, "DisplayServicesSetBrightness") }
            .map { unsafe unsafeBitCast($0, to: SetFn.self) }
        getFn = unsafe get.map { f in
            { id in
                var v: Float = -1
                return unsafe f(id, &v) == 0 && v >= 0 ? v : nil
            }
        }
        setFn = set.map { f in { id, v in f(id, v) == 0 } }
    }

    /// The private API is there. Checked every tick, so no display lookup.
    var supported: Bool { getFn != nil && setFn != nil }
    var available: Bool { supported && builtin() != nil }

    // With the lid closed macOS can drop the built-in panel from both display
    // lists, so remember the last id seen while it was listed.
    private var lastBuiltin: CGDirectDisplayID?

    func builtin() -> CGDirectDisplayID? {
        let limit: UInt32 = 16
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(limit))
        for online in [true, false] {
            var n: UInt32 = 0
            // Both functions write at most `limit` IDs into the same buffer.
            let result: CGError
            if online {
                result = unsafe CGGetOnlineDisplayList(limit, &ids, &n)
            } else {
                result = unsafe CGGetActiveDisplayList(limit, &ids, &n)
            }
            guard result == .success else { continue }
            if let d = ids.prefix(Int(n)).first(where: { CGDisplayIsBuiltin($0) != 0 }) {
                lastBuiltin = d
                return d
            }
        }
        // Reconfiguration can invalidate a cached ID. Never send a write
        // to it unless CoreGraphics still identifies the internal panel.
        guard let lastBuiltin, CGDisplayIsBuiltin(lastBuiltin) != 0 else { return nil }
        return lastBuiltin
    }

    func read() -> Float? {
        guard let f = getFn, let d = builtin() else { return nil }
        return f(d)
    }

    @discardableResult
    func write(_ v: Float) -> Bool {
        guard let f = setFn, let d = builtin() else { return false }
        return f(d, min(max(v, 0), 1))
    }
}
