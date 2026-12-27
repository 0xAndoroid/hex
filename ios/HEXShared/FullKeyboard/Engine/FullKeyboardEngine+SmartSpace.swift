import Foundation

/// Automatic spacing after a picked suggestion mid-sentence, where the text after the cursor
/// already starts with a space or a closing mark, and after a word before a closing mark. A
/// picked suggestion types no second space there: the space is held (`spacePending`), and goes
/// in only if the next key starts another word, as a swiped word's does (`spaceAfterSwipedWord`).
/// "brown" in "brown fox" selected and "black" picked reads "black fox"; "cat" next reads "black
/// cat fox". A mark goes against the word ("black, fox"), delete takes the held space back (so
/// an autocorrection's or emoji pick's revert follows as after a typed space, `offeringRevert`),
/// and moving the cursor drops it.
///
/// Explicit space-bar taps before existing horizontal whitespace always insert a space
/// immediately, matching Apple's keyboard (black box, iOS 27.2, a UITextField: typing a word
/// and pressing Space before an existing space inserts " "). Before a closing mark, typed and
/// suggestion paths keep holding their space as before.
@MainActor
extension FullKeyboardEngine {
    /// Marks a space never goes before: closing punctuation, quotes and apostrophes.
    static let closingMarks: Set<Character> = SmartPunctuation.closingMarks
    /// French puts a space before these (`FrenchSpacing`), so there they take it as usual.
    static let frenchSpacedMarks: Set<Character> = ["?", "!", ";", ":", "»"]

    /// Whether the text after the cursor starts with horizontal whitespace (not a line break).
    var textAfterIsSpace: Bool {
        guard let first = target.documentContextAfterInput?.first else { return false }
        return first.isWhitespace && !first.isNewline
    }

    /// Whether the text after the cursor starts with a closing mark that takes no space before it.
    var textAfterIsClosingMark: Bool {
        guard let first = target.documentContextAfterInput.map(SmartPunctuation.plain)?.first,
              !first.isWhitespace, Self.closingMarks.contains(first) else { return false }
        let french = [KeyboardLanguage.french, .frenchCanadian, .frenchSwiss].contains(layout.language)
        return !(french && Self.frenchSpacedMarks.contains(first))
    }

    /// Whether the text after the cursor starts with what an automatic space after a word
    /// would double: horizontal whitespace (not a line break) or a closing mark.
    var textAfterSeparates: Bool {
        textAfterIsSpace || textAfterIsClosingMark
    }

    /// Whether the space bar holds its space rather than typing it: right after a word, before
    /// a closing mark. Explicit taps before existing horizontal whitespace always insert a space.
    var holdsTypedSpace: Bool {
        guard let last = typingContext?.last, last.isLetter || last.isNumber else { return false }
        return textAfterIsClosingMark
    }

    /// Whether a held space waits for the next key: nothing has changed since it was held.
    var spacePending: Bool {
        guard let held = suggestionSpaceBefore, held.last?.isWhitespace == false else { return false }
        return held == typingContext && textAfterSeparates
    }

    /// The text before the cursor as the strip reads it: with a held space, as after a typed
    /// one, so the strip offers the next word rather than the word just finished.
    var stripBefore: String? {
        spacePending ? typingContext.map { $0 + " " } : typingContext
    }

    /// Holds the space after the word just finished, until the next key. The space bar's
    /// counts as a space for the keys' page too: 123 goes back to ABC.
    func holdSpaceAfterWord(spaceBar: Bool = false) {
        suggestionSpaceBefore = typingContext
        if spaceBar {
            layerState.didInsert(" ", field: field)
            rebuildLayoutIfNeeded()
        }
        refreshSuggestions()
    }

    /// Types the held space before a pick from the strip, which then offers the next word:
    /// the pick goes in after it, as after a typed space, never in the finished word's place.
    func typeHeldSpace(before suggestion: KeyboardSuggestion) {
        guard spacePending,
              suggestion.kind != .revert,
              !isRetroactiveReapplySuggestion(suggestion),
              suggestions.contains(suggestion) else { return }
        suggestionSpaceBefore = nil
        typingLog?.edit("insert", [
            TypingLogField("inserted", .string(" ")),
            TypingLogField("src", .string("held_space")),
        ])
        rememberTypingContext(before: typingContext, inserted: " ")
        withOwnEdit { target.insertText(" ") }
    }

    /// Types a picked suggestion's word and the space after it, held where the text after the
    /// cursor separates it already (`textAfterSeparates`).
    func insertPicked(_ word: String) {
        retroactiveRepair.clearTransient()
        let holds = textAfterSeparates
        insert(holds ? word : word + " ", source: nil)
        if holds {
            holdSpaceAfterWord()
        } else {
            suggestionSpaceBefore = typingContext
        }
        typingLog?.context("suggestion")
    }

    /// Types the held space before `text`, the next key, when it starts another word (anything
    /// that does not attach to the previous word); else a swiped word's (`spaceAfterSwipedWord`).
    func spaceBeforeNextWord(_ text: String) {
        guard spacePending, let first = text.first, !Self.attachesAfterWord(first, before: typingContext) else {
            return spaceAfterSwipedWord(before: text)
        }
        retroactiveRepair.clearTransient()
        suggestionSpaceBefore = nil
        typingLog?.edit("insert", [
            TypingLogField("inserted", .string(" ")),
            TypingLogField("src", .string("held_space")),
        ])
        rememberTypingContext(before: typingContext, inserted: " ")
        withOwnEdit { target.insertText(" ") }
        if shift.state == .off { refreshAutoCapitalization() }
    }

    /// Delete right after a held space takes it back and deletes nothing. True when it did.
    func dropsHeldSpace() -> Bool {
        guard spacePending else { return false }
        retroactiveRepair.clearTransient()
        suggestionSpaceBefore = nil
        typingLog?.edit("delete", [
            TypingLogField("deletedCount", .int(0)),
            TypingLogField("src", .string("held_space")),
        ])
        refreshSuggestions()
        onChange?()
        return true
    }
}
