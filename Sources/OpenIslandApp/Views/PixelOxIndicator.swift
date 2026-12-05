import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

/// Pixel-art coding-ox workstation glyph driven by Core Animation discrete keyframe
/// swapping over cached `22×16` `CGImage` frames so SwiftUI never polls per frame.
struct PixelOxIndicator: View {
    enum Mode: Equatable, Hashable, Sendable, CaseIterable {
        case idle
        case running
        case waiting
        case completed

        init(_ mode: UnifiedBars.Mode) {
            switch mode {
            case .idle:
                self = .idle
            case .running:
                self = .running
            case .waiting:
                self = .waiting
            }
        }

        /// Animations execute inside Core Animation layers, requiring no SwiftUI timeline.
        var timelineInterval: TimeInterval? {
            nil
        }

        var usesLayerAnimation: Bool {
            true
        }

        var frameDuration: TimeInterval {
            switch self {
            case .running:
                0.110
            case .waiting:
                0.240
            case .idle:
                0.520
            case .completed:
                0.420
            }
        }
    }

    nonisolated static let spriteWidth = PixelOxSprites.width
    nonisolated static let spriteHeight = PixelOxSprites.height

    var mode: Mode
    var size: CGSize = CGSize(width: 22, height: 16)

    init(mode: Mode, size: CGSize = CGSize(width: 22, height: 16)) {
        self.mode = mode
        self.size = size
    }

    init(mode: UnifiedBars.Mode, size: CGSize = CGSize(width: 22, height: 16)) {
        self.mode = Mode(mode)
        self.size = size
    }

    var body: some View {
        LayerRepresentable(mode: mode)
            .frame(width: size.width, height: size.height)
    }

    nonisolated static func frames(for mode: Mode) -> [CGImage] {
        PixelOxSprites.frames(for: mode)
    }

    private struct LayerRepresentable: NSViewRepresentable {
        let mode: Mode

        func makeNSView(context: Context) -> LayerView {
            let view = LayerView()
            view.update(mode: mode)
            return view
        }

        func updateNSView(_ nsView: LayerView, context: Context) {
            nsView.update(mode: mode)
        }
    }

    private final class LayerView: NSView {
        private static let animationKey = "pixel-ox-frames"

        private let spriteLayer = CALayer()
        private var mode: Mode = .idle
        private var animatedMode: Mode?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = CALayer()
            layer?.masksToBounds = false

            spriteLayer.magnificationFilter = .nearest
            spriteLayer.minificationFilter = .nearest
            spriteLayer.edgeAntialiasingMask = []
            spriteLayer.contentsGravity = .resize
            layer?.addSublayer(spriteLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func update(mode: Mode) {
            let modeChanged = self.mode != mode || animatedMode == nil
            self.mode = mode
            if modeChanged {
                configureAnimation()
                needsLayout = true
                // The closed pill does not resize between idle and running, so
                // AppKit will not layout this view until the next mouse event.
                layoutSubtreeIfNeeded()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            needsLayout = true
            if window != nil && spriteLayer.animation(forKey: Self.animationKey) == nil {
                configureAnimation()
            }
        }

        override func layout() {
            super.layout()
            layoutSpriteLayer()
        }

        private func layoutSpriteLayer() {
            guard bounds.width > 0, bounds.height > 0 else { return }

            let scale = min(
                bounds.width / CGFloat(PixelOxSprites.width),
                bounds.height / CGFloat(PixelOxSprites.height)
            )
            let renderWidth = CGFloat(PixelOxSprites.width) * scale
            let renderHeight = CGFloat(PixelOxSprites.height) * scale
            let originX = ((bounds.width - renderWidth) / 2).rounded(.toNearestOrAwayFromZero)
            let originY = ((bounds.height - renderHeight) / 2).rounded(.toNearestOrAwayFromZero)
            let contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spriteLayer.contentsScale = contentsScale
            spriteLayer.frame = CGRect(x: originX, y: originY, width: renderWidth, height: renderHeight)
            CATransaction.commit()
        }

        private func configureAnimation() {
            let frames = PixelOxSprites.frames(for: mode)
            animatedMode = mode

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spriteLayer.removeAnimation(forKey: Self.animationKey)
            spriteLayer.contents = frames.first
            CATransaction.commit()

            guard frames.count > 1 else { return }

            let count = frames.count
            let animation = CAKeyframeAnimation(keyPath: "contents")
            // Append frame[0] with count + 1 keyTimes so the final frame holds
            // its full discrete interval before wrapping cleanly.
            animation.values = frames + [frames[0]]
            animation.keyTimes = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
            animation.calculationMode = .discrete
            animation.duration = mode.frameDuration * Double(count)
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            spriteLayer.add(animation, forKey: Self.animationKey)
        }
    }
}

/// Shared closed-island glyph switcher so notch pill, external pill, and settings
/// previews stay aligned when choosing between `pixelOx` and `bars`.
struct ClosedStatusIndicator: View {
    var mode: UnifiedBars.Mode
    var style: IslandClosedIndicatorStyle
    var boxSize: CGSize

