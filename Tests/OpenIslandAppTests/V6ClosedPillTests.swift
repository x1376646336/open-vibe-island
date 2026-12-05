import SwiftUI
import Testing
@testable import OpenIslandApp
import OpenIslandCore

struct V6ClosedPillTests {
    @Test
    @MainActor
    func reportsFlushNotchHeightAndCompactMacBookWings() {
        let idleMacbookPill = V6ClosedPill(
            mode: .idle,
            label: nil,
            rightSlot: nil,
            layout: .macbook,
            height: 32,
            physicalNotchWidth: 185
        )
        let activeMacbookPill = V6ClosedPill(
            mode: .running,
            label: nil,
            rightSlot: .count(2),
            layout: .macbook,
            height: 32,
            physicalNotchWidth: 185
        )
        let externalPill = V6ClosedPill(
            mode: .idle,
            label: nil,
            rightSlot: nil,
            layout: .external,
            height: 32
        )

        #expect(idleMacbookPill.resolvedWidth == 185 + (V6ClosedPill.macbookWingWidth * 2))
        #expect(idleMacbookPill.resolvedHeight == 32)
        #expect(idleMacbookPill.resolvedTopCornerRadius == V6ClosedPill.macbookTopCornerRadius)
        #expect(idleMacbookPill.resolvedCornerRadius == V6ClosedPill.macbookBottomCornerRadius)

        #expect(activeMacbookPill.resolvedWidth == 185 + (V6ClosedPill.macbookWingWidth * 2))
        #expect(activeMacbookPill.resolvedHeight == 32)

        #expect(externalPill.resolvedWidth == 70)
        #expect(externalPill.resolvedHeight == 32)
        #expect(externalPill.resolvedTopCornerRadius == 0)
        #expect(externalPill.resolvedCornerRadius == 16)
    }

    @Test
    @MainActor
    func compactRightSlotContentFitsInsideMacBookWingBody() {
        let color = Color(hex: AgentTool.claudeCode.brandColorHex)!
        let eightAgents = (0..<8).map { _ in AgentGridCell.session(color: color, state: .running) }
        let nineAgents = (0..<9).map { _ in AgentGridCell.session(color: color, state: .waiting) }

        #expect(V6RightSlotView.intrinsicWidth(of: .count(2), compact: true) <= V6ClosedPill.macbookWingBodyWidth)
        #expect(V6RightSlotView.intrinsicWidth(of: .count(99), compact: true) <= V6ClosedPill.macbookWingBodyWidth)
        #expect(V6RightSlotView.intrinsicWidth(of: .agents(eightAgents), compact: true) <= V6ClosedPill.macbookWingBodyWidth)
        #expect(V6RightSlotView.intrinsicWidth(of: .agents(nineAgents), compact: true) <= V6ClosedPill.macbookWingBodyWidth)
    }

    @Test
    @MainActor
    func pixelOxIndicatorPreservesClosedPillAndMacBookNotchGeometry() {
        let macbookOx = V6ClosedPill(
            mode: .running,
            indicatorStyle: .pixelOx,
            label: nil,
            rightSlot: .count(2),
            layout: .macbook,
            height: 32,
            physicalNotchWidth: 185
        )
        let macbookBars = V6ClosedPill(
            mode: .running,
            indicatorStyle: .bars,
            label: nil,
            rightSlot: .count(2),
            layout: .macbook,
            height: 32,
            physicalNotchWidth: 185
        )
        let externalOx = V6ClosedPill(
            mode: .waiting,
            indicatorStyle: .pixelOx,
            label: nil,
            rightSlot: nil,
            layout: .external,
            height: 32
        )

        #expect(macbookOx.resolvedWidth == macbookBars.resolvedWidth)
        #expect(macbookOx.resolvedHeight == macbookBars.resolvedHeight)
        #expect(macbookOx.resolvedCornerRadius == macbookBars.resolvedCornerRadius)
        #expect(externalOx.resolvedWidth == 70)
        #expect(externalOx.resolvedHeight == 32)
    }
}
