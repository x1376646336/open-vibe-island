import AppKit
import CoreGraphics
import Foundation
import OpenIslandCore
import SwiftUI

enum NotchStatus: Equatable {
    case closed
    case opened
    case popping
}

enum NotchOpenReason: Equatable {
    case click
    case hover
    case notification
    case boot
    case shortcut
}

enum TrackedEventIngress: Equatable {
    case bridge
    case rollout
    case desktopStream
}

// MARK: - v6 island preferences

/// What the closed island renders in the right slot. Chosen in the
/// Personalization tab; the pill layout only varies by content width.
enum IslandRightSlot: String, CaseIterable, Identifiable, Sendable {
    case count   // "×N" badge
    case agents  // colored dot stack, one per active agent tool
    case none    // pill collapses — useful if you just want the bars

    var id: String { rawValue }
}

/// What the closed island renders in the center label (external displays
/// only — on MacBook the physical notch covers this space so we suppress
/// the label regardless).
enum IslandCenterLabel: String, CaseIterable, Identifiable, Sendable {
    case sessionName  // e.g. "open-island"
    case agentAction  // e.g. "Claude · editing"
    case off

    var id: String { rawValue }
}

// MARK: - v8 island preferences

enum IslandAppearanceDisplayProfile: String, CaseIterable, Identifiable, Sendable {
    case notch
    case topBar

    var id: String { rawValue }
}

/// Which left-slot status indicator the closed island displays (`pixelOx` workstation
/// sprite animation or classic `bars` equalizer).
enum IslandClosedIndicatorStyle: String, CaseIterable, Identifiable, Sendable {
    case pixelOx
    case bars

    var id: String { rawValue }
}

struct IslandAppearancePreferences: Equatable, Sendable {
    static let closedWidthOffsetRange: ClosedRange<Double> = -24...24
    static let closedHeightOffsetRange: ClosedRange<Double> = -8...12

    var closedIndicatorStyle: IslandClosedIndicatorStyle = .pixelOx
    var rightSlot: IslandRightSlot = .count
    var centerLabel: IslandCenterLabel = .agentAction
    var usageDisplay: IslandUsageDisplay = .compact
    var sessionStateIndicator: IslandSessionStateIndicator = .animatedDot
    var sessionGroup: IslandSessionGroup = .none
    var sessionSort: IslandSessionSort = .attention
    var completedStaleThreshold: IslandCompletedStaleThreshold = .fiveMinutes
    var background: IslandBackgroundStyle = .graphite
    var closedWidthOffset: Double = 0
    var closedHeightOffset: Double = 0

    static func clampedWidthOffset(_ raw: Double) -> Double {
        min(max(raw.rounded(), closedWidthOffsetRange.lowerBound), closedWidthOffsetRange.upperBound)
    }

    static func clampedHeightOffset(_ raw: Double) -> Double {
        min(max(raw.rounded(), closedHeightOffsetRange.lowerBound), closedHeightOffsetRange.upperBound)
    }
}

/// Fill color of the island surface (closed pill and opened panel).
/// `black` matches the physical MacBook notch exactly, so the island
/// blends into the hardware cutout instead of reading as dark grey.
enum IslandBackgroundStyle: String, CaseIterable, Identifiable, Sendable {
    case graphite
    case black

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .graphite: V6Palette.ink
        case .black:    Color.black
        }
    }

    /// Hairline drawn around the opened surface. It separates graphite from
    /// the wallpaper, but on pure black it outlines the notch it should hide.
    var openedEdgeStrokeOpacity: Double {
        switch self {
        case .graphite: 0.07
        case .black:    0
        }
    }
}

enum IslandUsageDisplay: String, CaseIterable, Identifiable, Sendable {
    case hidden
    case compact

    var id: String { rawValue }
}

enum IslandSessionStateIndicator: String, CaseIterable, Identifiable, Sendable {
    case animatedDot
    case bar
    case glyph
    case tint

    var id: String { rawValue }

    func timelineInterval(presence: IslandSessionPresence, isActionable: Bool) -> TimeInterval? {
        guard self == .animatedDot else { return nil }
        return presence == .running || isActionable ? 1.0 / 15.0 : nil
    }
}

enum IslandSessionGroup: String, CaseIterable, Identifiable, Sendable {
    case none
    case state
    case agent
    case project

    var id: String { rawValue }
}

enum IslandSessionSort: String, CaseIterable, Identifiable, Sendable {
    case attention
    case lastUpdate

    var id: String { rawValue }
}

enum IslandCompletedStaleThreshold: String, CaseIterable, Identifiable, Sendable {
    case twoMinutes
    case fiveMinutes
    case tenMinutes
    case twentyMinutes
    case never

    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .twoMinutes:    return 2 * 60
        case .fiveMinutes:   return 5 * 60
        case .tenMinutes:    return 10 * 60
        case .twentyMinutes: return 20 * 60
        case .never:         return .infinity
        }
    }
}

enum IdleSessionCleanupInterval: String, CaseIterable, Identifiable, Sendable {
    case thirtyMinutes = "30m"
    case oneHour = "1h"
    case twoHours = "2h"
    case fourHours = "4h"
    case eightHours = "8h"
    case twentyFourHours = "24h"
    case never = "never"

    var id: String { rawValue }

    var seconds: TimeInterval? {
        switch self {
        case .thirtyMinutes:   30 * 60
        case .oneHour:         60 * 60
        case .twoHours:        2 * 60 * 60
        case .fourHours:       4 * 60 * 60
        case .eightHours:      8 * 60 * 60
        case .twentyFourHours: 24 * 60 * 60
        case .never:           nil
        }
    }

    var localizationKey: String {
        switch self {
        case .thirtyMinutes:   "settings.idleTimeout.30m"
        case .oneHour:         "settings.idleTimeout.1h"
        case .twoHours:        "settings.idleTimeout.2h"
        case .fourHours:       "settings.idleTimeout.4h"
        case .eightHours:      "settings.idleTimeout.8h"
        case .twentyFourHours: "settings.idleTimeout.24h"
        case .never:           "settings.idleTimeout.never"
        }
    }
}

struct IslandSessionSection: Identifiable {
    let id: String
    let title: String
    let sessions: [AgentSession]
}
