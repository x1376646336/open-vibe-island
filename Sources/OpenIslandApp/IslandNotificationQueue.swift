import Foundation

/// Holds island prompts that could not be shown immediately.
///
/// Decision cards (approval / question) outrank completion reminders.
/// A newer item for the same session and kind replaces the older one, so a
/// second approval does not stack behind a stale request.
struct IslandNotificationQueue: Equatable {
    struct Item: Equatable {
        enum Kind: Int, Comparable {
            case decision = 0
            case completion = 1

            static func < (lhs: Kind, rhs: Kind) -> Bool {
                lhs.rawValue < rhs.rawValue
            }

            var soundEvent: NotificationSoundEvent {
                switch self {
                case .decision:   .waiting
                case .completion: .completed
                }
            }
        }

        var kind: Kind
        var surface: IslandSurface
        var sessionID: String
        var identity: String
        var ingress: TrackedEventIngress
        /// Completion reminders can be quiet when that session is already focused.
        /// Decision cards never use this flag.
        var suppressWhenFrontmost: Bool
    }

    private(set) var items: [Item] = []
    private(set) var presentedCompletionIdentities: Set<String> = []
    private(set) var playedSoundIdentities: Set<String> = []

    mutating func enqueue(_ item: Item) {
        items.removeAll { existing in
            existing.identity == item.identity
                || (existing.sessionID == item.sessionID && existing.kind == item.kind)
        }
        items.append(item)
        items.sort { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind < rhs.kind
            }
            return false
        }
    }

    mutating func prune(keeping predicate: (Item) -> Bool) {
        items.removeAll { !predicate($0) }
    }

    func next(where predicate: (Item) -> Bool) -> Item? {
        items.first(where: predicate)
    }

    func hasPresentedCompletion(_ identity: String) -> Bool {
        presentedCompletionIdentities.contains(identity)
    }

    func hasPlayedSound(for item: Item) -> Bool {
        playedSoundIdentities.contains(item.identity)
    }

    mutating func markSoundPlayed(for item: Item) {
        playedSoundIdentities.insert(item.identity)
    }

    mutating func markPresented(_ item: Item) {
        if item.kind == .completion {
            presentedCompletionIdentities.insert(item.identity)
        }
        items.removeAll { $0.identity == item.identity }
    }

    /// Drops a completion that was intentionally not shown, so a later scan
    /// of the same turn does not open the card again.
    mutating func suppress(_ item: Item) {
        if item.kind == .completion {
            presentedCompletionIdentities.insert(item.identity)
        }
        items.removeAll { $0.identity == item.identity }
    }

    static func completionIdentity(sessionID: String, timestamp: Date, summary: String) -> String {
        "\(sessionID)|\(timestamp.timeIntervalSince1970)|\(summary)"
    }

    static func decisionIdentity(sessionID: String, requestID: String) -> String {
        "\(sessionID)|decision|\(requestID)"
    }
}
