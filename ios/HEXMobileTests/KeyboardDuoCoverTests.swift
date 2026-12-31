import CoreGraphics
import XCTest
@testable import HEX

/// The iPhone Duo folded, measured beside Apple's keyboard on its 466 pt cover screen: Apple's
/// keycaps start 6.5 pt in before iOS 27.3 (20 px left, 19 px right of 1398 px at 3x) and 18.5 pt
/// in from iOS 27.3 (54.5 px of 1375 at 2.95 px per point, #2334). Hex's delete key
/// sits on row 4, aligned to row 1's columns.
final class KeyboardDuoCoverTests: XCTestCase {
    private let screenWidth: CGFloat = 466
    private var runningSystemMajorVersion = 0
    private var runningSystemMinorVersion = 0

    override func setUp() {
        super.setUp()
        runningSystemMajorVersion = KeyboardLanguage.systemMajorVersion
        runningSystemMinorVersion = KeyboardLanguage.systemMinorVersion
        KeyboardLanguage.systemMajorVersion = 27
        KeyboardLanguage.systemMinorVersion = 3
    }

    override func tearDown() {
        KeyboardLanguage.systemMajorVersion = runningSystemMajorVersion
        KeyboardLanguage.systemMinorVersion = runningSystemMinorVersion
        super.tearDown()
    }

    /// The two views iOS gives a third-party keyboard on the cover screen: the whole screen,
    /// and an inset platter with the 7 pt the simulator gives.
    private func coverLayouts() -> [(layout: KeyboardLayout, windowInset: CGFloat)] {
        [
            (layout: KeyboardLayout(width: 466, showsGlobe: true, posture: .cover), windowInset: 0),
            (layout: KeyboardLayout(width: 452, showsGlobe: true, posture: .cover, windowInset: 7), windowInset: 7),
        ]
    }

    /// Before iOS 27.3, Apple's keycaps start 6.5 pt in from the screen's side (matching the
    /// iPhone's portrait inset). On a 452 pt platter inset 7 pt, Hex's keys run to the view's
    /// edge (7 pt from the screen's side), and the strip's Hex key follows the same edge.
    func testCoverKeysStartAsFarInAsApplesBeforeIOS27_3() {
        for (major, minor) in [(27, 1), (27, 2)] {
            KeyboardLanguage.systemMajorVersion = major
            KeyboardLanguage.systemMinorVersion = minor
            XCTAssertFalse(KeyboardPosture.coverUsesNarrowInset, "iOS \(major).\(minor)")
            let full = KeyboardLayout(width: 466, showsGlobe: true, posture: .cover)
            XCTAssertEqual(full.key(.character("q"))!.frame.minX, 6.5, accuracy: 0.001, "iOS \(major).\(minor) 466 q")
            XCTAssertEqual(full.key(.character("p"))!.frame.maxX, screenWidth - 6.5, accuracy: 0.001, "iOS \(major).\(minor) 466 p")
            XCTAssertEqual(full.key(.hex)!.frame.maxX, screenWidth - 6.5, accuracy: 0.001, "iOS \(major).\(minor) 466 hex")

            let inset = KeyboardLayout(width: 452, showsGlobe: true, posture: .cover, windowInset: 7)
            XCTAssertEqual(inset.metrics.side, 0, accuracy: 0.001, "iOS \(major).\(minor) 452 side")
            XCTAssertEqual(7 + inset.key(.character("q"))!.frame.minX, 6.5, accuracy: 0.5, "iOS \(major).\(minor) 452 q")
            XCTAssertEqual(7 + inset.key(.character("p"))!.frame.maxX, screenWidth - 6.5, accuracy: 0.5, "iOS \(major).\(minor) 452 p")
            XCTAssertEqual(inset.key(.hex)!.frame.maxX, 452, accuracy: 0.001, "iOS \(major).\(minor) 452 hex")
        }
    }

