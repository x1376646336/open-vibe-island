import AppKit
import SwiftUI
import OpenIslandCore

/// Reusable dark HUD translucency layer shared by closed external pill and opened panel
/// when the Labs frosted glass surface toggle is enabled.
struct IslandTranslucentBlurView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
        nsView.blendingMode = .behindWindow
        nsView.state = .active
        nsView.appearance = NSAppearance(named: .darkAqua)
    }
}

/// Per-cell state for the closed-island agents grid. Drives tile rendering:
/// running = full color, idle = dim, waiting = opacity pulse.
enum AgentGridCellState: Equatable {
    case running
    case idle
    case waiting
}

/// One cell in the closed-island agents grid. `.session` carries the agent
/// tool's brand color and its current state. `.overflow` is a single trailing
/// cell shown when there are more sessions than the grid can display.
enum AgentGridCell: Equatable {
    case session(color: Color, state: AgentGridCellState)
    case overflow(Int)
}

/// Concrete payload for the closed island's right slot. The `AppModel`
/// computes one of these from live session state according to the user's
/// `islandRightSlot` preference; the view side is agnostic to which
/// setting produced it.
enum IslandRightSlotContent: Equatable {
    case count(Int)              // "×N" badge
    case agents([AgentGridCell]) // balanced grid, one tile per session
}

// MARK: - Right-slot renderers

struct V6RightSlotView: View {
    let content: IslandRightSlotContent
    var compact: Bool = false

