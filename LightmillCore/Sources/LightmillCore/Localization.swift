import Foundation

#if canImport(Darwin)
/// Text people see, in their language, from LightmillCore's string catalog
/// (Resources/Localizable.xcstrings). The compiler collects every string passed here into
/// the catalog (tools/i18n/sync.py).
func localized(_ text: String.LocalizationValue, comment: StaticString? = nil) -> String {
    String(localized: text, bundle: .module, comment: comment)
}
#else
/// Elsewhere (Linux, which has only the command-line tool), the English text.
func localized(_ text: String, comment: StaticString? = nil) -> String { text }
#endif
