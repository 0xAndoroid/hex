import CoreGraphics

/// Row 4 of the Duo's joined keyboards (folded, either way up; unfolded and turned; and
/// unfolded upright with Settings › Labs › Join the keyboard when unfolded), where delete sits
/// (and shift only when `duoPutsShiftOnRow3` is false), as on the split keyboard (`buildSplitKeys`).
nonisolated extension KeyboardLayout {
    /// Where the Duo's letters page puts its `.` (a web search, URL or email field's, or Labs ›
    /// Comma and period keys'): row 3's right end, mirroring shift at its left one, in the room
    /// delete leaves by sitting on row 4. nil where the page wants no `.`, its rows have one
    /// (Dvorak's row 1), or row 3 has no key's width free there.
    static func duoRow3Period(
        layer: KeyboardLayer,
        field: KeyboardFieldKind,
        commaPeriodKeys: Bool,
        keys: [(kind: KeyKind, row: Int, frame: CGRect)],
        right: CGFloat,
        gap: CGFloat
    ) -> CGRect? {
        let period = KeyKind.character(".")
        guard layer == .letters,
              commaPeriodKeys || field.keysRightOfSpace(width: 0).contains(where: { $0.0 == period }),
              !keys.contains(where: { $0.kind == period }),
              let last = keys.filter({ $0.row == 2 }).map(\.frame).max(by: { $0.maxX < $1.maxX }),
              right - last.width >= last.maxX + gap - 0.001
        else { return nil }
        return CGRect(x: right - last.width, y: last.minY, width: last.width, height: last.height)
    }

    /// Row 4 on row 1's ten columns (`pitch` from `left`): the page key (123, or ABC on the 123
    /// pages) on the first and the globe on the second, or with no globe the emoji key there,
    /// or with neither the page key on both; shift on the third when `shiftOnBottomRow` is true,
    /// otherwise that column goes to space. Delete's slot is the eighth column and half the ninth,
    /// return the rest, one and a half letters each; the space bar runs up to delete, which keeps
    /// the outer two thirds of its slot (`duoDeleteSpaceFraction`), so the bar takes the third
    /// beside it. Delete is the same keycap in every language, layout, page and field. The Hex key, where Settings ›
    /// Keyboard › Hex key puts it in the row, and a field's extras the page's rows don't have
    /// (`/` in a URL field, `@` in an email field; `.` is on row 3, `duoRow3Period`) take a
    /// column each from the space bar, which keeps at least one.
    static func duoBottomRow(
        layer: KeyboardLayer,
        field: KeyboardFieldKind,
        showsGlobe: Bool,
        showsEmoji: Bool,
        hexPlacement placement: HexKeyPlacement,
        lettersLabel: String,
        onPage: Set<KeyKind>,
        shiftOnBottomRow: Bool,
        left: CGFloat,
        right: CGFloat,
        pitch: CGFloat,
        gap: CGFloat
    ) -> [(kind: KeyKind, x: CGFloat, width: CGFloat, label: String)] {
        let keyWidth = pitch - gap
        func column(_ index: CGFloat) -> CGFloat { left + index * pitch }
        var row: [(kind: KeyKind, x: CGFloat, width: CGFloat, label: String)] = []

        let slot: (KeyKind, String)? = showsGlobe ? (.globe, "globe") : showsEmoji ? (.emoji, "emoji") : nil
        let page: (KeyKind, String) = layer == .letters ? (.layerSwitch(.numbers), "123") : (.layerSwitch(.letters), lettersLabel)
        row.append((page.0, column(0), (slot == nil ? 2 : 1) * pitch - gap, page.1))
        if let slot { row.append((slot.0, column(1), keyWidth, slot.1)) }
        if shiftOnBottomRow {
            row.append((.shift, column(2), keyWidth, "shift"))
        }

        var spaceX = column(shiftOnBottomRow ? 3 : 2)
        if placement == .leftOfSpace {
            row.append((.hex, spaceX, keyWidth, "hex"))
            spaceX += pitch
        }
        let deleteWidth = (1.5 * pitch - gap) * (1 - duoDeleteSpaceFraction)
        let deleteX = column(8.5) - gap - deleteWidth
        var trailing = field.keysRightOfSpace(width: keyWidth).filter { !onPage.contains($0.0) }
        if placement == .rightOfSpace { trailing.append((.hex, keyWidth, "hex")) }
        // Two extras and the Hex key leave the bar one column, the least it gets.
        let spaceWidth = deleteX - spaceX - CGFloat(trailing.count) * pitch - gap
        row.append((.space, spaceX, spaceWidth, "space"))
        var x = spaceX + spaceWidth + gap
        for (kind, width, label) in trailing {
            row.append((kind, x, width, label))
            x += width + gap
        }
        row.append((.delete, deleteX, deleteWidth, "delete"))
        row.append((.returnKey, column(8.5), right - column(8.5), "return"))
        return row
    }
}
