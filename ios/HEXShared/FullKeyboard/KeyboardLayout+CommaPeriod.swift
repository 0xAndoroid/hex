import CoreGraphics

/// Settings › Labs › Comma and period keys: the keys one space bar gives up at its ends.
nonisolated extension KeyboardLayout {
    /// `space` with a letter-wide key taken out of its leading (a comma) or trailing (a period)
    /// end, and that key. nil where the bar would not still hold a letter-wide space after it.
    static func spaceBar(
        _ space: CGRect,
        takingPunctuation trailing: Bool,
        keyWidth: CGFloat,
        gap: CGFloat
    ) -> (space: CGRect, key: CGRect)? {
        // A bar left exactly a letter wide counts (to a thousandth of a point), however the
        // widths that made it round.
        guard space.width >= 2 * keyWidth + gap - 0.001 else { return nil }
        let remaining = space.width - keyWidth - gap
        if trailing {
            return (
                CGRect(x: space.minX, y: space.minY, width: remaining, height: space.height),
                CGRect(x: space.maxX - keyWidth, y: space.minY, width: keyWidth, height: space.height)
            )
        }
        return (
            CGRect(x: space.minX + keyWidth + gap, y: space.minY, width: remaining, height: space.height),
            CGRect(x: space.minX, y: space.minY, width: keyWidth, height: space.height)
        )
    }

    /// The joined keyboard's one space bar: a comma out of its leading end and a period out of
    /// its trailing one, where it still holds a letter-wide space after both. With `comma` off
    /// (Settings › Labs › No comma key) the period stays and the space bar keeps the comma's width;
    /// with `period` off (the Duo, whose row 3 has it: `duoRow3Period`) only the comma is drawn.
    static func addCommaPeriodKeys(
        to drawn: inout [(kind: KeyKind, row: Int, frame: CGRect, label: String, shifted: String?)],
        keyWidth: CGFloat,
        gap: CGFloat,
        comma: Bool,
        period: Bool
    ) {
        guard let i = drawn.firstIndex(where: { $0.kind == .space && $0.row == 3 }) else { return }
        var space = drawn[i].frame
        var marks: [(text: String, frame: CGRect)] = []
        for (mark, trailing) in [(".", true), (",", false)] where trailing ? period : comma {
            // All or none: a bar with room for one and not the other stays whole.
            guard let carved = spaceBar(space, takingPunctuation: trailing, keyWidth: keyWidth, gap: gap) else { return }
            space = carved.space
            marks.append((mark, carved.key))
        }
        drawn[i].frame = space
        for mark in marks {
            drawn.append((.character(mark.text), 3, mark.frame, mark.text, nil))
        }
    }

    /// The split keyboard's two bars: a comma out of the left half's leading end and a period
    /// out of the right half's trailing one, where each still holds a letter-wide space after.
    /// With `comma` off (Settings › Labs › No comma key) only the period is drawn, and with
    /// `period` off (row 3 has it: `duoRow3Period`) only the comma.
    static func addSplitCommaPeriodKeys(
        to drawn: inout [(kind: KeyKind, row: Int, frame: CGRect, label: String, rightHalf: Bool, shifted: String?)],
        keyWidth: CGFloat,
        gap: CGFloat,
        comma: Bool,
        period: Bool
    ) {
        for i in drawn.indices where drawn[i].kind == .space && drawn[i].row == 3 {
            let trailing = drawn[i].rightHalf
            guard trailing ? period : comma else { continue }
            guard let carved = spaceBar(drawn[i].frame, takingPunctuation: trailing, keyWidth: keyWidth, gap: gap)
            else { continue }
            let mark = trailing ? "." : ","
            drawn[i] = (.space, 3, carved.space, "space", trailing, nil)
            drawn.append((.character(mark), 3, carved.key, mark, trailing, nil))
        }
    }
}
