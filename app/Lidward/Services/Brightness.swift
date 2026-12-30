import CoreGraphics
import Foundation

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

    var supported: Bool { getFn != nil && setFn != nil }
    var available: Bool { supported && builtin() != nil }

    private var lastBuiltin: CGDirectDisplayID?

    private func online() -> [CGDirectDisplayID]? {
        let limit: UInt32 = 16
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(limit))
        var n: UInt32 = 0
        // It writes at most `limit` IDs into the buffer.
        guard unsafe CGGetOnlineDisplayList(limit, &ids, &n) == .success else { return nil }
        return Array(ids.prefix(Int(n)))
    }

    var disconnected: Bool { online().map { !$0.isEmpty && !$0.contains { CGDisplayIsBuiltin($0) == 1 } } ?? false }

    func builtin() -> CGDirectDisplayID? {
        if let d = online()?.first(where: { CGDisplayIsBuiltin($0) == 1 }) {
            lastBuiltin = d
            return d
        }
        guard let lastBuiltin, CGDisplayIsBuiltin(lastBuiltin) == 1 else { return nil }
        return lastBuiltin
    }

    func read() -> Float? {
        guard let f = getFn, let d = builtin() else { return nil }
        return f(d)
    }

    func write(_ v: Float) -> Bool {
        guard let f = setFn, let d = builtin() else { return false }
        return f(d, min(max(v, 0), 1))
    }
}
