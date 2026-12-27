import UIKit
import XCTest
@testable import HEX

extension FullKeyboardEngineTests {
    private func select(_ character: Character, after prefix: String, before suffix: String = "") {
        final class SelectedCharacter: FixtureTextTarget {
            override var documentContextBeforeInput: String? {
                super.documentContextBeforeInput.map { String($0.dropLast(selectedText?.count ?? 0)) }
            }

            override func deleteBackward() {
                selectedText = nil
                super.deleteBackward()
            }

            override func insertText(_ inserted: String) {
                if selectedText != nil { deleteBackward() }
                super.insertText(inserted)
            }
        }
        target = SelectedCharacter(text: prefix + String(character) + suffix)
        target.adjustTextPosition(byCharacterOffset: -suffix.count)
        target.selectedText = String(character)
        engine = FullKeyboardEngine(suggestionExecution: .immediate, target: target, autocorrect: engine.autocorrect)
        engine.clock = { [unowned self] in self.now }
        engine.configureForField()
    }

    func testSpaceReplacesOnlyTheSelectionAfterATypo() {
        select("X", after: "teh")
        tap(.space)
        XCTAssertEqual(target.text, "teh ")
    }

    func testSpaceReplacesTheSelectionEvenBeforeAnExistingSpace() {
        select("X", after: "1", before: " next")
        tap(.space)
        XCTAssertEqual(target.text, "1  next")
        now += 0.1
        tap(.space)
        XCTAssertEqual(target.text, "1   next", "fast repeat space after replacing selection before whitespace inserts another space")
    }

    func testSpaceCorrectsInsideSingleQuotes() {
        target.insertText("say 'teh'")
        tap(.space)
        XCTAssertEqual(target.text, "say 'the' ")
        target.smartQuotesType = .yes
        keys("'teh' ")
        XCTAssertEqual(target.text, "say 'the' ‘the’ ")
    }

    func testHyphenAfterDeletingASelectionKeepsThePrecedingDigit() {
        select("2", after: "A-1")
        target.smartDashesType = .yes
        tap(.layerSwitch(.numbers))
        tap(.delete)
        XCTAssertEqual(target.text, "A-1")
        engine.textDidChange()
        now += 0.2
        tap(.character("-"))
        XCTAssertEqual(target.text, "A-1-")
    }

    func testSpaceCorrectsInsideCurlyQuotesWhileTheHostLagsDelete() {
        target = LaggingField(text: "say ‘teh’x")
        target.insertText(" next")
        target.adjustTextPosition(byCharacterOffset: -5)
        engine = FullKeyboardEngine(suggestionExecution: .immediate, target: target, autocorrect: engine.autocorrect)
        engine.clock = { [unowned self] in self.now }
        engine.configureForField()
        tap(.delete)
        tap(.space)
        XCTAssertEqual(target.text, "say ‘the’  next")
    }

    func testSpaceReplacesNoQuoteWhenTheHostHidesItsStyle() {
        let field = LaggingField(text: " next")
        field.lag = .nothing
        field.adjustTextPosition(byCharacterOffset: -5)
        engine = FullKeyboardEngine(suggestionExecution: .immediate, target: field, autocorrect: engine.autocorrect)
        engine.clock = { [unowned self] in self.now }
        engine.configureForField()
        engine.insert("say ‘teh’x", source: "key")
        tap(.delete)
        tap(.space)
        tap(.delete)
        tap(.space)
        XCTAssertEqual(field.text, "say ‘teh’  next")
    }

    func testNextWordKeepsTheFinishedWordWhileTheHostLagsTheHeldSpace() throws {
        target = LaggingField(text: "the quick ")
        target.insertText(" fox")
        target.adjustTextPosition(byCharacterOffset: -4)
        engine = FullKeyboardEngine(suggestionExecution: .immediate, target: target, autocorrect: engine.autocorrect)
        engine.letterOdds = try XCTUnwrap(TypingDecoderModel.bundled("en"))
        engine.configureForField()
        engine.acceptSuggestion(suggestion("thank"))
        XCTAssertEqual(target.text, "the quick thank fox")
        XCTAssertTrue(engine.spacePending)
        let you = try XCTUnwrap(engine.suggestions.first { $0.kind == .nextWord && $0.replacement == "you" })
        engine.acceptSuggestion(you)
        XCTAssertEqual(target.text, "the quick thank you fox")
    }

    func testExplicitSpaceBeforeWhitespaceWorksWhileHostLagsAndEchoes() {
        let field = LaggingField(text: "tooth")
        field.insertText(" toto")
        field.adjustTextPosition(byCharacterOffset: -5)
        target = field
        engine = FullKeyboardEngine(suggestionExecution: .immediate, target: field, autocorrect: engine.autocorrect)
        engine.clock = { [unowned self] in self.now }
        engine.configureForField()

        tap(.space)
        XCTAssertEqual(field.text, "tooth  toto")
        // Late echo reporting pre-insert context while host is behind.
        engine.textDidChange()

        now += 0.1
        tap(.space)
        XCTAssertEqual(field.text, "tooth   toto", "fast repeat space while host lags inserts another space, not a period")
        engine.textDidChange()

        now += 0.1
        tap(.space)
        XCTAssertEqual(field.text, "tooth    toto")
    }
}
