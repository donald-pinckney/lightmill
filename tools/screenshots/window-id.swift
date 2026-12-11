// Prints the window number of the largest on-screen window owned by a process id, for
// `screencapture -l`. Needs Screen Recording permission for the terminal.
import CoreGraphics

let pid = Int32(CommandLine.arguments.dropFirst().first ?? "") ?? 0
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = windows.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
let largest = mine.max { a, b in
    func area(_ w: [String: Any]) -> Double {
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return (b["Width"] ?? 0) * (b["Height"] ?? 0)
    }
    return area(a) < area(b)
}
if let n = largest?[kCGWindowNumber as String] as? Int { print(n) }
