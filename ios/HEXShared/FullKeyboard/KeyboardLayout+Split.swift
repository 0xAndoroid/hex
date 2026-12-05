import CoreGraphics

/// The split keyboard: each half laid out and tiled with its own touch targets.
extension KeyboardLayout {
    /// The split keyboard: the unsplit keyboard's rows cut down the middle, each half pushed to
    /// the keyboard's side with Apple's key sizes; shift (or the 123 pages' page key) and delete
    /// as thumb keys at row 4's inner ends, delete in the one place on every layout and page;
    /// two space bars; and touch targets that tile each half but leave the middle to no key. No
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
        commaPeriodKeys: Bool = false
    ) -> (keys: [KeyboardKey], split: SplitGeometry) {
        typealias G = SplitGeometry
        let rows = characterRows(for: layer, language: language, letters: letters)
        let shiftedSymbols = layer == .letters ? letters.shiftedSymbols : [:]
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
            for (i, ch) in l.enumerated() {
                add(.character(ch), row: row, x: left + inset + CGFloat(i) * p, w: G.keyWidth, label: ch, rightHalf: false, shifted: shiftedSymbols[ch])
            }
            let rStart = right - inset - CGFloat(r.count) * p + G.gap
            for (i, ch) in r.enumerated() {
                add(.character(ch), row: row, x: rStart + CGFloat(i) * p, w: G.keyWidth, label: ch, rightHalf: true, shifted: shiftedSymbols[ch])
            }
            return (left + inset + CGFloat(l.count) * p - G.gap, rStart)
        }

        // The number row: 1 to 5 and 6 to 0 over row 1's halves.
        let numberRow = drawsNumberRow(m, layer: layer)
        if numberRow {
            _ = addRow(numberRowDigits, row: numberRowIndex)
        }

        // Rows 1 to 3. On the letters page a row shorter than the longest sits in from each side
        // by half the difference in keys, as the unsplit keyboard centres it, so every row's
        // right half is the same distance from where it would join its left half
        // (`SplitGeometry.Join`) and the decoders read the halves as one keyboard. Rows of one
        // length make a straight grid (Dvorak's ten, ten and ten); QWERTY's ten, nine and seven
        // step in half a key and a key and a half, as on Apple's split keyboard. The 123 and #+=
        // pages, which no decoder reads, keep every row at the sides: a grid.
        let longest = rows.map(\.count).max() ?? 0
        let edges = rows.indices.map { row in
            let inset = layer == .letters ? CGFloat(longest - rows[row].count) / 2 * p : 0
            return addRow(rows[row], row: row, inset: inset)
        }
        let (leftEdge, rightEdge) = edges[0]

        // Row 4's halves are five columns wide whatever rows 1 to 3 hold (the six-key halves of
        // German's, the Nordic, Russian and Ukrainian layouts reach a column further in), so its
        // thumb keys keep one place on every layout: each under its half's fifth column from the side.
        let thumbLeftEnd = left + 5 * p - G.gap
        let thumbRightStart = right - 5 * p + G.gap

        // Row 4, left half: the page key, the globe, a space bar, and shift (on the 123 pages,
        // their own page key) at the inner end, one key wide.
        var x = left
        let switchKind: KeyKind = layer == .letters ? .layerSwitch(.numbers) : .layerSwitch(.letters)
        add(switchKind, row: 3, x: x, w: G.layerSwitchWidth, label: layer == .letters ? "123" : language.lettersKeyLabel, rightHalf: false)
        x += G.layerSwitchWidth + G.gap
        if showsGlobe {
            add(.globe, row: 3, x: x, w: G.smallKeyWidth, label: "globe", rightHalf: false)
            x += G.smallKeyWidth + G.gap
        }
        let thumbX = thumbLeftEnd - G.keyWidth
        add(.space, row: 3, x: x, w: thumbX - G.gap - x, label: "space", rightHalf: false)
        switch layer {
        case .letters: add(.shift, row: 3, x: thumbX, w: G.keyWidth, label: "shift", rightHalf: false)
        case .numbers: add(.layerSwitch(.symbols), row: 3, x: thumbX, w: G.keyWidth, label: "#+=", rightHalf: false)
        case .symbols: add(.layerSwitch(.numbers), row: 3, x: thumbX, w: G.keyWidth, label: "123", rightHalf: false)
        }

        // Right half: delete at the inner end, a space bar, the field's extras the page doesn't
        // already have (Dvorak's row 1 has `.`, the 123 page `. / @`), Hex (when it sits in the
        // row) and return. The space bar keeps at least a key's width; where the keys after it
        // leave it less (a URL or email field with Hex in the row), they narrow alike.
        add(.delete, row: 3, x: thumbRightStart, w: G.keyWidth, label: "delete", rightHalf: true)
        let onPage = Set(rows.joined().map(KeyKind.character))
        var trailing = field.keysRightOfSpace(width: G.smallKeyWidth).filter { !onPage.contains($0.0) }
        if !placement.isInStrip {
            trailing.append((.hex, G.smallKeyWidth, "hex"))
        }
        trailing.append((.returnKey, G.returnWidth, "return"))
        let spaceX = thumbRightStart + G.keyWidth + G.gap
        let room = right - spaceX - CGFloat(trailing.count) * G.gap
        let natural = trailing.reduce(0) { $0 + $1.1 }
        let scale = min(1, (room - G.keyWidth) / natural)
        let spaceWidth = room - natural * scale
        add(.space, row: 3, x: spaceX, w: spaceWidth, label: "space", rightHalf: true)
        x = spaceX + spaceWidth + G.gap
        for (kind, w, label) in trailing {
            add(kind, row: 3, x: x, w: w * scale, label: label, rightHalf: true)
            x += w * scale + G.gap
        }

        // Settings › Labs › Comma and period keys: a comma just left of the left half's
        // space bar and a period just right of the right half's, taking their width from the
        // bars, where each still holds a letter-wide key and a space besides it.
        if commaPeriodKeys { Self.addSplitCommaPeriodKeys(to: &drawn, keyWidth: G.keyWidth, gap: G.gap) }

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
                    keys.append(KeyboardKey(
                        kind: item.kind,
                        row: row,
                        frame: item.frame,
                        hitFrame: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0),
                        label: item.label,
                        shifted: item.shifted
                    ))
                }
            }
        }
        if placement.isInStrip {
            let height = m.stripPillHeight
            let hexWidth: CGFloat = 44
            let hx = placement == .stripLeading ? left : right - hexWidth
            let frame = CGRect(x: hx, y: m.stripTop + m.stripInset, width: hexWidth, height: height)
            let target = frame.insetBy(dx: -4, dy: -4)
            let hitFrame = CGRect(x: target.minX, y: target.minY, width: target.width, height: top - target.minY)
            keys.append(KeyboardKey(kind: .hex, row: -1, frame: frame, hitFrame: hitFrame, label: "hex"))
        }
        let joins = edges.enumerated().map { row, ends in
            let (l, r) = G.halves(rows[row])
            let band = keys.first { $0.row == row }?.hitFrame ?? .zero
            let lands = l.last == r.first ? ends.0 - G.keyWidth : ends.0 + G.gap
            return G.Join(leftEnd: ends.0, rightStart: ends.1, shift: ends.1 - lands, minY: band.minY, maxY: band.maxY)
        }
        return (keys, SplitGeometry(leftEdge: leftEdge, rightEdge: rightEdge, joins: joins))
    }
}
