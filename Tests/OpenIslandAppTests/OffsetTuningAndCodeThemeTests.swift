import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

@MainActor
private final class NoopOffsetHotKeyRegistrar: GlobalHotKeyRegistrar {
    func register(
        binding: GlobalShortcutBinding,
        handler: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        true
    }

    func unregister() {}
}

@MainActor
@Suite(.serialized)
struct OffsetTuningAndCodeThemeTests {
    private static let offsetKeys = [
        "appearance.island.v8.notch.closedWidthOffset",
        "appearance.island.v8.notch.closedHeightOffset",
        "appearance.island.v8.topBar.closedWidthOffset",
        "appearance.island.v8.topBar.closedHeightOffset",
    ]

    init() {
        Self.offsetKeys.forEach(UserDefaults.standard.removeObject(forKey:))
    }

    @Test
    func geometryOffsetsClampAndPersistIndependentlyPerDisplayProfile() {
        defer { Self.offsetKeys.forEach(UserDefaults.standard.removeObject(forKey:)) }

        #expect(IslandAppearancePreferences.clampedWidthOffset(80) == 24)
        #expect(IslandAppearancePreferences.clampedWidthOffset(-99) == -24)
        #expect(IslandAppearancePreferences.clampedHeightOffset(30) == 12)
        #expect(IslandAppearancePreferences.clampedHeightOffset(-40) == -8)

        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in },
            globalHotKeyRegistrar: NoopOffsetHotKeyRegistrar()
        )
        model.updateAppearancePreferences(for: .notch) {
            $0.closedWidthOffset = 12
            $0.closedHeightOffset = 4
        }
        model.updateAppearancePreferences(for: .topBar) {
            $0.closedWidthOffset = -10
            $0.closedHeightOffset = -2
        }

        let reloaded = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in },
            globalHotKeyRegistrar: NoopOffsetHotKeyRegistrar()
        )
        #expect(reloaded.appearancePreferences(for: .notch).closedWidthOffset == 12)
        #expect(reloaded.appearancePreferences(for: .notch).closedHeightOffset == 4)
        #expect(reloaded.appearancePreferences(for: .topBar).closedWidthOffset == -10)
        #expect(reloaded.appearancePreferences(for: .topBar).closedHeightOffset == -2)
    }

    @Test
    func overlayControllerAndClosedPillApplyWidthAndHeightOffsets() {
        let baseWidth = OverlayPanelController.closedPanelWidth(
            notchWidth: 180,
            isNotchedDisplay: true,
            notchStatus: .closed,
            widthOffset: 0
        )
        let widerWidth = OverlayPanelController.closedPanelWidth(
            notchWidth: 180,
            isNotchedDisplay: true,
            notchStatus: .closed,
            widthOffset: 16
        )
        #expect(widerWidth == baseWidth + 16)

        #expect(OverlayPanelController.adjustedClosedHeight(baseHeight: 32, heightOffset: 6) == 38)
        #expect(OverlayPanelController.adjustedClosedHeight(baseHeight: 20, heightOffset: -10) == 18)

        let pill = V6ClosedPill(
            mode: .idle,
            label: nil,
            rightSlot: nil,
            layout: .macbook,
            height: 36,
            physicalNotchWidth: 180,
            widthOffset: 12
        )
        #expect(pill.resolvedWidth == 180 + (V6ClosedPill.macbookWingWidth * 2) + 12)
        #expect(pill.resolvedHeight == 36)
    }

    @Test
    func codeSyntaxTokenizerHighlightsKeywordsCommentsStringsNumbersAndTypes() {
        #expect(CodeSyntaxTokenizer.displayLanguageName(for: "ts {1}") == "TypeScript")
        #expect(CodeSyntaxTokenizer.displayLanguageName(for: "py") == "Python")
        #expect(CodeSyntaxTokenizer.displayLanguageName(for: nil) == "Code")

        let swiftSource = """
        // Load count
        let items: Int = 42
        let greeting = "hello"
        """
        let spans = CodeSyntaxTokenizer.tokenize(swiftSource, language: "swift")
        #expect(spans.contains { $0.kind == .comment && $0.text == "// Load count" })
        #expect(spans.contains { $0.kind == .keyword && $0.text == "let" })
        #expect(spans.contains { $0.kind == .typeName && $0.text == "Int" })
        #expect(spans.contains { $0.kind == .number && $0.text == "42" })
        #expect(spans.contains { $0.kind == .string && $0.text == "\"hello\"" })

        let pySpans = CodeSyntaxTokenizer.tokenize("# note\ndef run(): return 1", language: "python")
        #expect(pySpans.contains { $0.kind == .comment && $0.text == "# note" })
        #expect(pySpans.contains { $0.kind == .keyword && $0.text == "def" })
        #expect(pySpans.contains { $0.kind == .keyword && $0.text == "return" })
        #expect(pySpans.contains { $0.kind == .number && $0.text == "1" })
    }

    @Test
    func accessibilitySettingsURLIsValidSystemSettingsDeepLink() {
        let url = AccessibilitySettingsGuide.privacyAccessibilityURL
        #expect(url?.absoluteString == AccessibilitySettingsGuide.privacyAccessibilityURLString)
        #expect(url?.scheme == "x-apple.systempreferences")
    }
}