    var body: some View {
        switch content {
        case .count(let n):
            Text(compact ? "\(n)" : "×\(n)")
                .font(.system(size: compact ? 11.5 : 11, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(compact ? 0.75 : 1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(V6Palette.paper.opacity(compact ? 0.92 : 0.72))
        case .agents(let cells):
            AgentsGridBody(cells: cells, compact: compact)
        }
    }

    /// Intrinsic width used by the fluid-layout math. Values are slightly
    /// padded beyond the raw text measurement so the pill always reserves
    /// enough room for the `.fixedSize()` content to render on one line,
    /// without HStack compression forcing a wrap.
    nonisolated static func intrinsicWidth(of content: IslandRightSlotContent) -> CGFloat {
        intrinsicWidth(of: content, compact: false)
    }

    nonisolated static func intrinsicWidth(of content: IslandRightSlotContent, compact: Bool) -> CGFloat {
        switch content {
        case .count(let n):
            let digits = Double(max(1, String(n).count))
            if compact {
                // Bare digits at 11.5pt mono ≈ 7.4pt/char.
                return CGFloat(digits * 7.4)
            }
            // "×" + digits at 11pt mono ≈ 7.2pt/char.
            return CGFloat(14.4 + max(0.0, digits - 1.0) * 7.2)
        case .agents(let cells):
            let n = cells.count
            guard n > 0 else { return 0 }
            let rows = balancedRows(n)
            let maxRow = rows.max() ?? 0
            let geom = compact
                ? compactCellGeometry(rowCount: rows.count, maxRow: maxRow)
                : cellGeometry(rowCount: rows.count)
            return CGFloat(maxRow) * geom.cell + CGFloat(max(0, maxRow - 1)) * geom.gap
        }
    }

    // MARK: Balanced layout algorithm
    //
    // For each n from 1 to 9, we hand-tune the per-row cell counts so the
    // matrix reads as a deliberate shape instead of a wrap-at-4-columns grid.
    // For n >= 10 the AppModel caps the list at 7 sessions + 1 overflow cell,
    // which lays out as [4,4] — so balancedRows(8) is what actually renders
    // for all high-count cases in production.
    nonisolated static func balancedRows(_ n: Int) -> [Int] {
        switch n {
        case ..<1: return []
        case 1: return [1]
        case 2: return [2]
        case 3: return [3]
        case 4: return [2, 2]
        case 5: return [3, 2]
        case 6: return [3, 3]
        case 7: return [4, 3]
        case 8: return [4, 4]
        case 9: return [3, 3, 3]
        default: return [4, 4]
        }
    }

    /// Cell size shrinks when the matrix has 3 rows so total height still
    /// fits inside the pill's internal vertical budget (~20pt).
    nonisolated static func cellGeometry(rowCount: Int) -> (cell: CGFloat, gap: CGFloat, radius: CGFloat) {
        if rowCount >= 3 { return (cell: 6, gap: 1.5, radius: 1.0) }
        return (cell: 8, gap: 2, radius: 1.5)
    }

    /// Compact cell geometry sized to fit inside the narrow MacBook notch wing
    /// without extending below the menu bar or colliding with adjacent icons.
    nonisolated static func compactCellGeometry(rowCount: Int, maxRow: Int) -> (cell: CGFloat, gap: CGFloat, radius: CGFloat) {
        if rowCount >= 3 || maxRow >= 4 {
            return (cell: 4.5, gap: 1.2, radius: 1.0)
        }
        if maxRow == 3 {
            return (cell: 5.5, gap: 1.5, radius: 1.0)
        }
        return (cell: 6.5, gap: 2.0, radius: 1.2)
    }

    nonisolated static func splitIntoRows(_ cells: [AgentGridCell], rowSizes: [Int]) -> [[AgentGridCell]] {
        var out: [[AgentGridCell]] = []
        var idx = 0
        for size in rowSizes {
            let end = min(idx + size, cells.count)
            out.append(Array(cells[idx..<end]))
            idx = end
            if idx >= cells.count { break }
        }
        return out
    }
}

// MARK: - Agents grid body

/// V1a Dense Grid renderer. 2D matrix of 8×8 rounded squares (6×6 when 3 rows),
/// each row horizontally centered around the widest row. Running = full color,
/// idle = 22% alpha, waiting = opacity 0.35 ↔ 1 breathing pulse.
private struct AgentsGridBody: View {
    let cells: [AgentGridCell]
    var compact: Bool = false

    var body: some View {
        let rowSizes = V6RightSlotView.balancedRows(cells.count)
        let maxRow = rowSizes.max() ?? 0
        let geom = compact
            ? V6RightSlotView.compactCellGeometry(rowCount: rowSizes.count, maxRow: maxRow)
            : V6RightSlotView.cellGeometry(rowCount: rowSizes.count)
        let rows = V6RightSlotView.splitIntoRows(cells, rowSizes: rowSizes)

        VStack(spacing: geom.gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: geom.gap) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        AgentsGridTileView(cell: cell, size: geom.cell, radius: geom.radius)
                    }
                }
            }
        }
        .fixedSize()
    }
}

private struct AgentsGridTileView: View {
    let cell: AgentGridCell
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        switch cell {
        case .session(let color, let state):
            switch state {
            case .running:
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color)
                    .frame(width: size, height: size)
            case .idle:
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color.opacity(0.22))
                    .frame(width: size, height: size)
            case .waiting:
                AgentsGridWaitingTile(color: color, size: size, radius: radius)
            }
        case .overflow(let n):
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(V6Palette.paper.opacity(0.14))
                Text("+\(n)")
                    .font(.system(size: max(5, size * 0.55), weight: .bold, design: .monospaced))
                    .foregroundStyle(V6Palette.paper)
            }
            .frame(width: size, height: size)
        }
    }
}

private struct AgentsGridWaitingTile: View {
    let color: Color
    let size: CGFloat
    let radius: CGFloat
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .opacity(pulse ? 1.0 : 0.35)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}

// MARK: - Center label renderer

struct V6CenterLabelView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(V6Palette.paper)
    }

    static func intrinsicWidth(of text: String) -> CGFloat {
        CGFloat(Double(text.count) * 7.3 + 10)
    }
}

// MARK: - Closed-pill layouts

