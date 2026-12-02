import Testing
@testable import OpenIslandApp

struct V6ClosedPillTests {
    @Test
    @MainActor
    func reportsRenderedWidthAndUnderNotchChinHeight() {
        let idleMacbookPill = V6ClosedPill(
            mode: .idle,
            label: nil,
            rightSlot: nil,
            layout: .macbook,
            height: 32,
            physicalNotchWidth: 185,
            physicalNotchHeight: 32
        )
        let activeMacbookPill = V6ClosedPill(
            mode: .running,
            label: nil,
            rightSlot: .count(2),
            layout: .macbook,
            height: 32,
            physicalNotchWidth: 185,
            physicalNotchHeight: 32
        )
        let externalPill = V6ClosedPill(
            mode: .idle,
            label: nil,
            rightSlot: nil,
            layout: .external,
            height: 32
        )

        #expect(idleMacbookPill.resolvedWidth == 185)
        #expect(idleMacbookPill.chinHeight == V6ClosedPill.macbookIdleChinHeight)
        #expect(idleMacbookPill.resolvedHeight == 32 + V6ClosedPill.macbookIdleChinHeight)

        #expect(activeMacbookPill.resolvedWidth == 185)
        #expect(activeMacbookPill.chinHeight == V6ClosedPill.macbookActiveChinHeight)
        #expect(activeMacbookPill.resolvedHeight == 32 + V6ClosedPill.macbookActiveChinHeight)

        #expect(externalPill.resolvedWidth == 70)
        #expect(externalPill.chinHeight == 0)
        #expect(externalPill.resolvedHeight == 32)
    }
}
