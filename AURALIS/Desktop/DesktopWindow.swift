import AppKit

/// A borderless, click-through window that lives at the desktop window level:
/// above the system wallpaper, below Finder's desktop icons and all app windows.
///
/// Window levels observed on macOS 26 (see TECHNICAL_DECISIONS.md, TD-004):
///   wallpaper (Dock)        desktopWindow - 1
///   ► AURALIS               desktopWindow
///   Finder desktop icons    desktopIconWindow
///   normal app windows      normal (0)
final class DesktopWindow: NSWindow {
    static let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = Self.desktopLevel
        // Present on every Space, never moved by Exposé / Mission Control,
        // never included in Cmd-` cycling, never made full-screen.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true          // clicks fall through to Finder's desktop
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        title = "AURALIS Desktop"
        setFrame(screen.frame, display: false)
    }

    // A wallpaper must never take keyboard focus away from the user's apps.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