/// The canonical v6 closed-island pill rendered inside a fixed-height frame.
/// Pure view — takes all parameters explicitly so it can be reused for the
/// live settings preview and the real island.
struct V6ClosedPill: View {
    nonisolated static let macbookWingWidth: CGFloat = 30
    nonisolated static let macbookTopCornerRadius: CGFloat = 5
    nonisolated static let macbookBottomCornerRadius: CGFloat = 10
    nonisolated static let macbookWingBodyWidth: CGFloat = macbookWingWidth - macbookTopCornerRadius
    private static let macbookMinimumWidth: CGFloat = 70

    var mode: UnifiedBars.Mode
    var indicatorStyle: IslandClosedIndicatorStyle = .pixelOx
    var label: String?          // suppressed automatically in MacBook layout
    var rightSlot: IslandRightSlotContent?
    var layout: V6ClosedLayout
    var height: CGFloat = 32

    /// MacBook mode only — width of the physical notch cutout.
    var physicalNotchWidth: CGFloat = 0

    /// External mode only — minimum pill width (locked). Defaults to the
    /// width that fits just the glyph.
    var minWidth: CGFloat = 70

    /// Island surface fill — see `IslandBackgroundStyle`.
    var background: Color = V6Palette.ink

    /// Experimental frosted translucency tint overlay.
    var translucent: Bool = false

    /// Non-nil when quota threshold warning is active (>= configured % threshold).
    var usageAlertPercentage: Double? = nil

    /// Per-display user fine-tuning width adjustment (pt).
    var widthOffset: CGFloat = 0

    var body: some View {
        switch layout {
        case .external: externalBody
        case .macbook:  macbookBody
        }
    }

    // Horizontal edge padding is identical left/right — canonical v6 pill
    // has r = h/2 semicircular bottoms, so edge inset = r keeps content
    // clear of the curve.
    private var pad: CGFloat { height / 2 }

    // Minimum breathing room between the center label (or glyph, when no
    // label) and the right-slot content so they never touch at small widths.
    private static let innerGap: CGFloat = 6

    var resolvedWidth: CGFloat {
        switch layout {
        case .external:
            let glyphWidth: CGFloat = 24
            let labelWidth = label.map { V6CenterLabelView.intrinsicWidth(of: $0) } ?? 0
            let rightWidth = rightSlot.map { V6RightSlotView.intrinsicWidth(of: $0) } ?? 0
            let labelBlock = label == nil ? 0 : 6 + labelWidth
            let rightBlock = rightSlot == nil ? 0 : Self.innerGap + rightWidth
            let adjustedMinWidth = max(48, minWidth + widthOffset)
            return max(adjustedMinWidth, pad * 2 + glyphWidth + labelBlock + rightBlock + widthOffset)
        case .macbook:
            return max(Self.macbookMinimumWidth, (Self.macbookWingWidth * 2) + physicalNotchWidth + widthOffset)
        }
    }

    var resolvedHeight: CGFloat {
        height
    }

    var resolvedTopCornerRadius: CGFloat {
        switch layout {
        case .external: return 0
        case .macbook:  return Self.macbookTopCornerRadius
        }
    }

    var resolvedCornerRadius: CGFloat {
        switch layout {
        case .external: return height / 2
        case .macbook:  return Self.macbookBottomCornerRadius
        }
    }

    // MARK: External (fluid)

