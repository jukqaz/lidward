import Darwin

/// renamex_np has no safe Swift wrapper, and a two-step move could leave no
/// app at the installed path if the Mac stops between the moves. Swift keeps
/// both bridged C strings alive for the whole call.
enum FileSwap {
    /// Swaps two items on the same volume in one step (RENAME_SWAP).
    static func exchange(_ first: String, _ second: String) -> Bool {
        unsafe renamex_np(first, second, UInt32(RENAME_SWAP)) == 0
    }
}
