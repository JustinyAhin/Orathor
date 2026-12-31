import Foundation

enum TinyASRLanguage: String, CaseIterable {
    case french = "fr"
    case english = "en"
    case german = "de"
    case italian = "it"
    case portuguese = "pt"
    case spanish = "es"

    var label: String { String(describing: self).capitalized }

    var model: String {
        switch self {
        case .french, .german: "fr-de"
        case .english, .italian, .portuguese, .spanish: "en-es-it-pt"
        }
    }
}
