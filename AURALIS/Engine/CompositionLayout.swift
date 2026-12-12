import CoreGraphics
import simd

/// The screen the world is composed for (milestone 2.6, TD-016): where the
/// calm zones are (menu bar, Dock, desktop icons, Stage Manager strip) and,
/// from that, where the main subject should sit.
///
/// Pure data: the desktop layer measures the screen and builds it with
/// `make(...)`; the camera rig frames the subject into the open area and the
/// final composite quiets the calm zones.
struct CompositionLayout: Equatable, Sendable {
    enum ZoneKind: Equatable, Sendable {
        case menuBar, dock, desktopIcons, stageManager
    }

    /// A rectangle in normalised screen coordinates: 0…1, origin top-left, y down
    /// (the same convention as texture UVs in the composite shader).
    struct Zone: Equatable, Sendable {
        var minX: Float, minY: Float, maxX: Float, maxY: Float
        var kind: ZoneKind

        var width: Float { maxX - minX }
        var height: Float { maxY - minY }
        var isEmpty: Bool { width <= 0 || height <= 0 }
    }

    /// Screen width / height.
    var aspect: Float = 1.6
    /// Calm zones, at most `maxZones` (kAuralisMaxCalmZones).
    var zones: [Zone] = []
    /// How strongly the composite quiets calm zones (0 = not at all, 1 = nominal).
    var calmStrength: Float = 1

    static let maxZones = 4
    /// The subject never moves further than this from the centre (NDC).
    static let maxSubjectOffset: Float = 0.35

    /// A layout with no calm zones: the subject is centred.
    static let unconstrained = CompositionLayout()

    /// Where the anchor organism should sit on screen, in NDC (x right, y up):
    /// the centre of the open area left between full-height side bands
    /// (icons, Stage Manager) and full-width bars (menu bar, Dock).
    var subjectPosition: SIMD2<Float> {
        var left: Float = 0, right: Float = 1, top: Float = 0, bottom: Float = 1
        for zone in zones where !zone.isEmpty {
            if zone.height > 0.5 {           // a side band
                if zone.minX + zone.maxX > 1 { right = min(right, zone.minX) } else { left = max(left, zone.maxX) }
            } else if zone.width > 0.5 {     // a bar
                if zone.minY + zone.maxY > 1 { bottom = min(bottom, zone.minY) } else { top = max(top, zone.maxY) }
            }
        }
        guard right > left, bottom > top else { return .zero }
        let centre = SIMD2((left + right) * 0.5, (top + bottom) * 0.5)
        let ndc = SIMD2(centre.x * 2 - 1, 1 - centre.y * 2)
        return simd_clamp(ndc, SIMD2(repeating: -Self.maxSubjectOffset), SIMD2(repeating: Self.maxSubjectOffset))
    }

    /// Builds the layout of one screen.
    ///
    /// - Parameters:
    ///   - frame: the screen's full frame (AppKit coordinates, origin bottom-left).
    ///   - visibleFrame: the part not covered by the menu bar and Dock
    ///     (`NSScreen.visibleFrame`). The difference gives those bars exactly.
    ///   - iconBandWidth: width in points of the desktop-icon column band along
    ///     the right edge (0 = none). Finder stacks icons from the top right.
    ///   - stageManagerWidth: width in points of the Stage Manager strip along
    ///     the left edge (0 = none).
    static func make(frame: CGRect, visibleFrame: CGRect, iconBandWidth: CGFloat,
                     stageManagerWidth: CGFloat) -> CompositionLayout {
        guard frame.width > 0, frame.height > 0 else { return .unconstrained }
        let visible = visibleFrame.intersection(frame)

        // AppKit (y up) → normalised (y down).
        func zone(_ rect: CGRect, _ kind: ZoneKind) -> Zone? {
            guard rect.width > 0.5, rect.height > 0.5 else { return nil }
            return Zone(minX: Float((rect.minX - frame.minX) / frame.width),
                        minY: Float((frame.maxY - rect.maxY) / frame.height),
                        maxX: Float((rect.maxX - frame.minX) / frame.width),
                        maxY: Float((frame.maxY - rect.minY) / frame.height),
                        kind: kind)
        }

        var zones: [Zone] = []
        // Menu bar: above the visible frame.
        if let z = zone(CGRect(x: frame.minX, y: visible.maxY, width: frame.width, height: frame.maxY - visible.maxY),
                        .menuBar) { zones.append(z) }
        // Dock: whichever side the visible frame leaves uncovered (bottom, left or right).
        let dockCandidates = [
            CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: visible.minY - frame.minY),
            CGRect(x: frame.minX, y: visible.minY, width: visible.minX - frame.minX, height: visible.height),
            CGRect(x: visible.maxX, y: visible.minY, width: frame.maxX - visible.maxX, height: visible.height),
        ]
        if let dock = dockCandidates.max(by: { $0.width * $0.height < $1.width * $1.height }),
           let z = zone(dock, .dock) { zones.append(z) }
        // Desktop icons: a band along the right edge of the visible area.
        let iconWidth = min(max(iconBandWidth, 0), visible.width * 0.4)
        if let z = zone(CGRect(x: visible.maxX - iconWidth, y: visible.minY, width: iconWidth, height: visible.height),
                        .desktopIcons) { zones.append(z) }
        // Stage Manager: a strip along the left edge of the visible area.
        let stripWidth = min(max(stageManagerWidth, 0), visible.width * 0.3)
        if let z = zone(CGRect(x: visible.minX, y: visible.minY, width: stripWidth, height: visible.height),
                        .stageManager) { zones.append(z) }

        return CompositionLayout(aspect: Float(frame.width / frame.height), zones: Array(zones.prefix(maxZones)))
    }

    /// A typical 1440×900 pt laptop screen: menu bar, bottom Dock and a
    /// two-column icon band. Used by tests and offscreen renders.
    static let typicalLaptop = make(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                    visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 806),
                                    iconBandWidth: 226, stageManagerWidth: 0)
}

/// One display's view of the shared world (5.2): the layout it composes
/// for and a framing that eases toward the layout's subject position, as
/// the single-display framing does (`WorldSimulation.framingTimeConstant`).
struct ViewComposition: Equatable, Sendable {
    private(set) var layout: CompositionLayout
    private(set) var framing: SIMD2<Float>
    private var lastWorldTime: Double?

    /// Starts framed on the layout, so a new display does not open with a pan.
    init(layout: CompositionLayout) {
        self.layout = layout
        framing = layout.subjectPosition
    }

    mutating func setLayout(_ newLayout: CompositionLayout) { layout = newLayout }

    /// Eases the framing up to world time `time`. Measured from this view's
    /// own last frame: with several displays the shared simulation also
    /// advances on the other views' frames.
    mutating func advance(toWorldTime time: Double) {
        defer { lastWorldTime = time }
        guard let last = lastWorldTime else { return }
        let step = min(max(time - last, 0), 1)
        guard step > 0 else { return }
        let blend = Float(1 - exp(-step / WorldSimulation.framingTimeConstant))
        framing += (layout.subjectPosition - framing) * blend
    }
}
