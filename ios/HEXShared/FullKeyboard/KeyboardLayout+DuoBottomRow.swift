import CoreGraphics

/// Row 4 of the Duo's joined keyboards (folded, either way up; unfolded and turned; and
/// unfolded upright with Settings › Labs › Join the keyboard when unfolded), where shift and
/// delete are, as on the split keyboard (`buildSplitKeys`).
nonisolated extension KeyboardLayout {
    /// Row 4 on row 1's ten columns (`pitch` from `left`): the page key (123, or ABC on the 123
    /// pages) on the first and the globe on the second, or with no globe the emoji key there,
    /// or with neither the page key on both; shift (on the 123 pages, #+= or 123) on the third,
    /// one letter wide — omitted when `shiftOnRow3` puts shift in Dvorak's row-3 `;` slot,
    /// giving that column to the space bar; the space bar up to the eighth column (fourth to
    /// seventh with shift on row 4, third to seventh when shift is on row 3); delete on the
    /// eighth and half the ninth and return on the rest, one and a half letters each. Delete is
    /// where it is in every language, layout, page and field. The Hex key, where Settings ›
    /// Keyboard › Hex key puts it in the row, and a field's extras the page's rows don't have
    /// (`.` `/` in a URL field, `@` `.` in an email field, `.` in a web search field) take a
    /// column each from the space bar, which keeps at least one.
    static func duoBottomRow(
        layer: KeyboardLayer,
        field: KeyboardFieldKind,
        showsGlobe: Bool,
        showsEmoji: Bool,
        hexPlacement placement: HexKeyPlacement,
        lettersLabel: String,
        onPage: Set<KeyKind>,
        shiftOnRow3: Bool = false,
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
        let hasThumb = !(shiftOnRow3 && layer == .letters)
        if hasThumb {
            let thumb: (KeyKind, String) = switch layer {
            case .letters: (.shift, "shift")
            case .numbers: (.layerSwitch(.symbols), "#+=")
            case .symbols: (.layerSwitch(.numbers), "123")
            }
            row.append((thumb.0, column(2), keyWidth, thumb.1))
        }

        var spaceX = column(hasThumb ? 3 : 2)
        if placement == .leftOfSpace {
            row.append((.hex, spaceX, keyWidth, "hex"))
            spaceX += pitch
        }
        let deleteX = column(7)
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
        row.append((.delete, deleteX, 1.5 * pitch - gap, "delete"))
        row.append((.returnKey, column(8.5), right - column(8.5), "return"))
        return row
    }
}