    /// From iOS 27.3, Apple narrows the cover keyboard so its keycaps start 18.5 pt in from the
    /// screen's side, counting the platter's inset whichever way iOS splits it.
    func testCoverKeysStartAsFarInAsApples() {
        for (major, minor) in [(27, 3), (28, 0)] {
            KeyboardLanguage.systemMajorVersion = major
            KeyboardLanguage.systemMinorVersion = minor
            XCTAssertTrue(KeyboardPosture.coverUsesNarrowInset, "iOS \(major).\(minor)")
            for (layout, windowInset) in coverLayouts() {
                let q = layout.key(.character("q"))!.frame
                let p = layout.key(.character("p"))!.frame
                XCTAssertEqual(windowInset + q.minX, 18.5, accuracy: 0.5, "iOS \(major).\(minor) q on \(layout.width) pt")
                XCTAssertEqual(windowInset + p.maxX, screenWidth - 18.5, accuracy: 0.5, "iOS \(major).\(minor) p on \(layout.width) pt")
            }
        }
    }

    /// Only the folded portrait cover inset changes at iOS 27.3: cover landscape, unfolded Duo,
    /// and standard iPhones keep identical side margins.
    func testOtherPosturesKeepTheirSideInsetAcrossIOS27_3() {
        func sides() -> [CGFloat] {
            [
                KeyboardLayout(width: 528, orientation: .landscape, showsGlobe: true, posture: .cover, windowInset: 75).metrics.side,
                KeyboardLayout(width: 655, posture: .unfoldedTall, windowInset: 7).metrics.side,
                KeyboardLayout(width: 801, posture: .unfoldedWide, windowInset: 75).metrics.side,
                KeyboardLayout(width: 375, phoneSize: .homeButton).metrics.side,
                KeyboardLayout(width: 402).metrics.side,
                KeyboardLayout(width: 440, phoneSize: .large).metrics.side,
            ]
        }
        KeyboardLanguage.systemMajorVersion = 27
        KeyboardLanguage.systemMinorVersion = 2
        let before = sides()
        KeyboardLanguage.systemMinorVersion = 3
        XCTAssertEqual(sides(), before)
    }

    /// Folded, delete is row 4's (`KeyboardLayout.duoBottomRow`) on row 1's columns, while shift
    /// leads row 3 at column 0 (`KeyboardLayout.duoPutsShiftOnRow3`): 123 on q's, the globe on
    /// w's, then delete's slot from i's one and a half columns wide, whose inner third the space
    /// bar takes (`KeyboardLayout.duoDeleteSpaceFraction`): the space bar from e's to a third
    /// into the slot, delete on the slot's outer two thirds, and return to p's right edge.
    func testCoverBottomRowHoldsShiftAndDeleteOnRowOnesColumns() throws {
        for (layout, _) in coverLayouts() {
            let gap = layout.metrics.gap
            let row1 = layout.keys.filter { $0.row == 0 }.sorted { $0.frame.minX < $1.frame.minX }.map(\.frame)
            let pitch = row1[1].minX - row1[0].minX
            let name = "\(layout.width) pt view"
            let spaceShare = (1.5 * pitch - gap) * KeyboardLayout.duoDeleteSpaceFraction
            let expected: [(kind: KeyKind, minX: CGFloat, width: CGFloat)] = [
                (.layerSwitch(.numbers), 0, pitch - gap), (.globe, pitch, pitch - gap), (.space, 2 * pitch, 5 * pitch - gap + spaceShare),
                (.delete, 7 * pitch + spaceShare, 1.5 * pitch - gap - spaceShare), (.returnKey, 8.5 * pitch, 1.5 * pitch - gap),
            ]
            let row4 = layout.keys.filter { $0.row == 3 }.sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertEqual(row4.map(\.kind), expected.map(\.kind), name)
            for (kind, minX, width) in expected {
                let frame = try XCTUnwrap(layout.key(kind), "\(name) \(kind)").frame
                XCTAssertEqual(frame.minX, row1[0].minX + minX, accuracy: 0.001, "\(name) \(kind)")
                XCTAssertEqual(frame.width, width, accuracy: 0.001, "\(name) \(kind)")
            }
            XCTAssertEqual(try XCTUnwrap(layout.key(.returnKey)).frame.maxX, row1[9].maxX, accuracy: 0.001, name)
            let row3 = layout.keys.filter { $0.row == 2 }.sorted { $0.frame.minX < $1.frame.minX }
            let shift = try XCTUnwrap(layout.key(.shift), name)
            XCTAssertEqual(row3.first, shift, name)
            XCTAssertEqual(shift.frame.minX, row1[0].minX, accuracy: 0.001, name)
            XCTAssertEqual(shift.frame.width, row1[0].width, accuracy: 0.001, name)
            XCTAssertEqual(row3.dropFirst().compactMap(\.character), ["z", "x", "c", "v", "b", "n", "m"], name)
        }
    }