    private var externalBody: some View {
        let glyphW: CGFloat = 24

        return ZStack {
            if translucent {
                IslandTranslucentBlurView()
                    .clipShape(V6ClosedPillShape())
                    .overlay(
                        V6ClosedPillShape()
                            .fill(background.opacity(0.66))
                    )
            } else {
                V6ClosedPillShape()
                    .fill(background)
            }

            HStack(spacing: 0) {
                ClosedStatusIndicator(
                    mode: mode,
                    style: indicatorStyle,
                    boxSize: CGSize(width: glyphW, height: 24)
                )
                .frame(width: glyphW, height: 24)

                if let label {
                    V6CenterLabelView(text: label)
                        .padding(.leading, 6)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }

                Spacer(minLength: Self.innerGap)

                if let rightSlot {
                    V6RightSlotView(content: rightSlot)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }

                if let alertPct = usageAlertPercentage {
                    Circle()
                        .fill(alertPct >= 90 ? Color.red : Color.orange)
                        .frame(width: 6, height: 6)
                        .padding(.leading, 5)
                }
            }
            .padding(.horizontal, pad)
        }
        .overlay {
            if let alertPct = usageAlertPercentage {
                V6ClosedPillShape()
                    .stroke(
                        (alertPct >= 90 ? Color.red : Color.orange).opacity(0.65),
                        lineWidth: 1.2
                    )
            }
        }
        .frame(width: resolvedWidth, height: height)
        .animation(
            .timingCurve(0.4, 0, 0.2, 1, duration: 0.45),
            value: AnyHashable([
                AnyHashable(label ?? ""),
                AnyHashable(rightSlot.map(RightSlotKey.init) ?? .none),
                AnyHashable(mode),
                AnyHashable(indicatorStyle),
                AnyHashable(usageAlertPercentage != nil),
            ])
        )
    }

    // MARK: MacBook (flush with hardware notch height, compact side wings)

    private var macbookBody: some View {
        let barSize: CGFloat = min(18, max(12, height - 12))

        return ZStack {
            NotchShape(
                topCornerRadius: Self.macbookTopCornerRadius,
                bottomCornerRadius: Self.macbookBottomCornerRadius
            )
            .fill(background)

            HStack(spacing: 0) {
                ClosedStatusIndicator(
                    mode: mode,
                    style: indicatorStyle,
                    boxSize: CGSize(width: Self.macbookWingBodyWidth - 3, height: barSize)
                )
                .frame(width: Self.macbookWingBodyWidth, height: height)
                .padding(.leading, Self.macbookTopCornerRadius)

                Spacer(minLength: 0)

                if let rightSlot {
                    V6RightSlotView(content: rightSlot, compact: true)
                        .frame(width: Self.macbookWingBodyWidth, height: height)
                        .padding(.trailing, Self.macbookTopCornerRadius)
                }
            }
        }
        .overlay(alignment: .trailing) {
            if let alertPct = usageAlertPercentage {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(alertPct >= 90 ? Color.red : Color.orange)
                    .frame(width: 3, height: max(10, height - 12))
                    .padding(.trailing, 3)
            }
        }
        .frame(width: resolvedWidth, height: resolvedHeight)
    }
}

enum V6ClosedLayout: Equatable {
    case external
    case macbook
}

private enum RightSlotKey: Hashable {
    case count(Int)
    case agents(Int)

    init(_ content: IslandRightSlotContent) {
        switch content {
        case .count(let n):    self = .count(n)
        case .agents(let cs):  self = .agents(cs.count)
        }
    }
}

// MARK: - Settings-tab live preview

/// Fixed-width pill that mimics the real island inside the settings-tab
/// preview stage. Parameters match what the tab exposes.
struct IslandPreviewPill: View {
    let mode: UnifiedBars.Mode
    var indicatorStyle: IslandClosedIndicatorStyle = .pixelOx
    let label: String?
    let rightSlot: IslandRightSlotContent?
    let layout: V6ClosedLayout
    let physicalNotchWidth: CGFloat
    var height: CGFloat = 32
    var widthOffset: CGFloat = 0
    var background: Color = V6Palette.ink
    let now: Date

    var body: some View {
        V6ClosedPill(
            mode: mode,
            indicatorStyle: indicatorStyle,
            label: label,
            rightSlot: rightSlot,
            layout: layout,
            height: height,
            physicalNotchWidth: physicalNotchWidth,
            background: background,
            widthOffset: widthOffset
        )
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
