import Testing
@testable import YascribeApp

// Zimny AppleSpell: pierwsze odpowiedzi „wszystko poprawne" (nil = słownik nie rozpoznał słowa-sondy).

@Test func spellingWaitsForColdCheckerThenAnswers() {
    var answers: [Bool?] = [nil, nil, false]
    var waits = 0
    let result = SystemSpelling.answer(check: { answers.removeFirst() }, wait: { waits += 1 })
    #expect(result == false)
    #expect(waits == 2)
}

@Test func unavailableSpellingCountsAsMisspelled() {
    var checks = 0
    let result = SystemSpelling.answer(attempts: 3, check: { checks += 1; return nil }, wait: {})
    #expect(result == true)
    #expect(checks == 3)
}
