import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Whether a text field has the keyboard. Single-key shortcuts held by a view around the
/// field see its keys first, so they stand aside: the keys type.
@MainActor
enum TextEntry {
    static var active: Bool {
        #if os(macOS)
        NSApp.keyWindow?.firstResponder is NSText
        #else
        false
        #endif
    }
}

/// Keyboard culling, on the Mac and on iPad with a keyboard (Lightroom's keys, which
/// most photographers already know):
/// 0–5 rating, X reject, U un-reject, 6–9 colour labels (red, yellow, green, blue),
/// ← → previous / next.
struct CullingKeys: ViewModifier {
    let library: Library
    let targets: () -> [String]
    var previous: () -> Void = {}
    var next: () -> Void = {}
    /// Whether the view takes the keyboard itself. Develop gives it to a view inside
    /// instead: giving the keyboard to a view hands it to the first text field within.
    var focusable = true

    func body(content: Content) -> some View {
        content
            .focusable(focusable)
            .focusEffectDisabled()
            .onKeyPress(characters: .decimalDigits) { press in
                guard !TextEntry.active, let digit = press.characters.first?.wholeNumberValue else { return .ignored }
                switch digit {
                case 0...5: library.setRating(digit, for: targets())
                case 6...9: library.toggleColorLabel(digit - 6, for: targets())
                default: return .ignored
                }
                return .handled
            }
            .onKeyPress("x") { guard !TextEntry.active else { return .ignored }; library.setRejected(true, for: targets()); return .handled }
            .onKeyPress("u") { guard !TextEntry.active else { return .ignored }; library.setRejected(false, for: targets()); return .handled }
            .onKeyPress(.leftArrow) { guard !TextEntry.active else { return .ignored }; previous(); return .handled }
            .onKeyPress(.rightArrow) { guard !TextEntry.active else { return .ignored }; next(); return .handled }
    }
}

extension View {
    func cullingKeys(_ library: Library, targets: @escaping () -> [String],
                     previous: @escaping () -> Void = {}, next: @escaping () -> Void = {},
                     focusable: Bool = true) -> some View {
        modifier(CullingKeys(library: library, targets: targets, previous: previous, next: next, focusable: focusable))
    }
}