    /// Row 4's second column is the globe's; with no globe the emoji key (Hex's emoji panel) has
    /// it, and with neither the page key takes both. With the globe there is no emoji key.
    func testCoverBottomRowsSecondColumnIsTheGlobeOrElseTheEmojiKey() throws {
        func cover(globe: Bool, emoji: Bool) -> KeyboardLayout {
            KeyboardLayout(width: 452, showsGlobe: globe, showsEmoji: emoji, posture: .cover, windowInset: 7)
        }
        let both = cover(globe: true, emoji: true)
        let globe = try XCTUnwrap(both.key(.globe)).frame
        XCTAssertNil(both.key(.emoji))
        XCTAssertEqual(cover(globe: false, emoji: true).key(.emoji)?.frame, globe)
        let neither = cover(globe: false, emoji: false)
        let page = try XCTUnwrap(neither.key(.layerSwitch(.numbers))).frame
        XCTAssertEqual(page.minX, neither.key(.character("q"))?.frame.minX ?? -1, accuracy: 0.001)
        XCTAssertEqual(page.maxX, globe.maxX, accuracy: 0.001)
        for layout in [both, cover(globe: false, emoji: true), neither] {
            XCTAssertEqual(layout.key(.shift)?.frame, both.key(.shift)?.frame)
            XCTAssertEqual(layout.key(.space)?.frame, both.key(.space)?.frame)
        }
    }

    /// Folded, Apple's key labels are 0.875 of its upright iPhone's: its 123's label is 70 px
    /// wide there against Hex's 80 at 2.95 px per point (iOS 27.2). So the cover draws every
    /// label smaller, and every other layout keeps the iPhone's sizes.
    @MainActor
    func testOnlyTheFoldedCoverScreenDrawsSmallerLabels() {
        let cover = KeyboardLayout(width: 466, showsGlobe: true, posture: .cover)
        XCTAssertEqual(cover.keyLabelScale, 0.875, accuracy: 0.0001)
        let styles: [KeyboardKeyPlaneView.LabelStyle] = [
            .lowercase, .capital, .symbol, .pageKey, .symbolsPageKey,
        ]
        for style in styles {
            XCTAssertLessThan(style.scaled(by: cover.keyLabelScale).size, style.size)
        }
        XCTAssertEqual(styles[0].scaled(by: cover.keyLabelScale).size, 24.5 * 0.875, accuracy: 0.0001)

        for layout in [
            KeyboardLayout(width: 402),
            KeyboardLayout(width: 655, posture: .unfoldedTall, windowInset: 7),
            KeyboardLayout(width: 801, posture: .unfoldedWide, windowInset: 75),
            KeyboardLayout(width: 528, orientation: .landscape, showsGlobe: true, posture: .cover, windowInset: 75),
        ] {
            XCTAssertEqual(layout.keyLabelScale, 1, "\(layout.width) pt \(layout.posture) \(layout.orientation)")
            for style in styles {
                XCTAssertEqual(style.scaled(by: layout.keyLabelScale).size, style.size)
            }
        }
    }
}
