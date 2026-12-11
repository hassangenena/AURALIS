import AppKit
import OSLog

/// Measures the desktop the environment is composed for (milestone 2.6, TD-016).
///
/// What is exact and what is estimated:
///   - Menu bar and Dock: exact, from `NSScreen.frame` vs `NSScreen.visibleFrame`.
///   - Desktop icons: ESTIMATED. Icon positions are not available without
///     Accessibility permission (Phase 5). Finder stacks icons from the top
///     right, so a band of two icon columns along the right edge is assumed.
///     Its width comes from Finder's icon size and grid spacing when those
///     preferences can be read, else from Finder's defaults.
///   - Stage Manager strip: BEST EFFORT. Read from an undocumented preference
///     key; if it is missing or changes meaning, no strip is assumed.
enum DesktopLayoutReader {
    private static let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Desktop")

    /// Icon columns assumed occupied along the right edge.
    static let assumedIconColumns: CGFloat = 2
    /// Width of the Stage Manager strip, in points (measured on macOS 26).
    static let stageManagerStripWidth: CGFloat = 190

    static func layout(for screen: NSScreen) -> CompositionLayout {
        let iconBand = iconBandWidth()
        let stripWidth: CGFloat = isStageManagerEnabled() ? stageManagerStripWidth : 0
        let layout = CompositionLayout.make(frame: screen.frame, visibleFrame: screen.visibleFrame,
                                            iconBandWidth: iconBand, stageManagerWidth: stripWidth)
        logger.info("Composition: \(layout.zones.count) calm zones, icon band \(Int(iconBand)) pt, Stage Manager strip \(Int(stripWidth)) pt, subject at (\(layout.subjectPosition.x, format: .fixed(precision: 2)), \(layout.subjectPosition.y, format: .fixed(precision: 2)))")
        return layout
    }

    /// Width of the assumed icon band: columns × (icon + grid spacing + label
    /// margin), clamped to a sane range.
    static func iconBandWidth() -> CGFloat {
        var iconSize: CGFloat = 64      // Finder defaults
        var gridSpacing: CGFloat = 54
        if let settings = CFPreferencesCopyAppValue("DesktopViewSettings" as CFString, "com.apple.finder" as CFString)
            as? [String: Any],
           let icon = settings["IconViewSettings"] as? [String: Any] {
            if let size = icon["iconSize"] as? NSNumber { iconSize = CGFloat(truncating: size) }
            if let spacing = icon["gridSpacing"] as? NSNumber { gridSpacing = CGFloat(truncating: spacing) }
        }
        return bandWidth(iconSize: iconSize, gridSpacing: gridSpacing)
    }

    static func bandWidth(iconSize: CGFloat, gridSpacing: CGFloat) -> CGFloat {
        let columnPitch = iconSize + gridSpacing + 24
        return min(max(assumedIconColumns * columnPitch + 10, 120), 280)
    }

    /// Stage Manager on/off from `com.apple.WindowManager` → `GloballyEnabled`
    /// (undocumented; absent or non-boolean means off).
    static func isStageManagerEnabled() -> Bool {
        let value = CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString)
        return (value as? NSNumber)?.boolValue ?? false
    }
}
