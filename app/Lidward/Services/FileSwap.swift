import Darwin

enum FileSwap {
    static func exchange(_ first: String, _ second: String) -> Bool {
        unsafe renamex_np(first, second, UInt32(RENAME_SWAP)) == 0
    }
}
