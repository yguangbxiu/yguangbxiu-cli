import Foundation

/// All quote UI strings go through here so the feature follows the app's
/// language instead of being English-only. Keys live in the package's
/// `Localizable.strings` (en + zh-Hans).
enum QuoteL10n {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .ygbxResources, value: key, comment: "")
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: text(key), arguments: args)
    }
}
