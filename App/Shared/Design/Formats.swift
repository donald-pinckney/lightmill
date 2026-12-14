import Foundation

/// Numbers as Lightmill shows them, in the person's own number format (a decimal comma
/// where that's what they use). Units are localized with the text around them.
enum Formats {
    /// `v` with `digits` after the point; `signed` puts + on positive numbers (and zero).
    static func number(_ v: Float, digits: Int, signed: Bool = false) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(digits))
        return Double(v).formatted(signed ? style.sign(strategy: .always(includingZero: true)) : style)
    }

    /// Exposure in stops: "+0.85 EV".
    static func ev(_ v: Float, digits: Int = 2) -> String {
        String(localized: "\(number(v, digits: digits, signed: true)) EV", comment: "An exposure value, in stops")
    }

    /// `v` as a percentage, where 1 is 100%: "45%", or "+45%" when `signed`.
    static func percent(_ v: Float, signed: Bool = false) -> String {
        let style = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(0))
        return Double(v).formatted(signed ? style.sign(strategy: .always(includingZero: true)) : style)
    }

    /// An angle in degrees: "+12°".
    static func degrees(_ v: Float, digits: Int = 0, signed: Bool = true) -> String {
        String(localized: "\(number(v, digits: digits, signed: signed))°", comment: "An angle, in degrees")
    }

    /// A color temperature: "5,003 K".
    static func kelvin(_ v: Float) -> String {
        String(localized: "\(number(v, digits: 0)) K", comment: "A color temperature, in kelvin")
    }

    /// A length on the photo: "2.0 px".
    static func pixels(_ v: Float, digits: Int = 1) -> String {
        String(localized: "\(number(v, digits: digits)) px", comment: "A length, in pixels")
    }
}

extension LocalizedStringResource {
    /// Text that's already in the person's language (a name they gave something, or text
    /// the engine localized), where a localized string is expected.
    static func verbatim(_ text: String) -> LocalizedStringResource { "\(text)" }
}