    var body: some View {
        switch style {
        case .pixelOx:
            PixelOxIndicator(mode: mode, size: fittedOxSize)
        case .bars:
            let side = min(boxSize.width, boxSize.height)
            UnifiedBars(mode: mode, size: side)
        }
    }

    private var fittedOxSize: CGSize {
        let ratio = CGFloat(PixelOxIndicator.spriteWidth) / CGFloat(PixelOxIndicator.spriteHeight)
        let widthLimited = min(boxSize.width, boxSize.height * ratio)
        return CGSize(
            width: max(1, widthLimited.rounded(.down)),
            height: max(1, (widthLimited / ratio).rounded(.down))
        )
    }
}

private enum PixelOxSprites {
    static let width = 22
    static let height = 16

    private struct FrameCache: @unchecked Sendable {
        let images: [CGImage]
    }

    private static let runningCache = FrameCache(images: buildFrames(runningMatrices))
    private static let waitingCache = FrameCache(images: buildFrames(waitingMatrices))
    private static let idleCache = FrameCache(images: buildFrames(idleMatrices))
    private static let completedCache = FrameCache(images: buildFrames(completedMatrices))

    static func frames(for mode: PixelOxIndicator.Mode) -> [CGImage] {
        switch mode {
        case .running:
            runningCache.images
        case .waiting:
            waitingCache.images
        case .idle:
            idleCache.images
        case .completed:
            completedCache.images
        }
    }

    private static func rgbaBytes(for pixel: Character) -> (UInt8, UInt8, UInt8, UInt8) {
        switch pixel {
        case "W": (0xF1, 0xEA, 0xD9, 0xFF) // Ox ivory coat
        case "S": (0x5E, 0x65, 0x73, 0xFF) // Dark spots & hooves
        case "H": (0xE7, 0xA7, 0x62, 0xFF) // Horns
        case "M": (0x8D, 0x95, 0xA5, 0xFF) // Monitor bezel & keycap highlight
        case "D": (0x4D, 0x54, 0x63, 0xFF) // Stand, keyboard & sleeping screen
        case "F": (0xFF, 0xFF, 0xFF, 0xFF) // Cursor glint & keystroke flash
        case "K": (0xFF, 0x7A, 0x59, 0xFF) // Coral prompt & compile spark
        case "G": (0x6F, 0xB9, 0x82, 0xFF) // Code stream, grass & checkmark
        case "L": (0xA6, 0xE3, 0xB6, 0xFF) // Mint highlight
        case "B": (0x6E, 0xA7, 0xFF, 0xFF) // Code highlight, sleep LED & Zzz
        case "Y": (0xFF, 0xD5, 0x8A, 0xFF) // Muzzle, amber '?' beacon & spark
        case "P": (0xA6, 0x75, 0x4B, 0xFF) // Wooden desk
        default:  (0x00, 0x00, 0x00, 0x00)
        }
    }

    private static func buildFrames(_ matrices: [[String]]) -> [CGImage] {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return matrices.compactMap { renderImage(from: $0, colorSpace: colorSpace) }
    }

    private static func renderImage(from rows: [String], colorSpace: CGColorSpace) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)

        for (rowIndex, row) in rows.prefix(height).enumerated() {
            for (columnIndex, char) in row.prefix(width).enumerated() {
                let rgba = rgbaBytes(for: char)
                guard rgba.3 > 0 else { continue }

                let offset = (rowIndex * width + columnIndex) * 4
                bytes[offset] = rgba.0
                bytes[offset + 1] = rgba.1
                bytes[offset + 2] = rgba.2
                bytes[offset + 3] = rgba.3
            }
        }

        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - Sprite Frames (22×16)

