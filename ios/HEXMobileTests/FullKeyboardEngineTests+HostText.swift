import UIKit
import XCTest
@testable import HEX

extension FullKeyboardEngineTests {
    func testHyphenAfterDeletingASelectionKeepsThePrecedingDigit() {
        final class SelectedDigit: FixtureTextTarget {
            override var documentContextBeforeInput: String? {
                super.documentContextBeforeInput.map { String($0.dropLast(selectedText?.count ?? 0)) }
            }

            override func deleteBackward() {
                selectedText = nil
                super.deleteBackward()
            }
        }
        target = SelectedDigit(text: "A-12")
        target.selectedText = "2"
        target.smartDashesType = .yes
        engine = FullKeyboardEngine(suggestionExecution: .immediate, target: target, autocorrect: engine.autocorrect)
        engine.clock = { [unowned self] in self.now }
        engine.configureForField()
        tap(.layerSwitch(.numbers))
        tap(.delete)
        XCTAssertEqual(target.text, "A-1")
        engine.textDidChange()
        now += 0.2
        tap(.character("-"))
        XCTAssertEqual(target.text, "A-1-")
    }

    func testNextWordKeepsTheFinishedWordWhileTheHostLagsTheHeldSpace() throws {
        target = LaggingField(text: "the quick thank")
        target.insertText(" fox")
        target.adjustTextPosition(byCharacterOffset: -4)
        engine = FullKeyboardEngine(suggestionExecution: .immediate, target: target, autocorrect: engine.autocorrect)
        engine.letterOdds = try XCTUnwrap(TypingDecoderModel.bundled("en"))
        engine.configureForField()
        tap(.space)
        XCTAssertEqual(target.text, "the quick thank fox")
        let you = try XCTUnwrap(engine.suggestions.first { $0.kind == .nextWord && $0.replacement == "you" })
        engine.acceptSuggestion(you)
        XCTAssertEqual(target.text, "the quick thank you fox")
    }
}
