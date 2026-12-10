import SwiftUI

/// Keyboard culling, on the Mac and on iPad with a keyboard (Lightroom's keys, which
/// most photographers already know):
/// 0–5 rating, X reject, U un-reject, 6–9 colour labels (red, yellow, green, blue),
/// ← → previous / next.
struct CullingKeys: ViewModifier {
    let library: Library
    let targets: () -> [String]
    var previous: () -> Void = {}
    var next: () -> Void = {}

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(characters: .decimalDigits) { press in
                guard let digit = press.characters.first?.wholeNumberValue else { return .ignored }
                switch digit {
                case 0...5: library.setRating(digit, for: targets())
                case 6...9: library.toggleColorLabel(digit - 6, for: targets())
                default: return .ignored
                }
                return .handled
            }
            .onKeyPress("x") { library.setRejected(true, for: targets()); return .handled }
            .onKeyPress("u") { library.setRejected(false, for: targets()); return .handled }
            .onKeyPress(.leftArrow) { previous(); return .handled }
            .onKeyPress(.rightArrow) { next(); return .handled }
    }
}

extension View {
    func cullingKeys(_ library: Library, targets: @escaping () -> [String],
                     previous: @escaping () -> Void = {}, next: @escaping () -> Void = {}) -> some View {
        modifier(CullingKeys(library: library, targets: targets, previous: previous, next: next))
    }
}
