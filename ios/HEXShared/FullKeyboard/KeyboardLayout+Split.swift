import CoreGraphics

/// The split keyboard: each half laid out and tiled with its own touch targets.
extension KeyboardLayout {
    /// The split keyboard: the unsplit keyboard's rows cut down the middle, each half pushed to
    /// the keyboard's side with Apple's key sizes; two space bars filling row 4 up to the
    /// halves' inner edges, shift left of the left one when it isn't on row 3, and delete right
    /// of the right one, as on the Duo's joined keyboards (`duoBottomRow`), delete in the one
    /// place on every layout, page and field; and touch targets that tile each half but leave the middle to no key. No
    /// emoji key: its room is the left space bar's.
    static func buildSplitKeys(
        width: CGFloat,
        metrics m: KeyboardMetrics,
        layer: KeyboardLayer,
        field: KeyboardFieldKind,
        showsGlobe: Bool,
        inset: CGFloat,
        language: KeyboardLanguage,
        letters: KeyboardLetterLayout = .own,
        hexPlacement placement: HexKeyPlacement,
        commaPeriodKeys: Bool = false,
        noCommaKey: Bool = false
    ) -> (keys: [KeyboardKey], split: SplitGeometry) {
        typealias G = SplitGeometry
        let rows = characterRows(for: layer, language: language, letters: letters, noComma: noCommaKey)
        let shiftedSymbols = layer == .letters ? letters.shiftedSymbols : [:]
        let leadingKey = Self.duoRow3LeadingKey(layer: layer, posture: .unfoldedWide, language: language, letters: letters)
        let left = inset + m.side
        let right = width - inset - m.side
        let p = G.pitch

        func rowY(_ row: Int) -> CGFloat {
            if row == numberRowIndex { return m.stripArea + m.keysTop }
            return m.stripArea + m.keysTop + m.numberRowPitch + CGFloat(row) * (m.keyHeight + m.rowGap)
        }
        var drawn: [(kind: KeyKind, row: Int, frame: CGRect, label: String, rightHalf: Bool, shifted: String?)] = []
        func add(_ kind: KeyKind, row: Int, x: CGFloat, w: CGFloat, label: String, rightHalf: Bool, shifted: String? = nil) {
            let h = row == numberRowIndex ? m.numberRowHeight : m.keyHeight
            drawn.append((kind, row, CGRect(x: x, y: rowY(row), width: w, height: h), label, rightHalf, shifted))
        }
        /// One row's halves, `inset` in from each side: the left half from the keyboard's left
        /// side, the right half up to its right side. Returns the left half's inner edge and the
        /// right half's.
        func addRow(_ chars: [String], row: Int, inset: CGFloat = 0) -> (CGFloat, CGFloat) {
            let (l, r) = G.halves(chars)
            let rowLeadingKey = row == 2 ? leadingKey : nil
            let replacesFirstChar = rowLeadingKey?.kind == .shift && letters == .dvorak
            let prependsOnZeroInset = rowLeadingKey != nil && rowLeadingKey?.kind != .shift
            let leftChars = replacesFirstChar ? l.dropFirst() : l[...]
            let firstCharColumn = (replacesFirstChar || prependsOnZeroInset) ? 1 : 0
            if let key = rowLeadingKey {
                add(key.kind, row: row, x: left, w: G.keyWidth, label: key.label, rightHalf: false)
            }
            for (i, ch) in leftChars.enumerated() {
                add(.character(ch), row: row, x: left + inset + CGFloat(i + firstCharColumn) * p, w: G.keyWidth, label: ch, rightHalf: false, shifted: shiftedSymbols[ch])
            }
            let rStart = right - inset - CGFloat(r.count) * p + G.gap
            for (i, ch) in r.enumerated() {
                add(.character(ch), row: row, x: rStart + CGFloat(i) * p, w: G.keyWidth, label: ch, rightHalf: true, shifted: shiftedSymbols[ch])
            }
            return (left + inset + CGFloat(leftChars.count + firstCharColumn) * p - G.gap, rStart)
        }

        // The number row over row 1's halves: 1 to 5 and 6 to 0 (the 123 page's symbols alike).
        let numberRow = drawsNumberRow(m)
        if numberRow {
            _ = addRow(numberRowKeys(for: layer, language: language), row: numberRowIndex)
        }

        // Rows 1 to 3. On the letters page a row shorter than the longest sits in from each side
        // by half the difference in keys, as the unsplit keyboard centres it, so every row's
        // right half is the same distance from where it would join its left half
        // (`SplitGeometry.shift`) and the decoders read the halves as one keyboard. Rows of one
        // length make a straight grid (Dvorak's ten, ten and ten, with shift taking row 3's
        // leading `;` slot); QWERTY's ten, nine and seven step in half a key and a key and a
        // half, as on Apple's split keyboard. The 123 and #+= pages, which no decoder reads, keep
        // every row at the sides: a grid.
        let longest = rows.map(\.count).max() ?? 0
        let edges = rows.indices.map { row in
            let inset = layer == .letters ? CGFloat(longest - rows[row].count) / 2 * p : 0
            return addRow(rows[row], row: row, inset: inset)
        }
        let (leftEdge, rightEdge) = edges[0]
        if let period = Self.duoRow3Period(
            layer: layer, field: field, commaPeriodKeys: commaPeriodKeys, keys: drawn.map { ($0.kind, $0.row, $0.frame) },
            right: right, gap: G.gap
        ) {
            add(.character("."), row: 2, x: period.minX, w: period.width, label: ".", rightHalf: true)
        }

        // Row 4 fills each half: its space bars reach in as far as the furthest key of the rows
        // above (Russian's six-key halves, QWERTY's G and V half a key past its T).
        let innerLeftEnd = edges.map(\.0).max() ?? leftEdge
        let innerRightStart = edges.map(\.1).min() ?? rightEdge

        // Row 4, left half: the page key, the globe, shift if it isn't on row 3, then space.
        var x = left
        let switchKind: KeyKind = layer == .letters ? .layerSwitch(.numbers) : .layerSwitch(.letters)
        add(switchKind, row: 3, x: x, w: G.layerSwitchWidth, label: layer == .letters ? "123" : language.lettersKeyLabel, rightHalf: false)
        x += G.layerSwitchWidth + G.gap
        if showsGlobe {
            add(.globe, row: 3, x: x, w: G.smallKeyWidth, label: "globe", rightHalf: false)
            x += G.smallKeyWidth + G.gap
        }
        if leadingKey == nil {
            add(.shift, row: 3, x: x, w: G.keyWidth, label: "shift", rightHalf: false)
            x += G.keyWidth + G.gap
        }
        add(.space, row: 3, x: x, w: innerLeftEnd - x, label: "space", rightHalf: false)

        // Right half: a space bar from the inner end, the field's extras the page doesn't already
        // have (the letters' `.` is on row 3, or Dvorak's row 1, and the 123 page has `. / @`),
        // Hex (when it sits in the row), delete, one key wide, and return in the corner, as the joined keyboards order them.
        // Delete and return keep their places; the space bar keeps at least a key's width, and
        // where the extras and Hex would leave it less (a URL or email field), they narrow alike.
        let deleteX = right - G.returnWidth - G.gap - G.keyWidth
        let onPage = Set(drawn.filter { (0..<3).contains($0.row) }.map(\.kind))
        var between = field.keysRightOfSpace(width: G.smallKeyWidth).filter { !onPage.contains($0.0) }
        if !placement.isInStrip {
            between.append((.hex, G.smallKeyWidth, "hex"))
        }
        let room = deleteX - innerRightStart - CGFloat(between.count + 1) * G.gap
        let natural = between.reduce(0) { $0 + $1.1 }
        let scale = natural > 0 ? min(1, (room - G.keyWidth) / natural) : 1
        let spaceWidth = room - natural * scale
        add(.space, row: 3, x: innerRightStart, w: spaceWidth, label: "space", rightHalf: true)
        x = innerRightStart + spaceWidth + G.gap
        for (kind, w, label) in between {
            add(kind, row: 3, x: x, w: w * scale, label: label, rightHalf: true)
            x += w * scale + G.gap
        }
        add(.delete, row: 3, x: deleteX, w: G.keyWidth, label: "delete", rightHalf: true)
        add(.returnKey, row: 3, x: right - G.returnWidth, w: G.returnWidth, label: "return", rightHalf: true)

        // Settings › Labs › Comma and period keys: a comma just left of the left half's
        // space bar and, where row 3 has no room for it, a period just right of the right
        // half's, taking their width from the bars, where each still holds a letter-wide key
        // and a space besides it.
        if commaPeriodKeys {
            Self.addSplitCommaPeriodKeys(
                to: &drawn, keyWidth: G.keyWidth, gap: G.gap, comma: !noCommaKey,
                period: !onPage.contains(.character("."))
            )
        }

        // Touch targets: each half tiles from its side to half a gap past its inner key; the
        // middle between the halves is no key's.
        let top = m.stripArea - max(m.stripBottom, stripTouchBand)
        var keys: [KeyboardKey] = []
        for row in (numberRow ? [numberRowIndex] : []) + Array(0..<4) {
            let y0 = row == numberRowIndex || (row == 0 && !numberRow) ? top : rowY(row) - m.rowGap / 2
            let y1 = row == 3 ? m.totalHeight : rowY(row == numberRowIndex ? 0 : row + 1) - m.rowGap / 2
            for half in [false, true] {
                let items = drawn.filter { $0.row == row && $0.rightHalf == half }.sorted { $0.frame.minX < $1.frame.minX }
                for (i, item) in items.enumerated() {
                    let x0 = i == 0 ? (half ? item.frame.minX - G.gap / 2 : 0) : (items[i - 1].frame.maxX + item.frame.minX) / 2
                    let x1 = i == items.count - 1 ? (half ? width : item.frame.maxX + G.gap / 2) : (item.frame.maxX + items[i + 1].frame.minX) / 2
                    var hit = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                    if row == 3, Self.duoUsesDeleteSpaceBoundary(posture: .unfoldedWide) {
                        if item.kind == .space, i + 1 < items.count, items[i + 1].kind == .delete {
                            hit.size.width = items[i + 1].frame.minX + items[i + 1].frame.width * Self.duoDeleteSpaceFraction - hit.minX
                        } else if item.kind == .delete, i > 0, items[i - 1].kind == .space {
                            let boundary = item.frame.minX + item.frame.width * Self.duoDeleteSpaceFraction
                            let maxX = hit.maxX
                            hit.origin.x = boundary
                            hit.size.width = maxX - boundary
                        }
                    }
                    keys.append(KeyboardKey(
                        kind: item.kind,
                        row: row,
                        frame: item.frame,
                        hitFrame: hit,
                        label: item.label,
                        shifted: item.shifted
                    ))
                }
            }
        }
        if placement.isInStrip {
            keys.append(stripHexKey(width: width, metrics: m, inset: inset, placement: placement))
        }
        let (l0, r0) = G.halves(rows[0])
        let shift = rightEdge - (l0.last == r0.first ? leftEdge - G.keyWidth : leftEdge + G.gap)
        let joins = edges.enumerated().map { row, ends in
            let band = keys.first { $0.row == row }?.hitFrame ?? .zero
            return G.Join(leftEnd: ends.0, rightStart: ends.1, minY: band.minY, maxY: band.maxY)
        }
        return (keys, SplitGeometry(leftEdge: leftEdge, rightEdge: rightEdge, shift: shift, joins: joins))
    }
}
