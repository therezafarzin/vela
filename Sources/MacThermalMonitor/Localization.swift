import SwiftUI
import MTMCore

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, fa
    var id: String { rawValue }
    var resolved: AppLanguage {
        self == .system ? (Locale.preferredLanguages.first?.hasPrefix("fa") == true ? .fa : .en) : self
    }
    var locale: Locale { Locale(identifier: resolved == .fa ? "fa_IR" : "en_US") }
    var layoutDirection: LayoutDirection { resolved == .fa ? .rightToLeft : .leftToRight }
}

/// English source strings are the keys; `fa.lproj/Localizable.strings` provides Persian.
final class Localizer: @unchecked Sendable {
    static let shared = Localizer()
    private(set) var language: AppLanguage = .system
    private var bundle: Bundle = Bundle.module

    func apply(_ lang: AppLanguage) {
        language = lang
        let code = lang.resolved.rawValue
        if let path = Bundle.module.path(forResource: code, ofType: "lproj"), let b = Bundle(path: path) { bundle = b }
        else { bundle = Bundle.module }
        Fmt.locale = lang.locale
    }
    func string(_ key: String) -> String { bundle.localizedString(forKey: key, value: key, table: nil) }
}

func L(_ key: String) -> String { Localizer.shared.string(key) }
func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: Localizer.shared.string(key), locale: Localizer.shared.language.locale, arguments: args)
}
