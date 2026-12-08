import AppKit

/// Słownik systemowy dla `CorrectionGuard`: słowo jest błędne, gdy jest błędne w polskim I w angielskim słowniku.
/// shortcut: tylko pl i en (główne języki spotkań); w innych językach oryginał też jest „błędny", więc kontrola nic nie cofa.
enum SystemSpelling {
    static let languages = ["pl", "en"]
    /// Słowo spoza każdego słownika. Zmierzone 2026-12-08: pierwsze wywołanie po starcie AppleSpell uznaje każde słowo
    /// (także to) za poprawne, po ~0,1 s słownik odpowiada normalnie.
    static let probeWord = "qzxwvkjh"

    /// `NSSpellChecker` używamy na głównym wątku (korekta działa poza nim; z głównego nie czekamy sami na siebie).
    /// Poza głównym wątkiem zimny słownik dostaje do ~3 s; z głównego jedna próba.
    @Sendable static func isMisspelled(_ word: String) -> Bool {
        func check() -> Bool? {
            func misspelled(_ w: String) -> Bool {
                let checker = NSSpellChecker.shared
                return languages.allSatisfy {
                    checker.checkSpelling(of: w, startingAt: 0, language: $0, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
                        .location != NSNotFound
                }
            }
            return probed(word, misspelled: misspelled)
        }
        if Thread.isMainThread { return answer(attempts: 1, check: check, wait: {}) }
        return answer(check: { DispatchQueue.main.sync(execute: check) }, wait: { Thread.sleep(forTimeInterval: 0.15) })
    }

    /// Odpowiedź słownika albo `nil`, gdy nie rozpoznaje słowa-sondy (zimny AppleSpell).
    static func probed(_ word: String, misspelled: (String) -> Bool) -> Bool? {
        misspelled(probeWord) ? misspelled(word) : nil
    }

    /// `check` zwraca `nil`, gdy słownik jeszcze nie odpowiada (nie rozpoznaje `probeWord`). Niedostępny po wszystkich próbach =
    /// „błędne": sugestie Aliasów nie znikają jako „zwykłe słowa", a `CorrectionGuard` niczego nie cofa (oryginał też „błędny").
    static func answer(attempts: Int = 20, check: () -> Bool?, wait: () -> Void) -> Bool {
        for attempt in 1...attempts {
            if let result = check() { return result }
            if attempt < attempts { wait() }
        }
        return true
    }
}