    private static let runningMatrices: [[String]] = [
        [
            "......................",
            "......................",
            "......................",
            "...F..................",
            "..G...................",
            ".MM...................",
            ".MGF....H..H..........",
            ".MLL....HWWWW.........",
            ".MMB...YYWWWWWWWW.....",
            "..D.W.F.WWWWWWWWSSWWS.",
            "..D.DDS.WWWWWWWWSSWW..",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
        [
            "......................",
            "......................",
            "..L...................",
            "......................",
            "...F..................",
            ".MM...................",
            ".MBF....H..H..........",
            ".MGG....HWWWW.........",
            ".MML...YYWWWWWWWW.....",
            "..D..YW.WWWWWWWWSSWW..",
            "..D.SDD.WWWWWWWWSSWWS.",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
        [
            "......................",
            "......................",
            "......................",
            "..G...................",
            "...L..................",
            ".MM...................",
            ".MLL....H..H..........",
            ".MBF....HWWWW.........",
            ".MMG...YYWWWWWWWW..S..",
            "..D.WF..WWWWWWWWSSWW..",
            "..D.DSD.WWWWWWWWSSWW..",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
        [
            "......................",
            "......................",
            "...F..................",
            "..B...................",
            "....K.................",
            ".MM...................",
            ".MFF....H..H..........",
            ".MBG....HWWWW.........",
            ".MMF...YYWWWWWWWW.....",
            "..D..FW.WWWWWWWWSSWWS.",
            "..D.WSD.WWWWWWWWSSWW..",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
        [
            "......................",
            "......................",
            "..B...................",
            "......................",
            "..G...................",
            ".MM...................",
            ".MGB....H..H..........",
            ".MFL....HWWWW.........",
            ".MMG...YYWWWWWWWW.....",
            "..D.W.Y.WWWWWWWWSSWW..",
            "..D.SDS.WWWWWWWWSSWWS.",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
        [
            "......................",
            "......................",
            "......................",
            "...L..................",
            "......................",
            ".MM...................",
            ".MGG....H..H..........",
            ".MBL....HWWWW.........",
            ".MMF...YYWWWWWWWW..S..",
            "..D..W..WWWWWWWWSSWW..",
            "..D.DDS.WWWWWWWWSSWW..",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
        [
            "......................",
            "......................",
            "......................",
            "..F...................",
            "...G..................",
            ".MM...................",
            ".MLF....H..H..........",
            ".MGG....HWWWW.........",
            ".MMB...YYWWWWWWWW.....",
            "..D.Y.W.WWWWWWWWSSWWS.",
            "..D.WSD.WWWWWWWWSSWW..",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
        [
            "......................",
            "......................",
            "......................",
            "......................",
            "...B..................",
            ".MM...................",
            ".MBB....H..H..........",
            ".MLF....HWWWW.........",
            ".MMG...YYWWWWWWWW.....",
            "..D..WW.WWWWWWWWSSWW..",
            "..D.DSD.WWWWWWWWSSWWS.",
            ".PPPPPP.......W...W...",
            ".P....P.......W...W...",
            ".P....P.......S...S...",
            "......................",
            "......................",
        ],
    ]

    private static let waitingMatrices: [[String]] = [
        [
            "......................",
            ".................YYY..",
            "................Y...Y.",
            "....................Y.",
            "..................Y...",
            ".MM...............Y...",
            ".MY.......H..H........",
            ".MK.......HWWWW.......",
            ".MM......YYWWWWWWW....",
            "..D.......WWWWWWSSWWS.",
            "..D.DD....WWWWWWSSWW..",
            ".PPPPPP..L..W.W...W.W.",
            ".P....P.GLG.W.W...W.W.",
            ".P....PGGGG.S.S...S.S.",
            "......................",
            "......................",
        ],
        [
            "......................",
            ".................YYY..",
            "................Y...Y.",
            "....................Y.",
            "..................Y...",
            ".MM...............Y...",
            ".MK...................",
            ".MY.......H..H........",
            ".MM.......HWWWWWWW....",
            "..D......YYWWWWWWSSWS.",
            "..D.DD....WWWWWWSSWW..",
            ".PPPPPP..L..W.W...W.W.",
            ".P....P.GLG.W.W...W.W.",
            ".P....PGGGG.S.S...S.S.",
            "......................",
            "......................",
        ],
        [
            "......................",
            "..................YY..",
            "...................Y..",
            "......................",
            "......................",
            ".MM...............Y...",
            ".MY...................",
            ".MK...................",
            ".MM...................",
            "..D........WWWWWWWW...",
            "..D.DD...HWWWWWWWSSWW.",
            ".PPPPPP.HHWWWWWWSSWWS.",
            ".P....P.GYY.W.W...W.W.",
            ".P....PGGGG.S.S...S.S.",
            "......................",
            "......................",
        ],
        [
            "......................",
            ".................YYY..",
            "................Y...Y.",
            "....................Y.",
            "..................Y...",
            ".MM...............Y...",
            ".MK...................",
            ".MY...................",
            ".MM...................",
            "..D........WWWWWWWW...",
            "..D.DD...HWWWWWWWSSWW.",
            ".PPPPPP.HHWWWWWWSSWW..",
            ".P....P.LYY.W.W...W.W.",
            ".P....PGGGG.S.S...S.S.",
            "......................",
            "......................",
        ],
        [
            "......................",
            ".................YYY..",
            "................Y...Y.",
            "....................Y.",
            "..................Y...",
            ".MM...............Y...",
            ".MY.......H..H........",
            ".MK.......HWWWW.......",
            ".MM......YYWWWWWWW....",
            "..D......GWWWWWWSSWW..",
            "..D.DD....WWWWWWSSWWS.",
            ".PPPPPP.....W.W...W.W.",
            ".P....P.GG..W.W...W.W.",
            ".P....PGGGG.S.S...S.S.",
            "......................",
            "......................",
        ],
        [
            "......................",
            "..................Y...",
            "......................",
            "......................",
            "......................",
            ".MM...................",
            ".MK.......H..H........",
            ".MY.......HWWWW.......",
            ".MM......YYWWWWWWW....",
            "..D.......WWWWWWSSWWS.",
            "..D.DD....WWWWWWSSWW..",
            ".PPPPPP..L..W.W...W.W.",
            ".P....P.GLG.W.W...W.W.",
            ".P....PGGGG.S.S...S.S.",
            "......................",
            "......................",
        ],
    ]

    private static let idleMatrices: [[String]] = [
        [
            "......................",
            "......................",
            "...............BB.....",
            "................B.....",
            "...............BB.....",
            ".MM...................",
            ".MD...................",
            ".MB...................",
            ".MM......H..H.........",
            "..D......HWWWW........",
            "..D.DD..YWSWWWWWWWWW..",
            ".PPPPPP.WWWWWWWWWSSWW.",
            ".P....P.WWWWWWWWWSSWWS",
            ".P....P.SSWWWSSSSWWWSS",
            "......................",
            "......................",
        ],
        [
            "......................",
            "................BBB...",
            "..................B...",
            ".................B....",
            "................BBB...",
            ".MM...................",
            ".MD...................",
            ".MD...................",
            ".MM......H..H.........",
            "..D......HWWWWWWWWWW..",
            "..D.DD..YWSWWWWWWSSWW.",
            ".PPPPPP.WWWWWWWWWSSWW.",
            ".P....P.WWWWWWWWWSSWWS",
            ".P....P.SSWWWSSSSWWWSS",
            "......................",
            "......................",
        ],
        [
            "..................BB..",
            "...................B..",
            "..................BB..",
            "......................",
            "......................",
            ".MM...................",
            ".MD...................",
            ".MB...................",
            ".MM......H..H.........",
            "..D......HWWWW........",
            "..D.DD..YWSWWWWWWWWW..",
            ".PPPPPP.WWWWWWWWWSSWW.",
            ".P....P.WWWWWWWWWSSWWS",
            ".P....P.SSWWWSSSSWWWSS",
            "......................",
            "......................",
        ],
    ]

    private static let completedMatrices: [[String]] = [
        [
            "......................",
            "...................G..",
            "..................G...",
            "...............G.G....",
            "................G.....",
            ".MM...................",
            ".MGG..................",
            ".MLL..................",
            ".MM......H..H.........",
            "..D......HWWWW........",
            "..D.DD..YWWWWWWWWWWW..",
            ".PPPPPP.WWWWWWWWWSSWW.",
            ".P....P.WWWWWWWWWSSWWS",
            ".P....P.SSWWWSSSSWWWSS",
            "......................",
            "......................",
        ],
        [
            "......................",
            "...................L..",
            "..................L...",
            "...............L.L....",
            "................L.....",
            ".MM...................",
            ".MLL..................",
            ".MGG..................",
            ".MM......H..H.........",
            "..D......HWWWWWWWWWW..",
            "..D.DD..YWWWWWWWWSSWW.",
            ".PPPPPP.WWWWWWWWWSSWW.",
            ".P....P.WWWWWWWWWSSWWS",
            ".P....P.SSWWWSSSSWWWSS",
            "......................",
            "......................",
        ],
    ]
}
