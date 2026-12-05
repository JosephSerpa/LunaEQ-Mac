import Foundation

/// Texto en español o inglés según el idioma del sistema.
let isSpanish: Bool = {
    let lang = Locale.preferredLanguages.first ?? "es"
    return !lang.hasPrefix("en")
}()

@inline(__always)
func L(_ es: String, _ en: String) -> String { isSpanish ? es : en }
